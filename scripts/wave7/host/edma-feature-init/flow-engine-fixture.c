/* SPDX-License-Identifier: GPL-2.0-only */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include <stdlib.h>
#include <limits.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
#define U32_MAX UINT32_MAX
#define U64_MAX UINT64_MAX
#define GFP_KERNEL 0
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define BIT(n) (1U << (n))
#define GENMASK(h, l) ((UINT32_MAX >> (31 - (h))) & (UINT32_MAX << (l)))
#define FIELD_MAX(mask) ((mask) >> __builtin_ctz(mask))
#define FIELD_GET(mask, v) (((v) & (mask)) >> __builtin_ctz(mask))
#define FIELD_PREP(mask, v) (((u32)(v) << __builtin_ctz(mask)) & (mask))

struct mutex { bool held; };
#define DEFINE_MUTEX(name) struct mutex name = {}
static void mutex_init(struct mutex *lock) { lock->held = false; }
static void mutex_lock(struct mutex *lock) { assert(!lock->held); lock->held = true; }
static void mutex_unlock(struct mutex *lock) { assert(lock->held); lock->held = false; }
#define lockdep_assert_held(lock) assert((lock)->held)

/* ENGINE_HEADER */

/*
 * Independent register model of the Wave7 hardware interface. Command
 * submission mutates the selected table, completion reads pop the one
 * pending record. Both command banks use the same flow inventory.
 */
enum {
	WRITE_COMMAND = 0x200528, WRITE_DATA = 0x200550, WRITE_RESULT = 0x2005c4,
	READ_COMMAND = 0x2005ec, READ_DATA = 0x200614, READ_RESULT = 0x200688,
	RESULT_DATA = 0x2006b0,
	HOST_WRITE_COMMAND = 0x200724, HOST_WRITE_DATA = 0x200738, HOST_WRITE_RESULT = 0x200770,
	HOST_READ_COMMAND = 0x200784, HOST_READ_DATA = 0x200798, HOST_READ_RESULT = 0x2007d0,
	HOST_RESULT_DATA = 0x2007e4,
	ROW_COUNT = 32
};
struct cell {
	bool used;
	u32 data[10];
};
struct regmap {
	struct cell table[ROW_COUNT], hosts[ROW_COUNT];
	u32 next_hops[768][4], public_ips[16];
	u32 flow_tree[ROW_COUNT][2], flow_qos[ROW_COUNT][2];
	u32 my_macs[8][2], l3_in[256][3], l3_out[256][3];
	u32 l3_vsi[64], l3_port[256][4];
	u32 staging[4][10], data[2][10], completion[4];
	unsigned staged[4], accesses, submissions, reads, writes;
	unsigned delay, result_delay, force_count, host_index_base;
	int fail_access;
	u32 fail_reg;
	bool fail_reg_read, fail_reg_write;
	bool fail_reaches_device, no_result, wrong_id, wrong_index, force_reject;
	bool busy[4], inserted_but_reject;
	u32 last_command;
};
enum ppe_type { IPQ9574_PPE, IPQ5424_PPE, IPQ5332_PPE };
struct device { unsigned allocations; };
static bool fail_allocation;
static void *devm_kzalloc(struct device *dev, size_t size, int flags)
{
	if (fail_allocation)
		return NULL;
	void *ptr = calloc(1, size);
	assert(ptr);
	dev->allocations++;
	return ptr;
}
static void devm_kfree(struct device *dev, void *ptr)
{
	assert(ptr && dev->allocations);
	dev->allocations--;
	free(ptr);
}

struct ppe_device {
	struct device *dev;
	enum ppe_type type;
	struct regmap *regmap;
	struct ppe_flow_engine flow_engine;
};

static bool fault(struct regmap *map)
{
	return (int)map->accesses++ == map->fail_access;
}

static unsigned flow_span(u32 header)
{
	return header & 2 ? 2 : 1;
}

static unsigned key_index(const u32 *row)
{
	/* A model of collision/slot selection, not the driver's hash logic. */
	return row[3] % ROW_COUNT / flow_span(row[0]) * flow_span(row[0]);
}

static unsigned host_span(u32 header)
{
	unsigned type = (header >> 1) & 3;

	return type == 0 ? 1 : type == 3 ? 4 : 2;
}

static unsigned model_host_index(const u32 *row)
{
	unsigned span = host_span(row[0]);

	return row[1] % ROW_COUNT / span * span;
}

typedef unsigned (*span_fn)(u32 header);

static bool cell_overlap(const struct cell *cells, span_fn span, unsigned index, unsigned width)
{
	for (unsigned i = 0; i < ROW_COUNT; i++)
		if (cells[i].used && i < index + width &&
		    index < i + span(cells[i].data[0]))
			return true;
	return false;
}

static u32 cell_read(const struct cell *cells, span_fn span, unsigned row_words,
		     unsigned index, unsigned word)
{
	for (unsigned i = 0; i < ROW_COUNT; i++) {
		if (!cells[i].used || index < i || index >= i + span(cells[i].data[0]))
			continue;
		unsigned offset = (index - i) * row_words + word;
		return offset < 10 ? cells[i].data[offset] : 0;
	}
	return 0;
}

static void submit(struct regmap *map, unsigned bank, u32 command)
{
	unsigned op = (command >> 5) & 7;
	bool host = bank >= 2;
	unsigned count_shift = host ? 18 : 17;
	unsigned index_mask = host ? 0x1fff : 0xfff;
	/* Exercise the extra host index bit without asserting a real
	 * physical table capacity. The model's host slots are sparse.
	 */
	unsigned base = host ? map->host_index_base : 0;
	bool by_index = command & (1U << 10);
	unsigned index = by_index ? (command >> (host ? 11 : 12)) & index_mask :
		base + (host ? model_host_index(map->staging[bank]) :
			key_index(map->staging[bank]));
	bool rejected = map->force_reject || index < base || index - base >= ROW_COUNT;

	assert((command & 0x300) == 0x300);
	assert(!(command & (host ? 0xff000010 : 0xff000810)));
	assert(!map->completion[bank]);
	assert((bank & 1) == (op == 2));
	if (!rejected) {
		struct cell *cell = host ? &map->hosts[index - base] : &map->table[index];

		if (op == 0) {
			assert(!by_index);
			rejected = host ? cell_overlap(map->hosts, host_span, index - base, host_span(map->staging[bank][0])) :
				cell_overlap(map->table, flow_span, index, flow_span(map->staging[bank][0]));
			if (!rejected) {
				cell->used = true;
				memcpy(cell->data, map->staging[bank], sizeof(cell->data));
				if (map->inserted_but_reject)
					rejected = true;
			}
		} else if (op == 1) {
			rejected = !cell->used;
			if (!rejected)
				cell->used = false;
		} else {
			assert(op == 2);
			rejected = !cell->used;
			if (!rejected)
				memcpy(map->data[host], cell->data, sizeof(cell->data));
		}
	}
	map->last_command = command;
	map->submissions++;
	map->result_delay = map->delay;
	if (map->no_result)
		return;
	if (map->wrong_index)
		index = (index + 1) & index_mask;
	map->completion[bank] =
		((command + map->wrong_id) & 15) |
		(rejected ? 16 : 0) | (index << 5) |
		((map->force_count ? map->force_count : 1) << count_shift);
}

static const u32 command_regs[] = {
	WRITE_COMMAND, READ_COMMAND, HOST_WRITE_COMMAND, HOST_READ_COMMAND
};
static const u32 staging_regs[] = {
	WRITE_DATA, READ_DATA, HOST_WRITE_DATA, HOST_READ_DATA
};
static const u32 result_regs[] = {
	WRITE_RESULT, READ_RESULT, HOST_WRITE_RESULT, HOST_READ_RESULT
};

static u32 *direct_word(struct regmap *map, u32 reg)
{
	if (reg >= 0x30000 && reg < 0x30000 + ROW_COUNT * 16) {
		assert(reg % 16 < 8);
		return &map->flow_tree[(reg - 0x30000) / 16][(reg % 16) / 4];
	}
	if (reg >= 0x80000 && reg < 0x80000 + ROW_COUNT * 16) {
		assert(reg % 16 < 8);
		return &map->flow_qos[(reg - 0x80000) / 16][(reg % 16) / 4];
	}
	if (reg >= 0x200000 && reg < 0x200040)
		return &map->my_macs[(reg - 0x200000) / 8][(reg % 8) / 4];
	if (reg >= 0x201148 && reg < 0x201248)
		return &map->l3_vsi[(reg - 0x201148) / 4];
	if (reg >= 0x204000 && reg < 0x205000)
		return &map->l3_port[(reg - 0x204000) / 16][(reg % 16) / 4];
	if (reg >= 0x206000 && reg < 0x207000) {
		assert(reg % 16 < 12);
		return &map->l3_in[(reg - 0x206000) / 16][(reg % 16) / 4];
	}
	if (reg >= 0x23000 && reg < 0x24000) {
		assert(reg % 16 < 12);
		return &map->l3_out[(reg - 0x23000) / 16][(reg % 16) / 4];
	}
	if (reg >= 0x2004d8 && reg < 0x2004d8 + 16 * 4)
		return &map->public_ips[(reg - 0x2004d8) / 4];
	if (reg >= 0x260000 && reg < 0x260000 + 768 * 32) {
		unsigned offset = reg - 0x260000;

		assert(offset % 32 < 16);
		return &map->next_hops[offset / 32][offset % 32 / 4];
	}
	return NULL;
}

static int regmap_write(struct regmap *map, u32 reg, u32 value)
{
	bool fail = fault(map);

	if (map->fail_reg_write && map->fail_reg == reg) {
		map->fail_reg_write = false;
		fail = true;
	}

	map->writes++;
	if (fail && !map->fail_reaches_device)
		return -EIO;
	u32 *direct = direct_word(map, reg);
	if (direct) {
		/* Do not change the low MAC word while its match is valid. */
		if (reg >= 0x200000 && reg < 0x200040 && !(reg % 8) &&
		    value != *direct)
			assert(!(map->my_macs[(reg - 0x200000) / 8][1] & (1U << 16)));
		*direct = value;
		return fail ? -EIO : 0;
	}
	for (unsigned bank = 0; bank < 4; bank++) {
		if (reg == command_regs[bank]) {
			submit(map, bank, value);
			return fail ? -EIO : 0;
		}
		if (reg >= staging_regs[bank] && reg < staging_regs[bank] + 40) {
			u32 offset = reg - staging_regs[bank];

			assert(!(offset % 4));
			map->staging[bank][offset / 4] = value;
			map->staged[bank]++;
			return fail ? -EIO : 0;
		}
	}
	assert(false);
	return -EINVAL;
}

static int regmap_read(struct regmap *map, u32 reg, u32 *value)
{
	map->reads++;
	if (fault(map))
		return -EIO;
	if (map->fail_reg_read && map->fail_reg == reg) {
		map->fail_reg_read = false;
		return -EIO;
	}
	u32 *direct = direct_word(map, reg);
	if (direct) {
		*value = *direct;
		return 0;
	}
	if (reg >= 0x240000 && reg < 0x240000 + 2048 * 32) {
		*value = cell_read(map->table, flow_span, 8,
				   (reg - 0x240000) / 32, (reg % 32) / 4);
		return 0;
	}
	if (reg >= 0x220000 && reg < 0x220000 + 768 * 16) {
		assert(!map->host_index_base);
		*value = cell_read(map->hosts, host_span, 4,
				   (reg - 0x220000) / 16, (reg % 16) / 4);
		return 0;
	}
	for (unsigned bank = 0; bank < 4; bank++) {
		if (reg == command_regs[bank]) {
			*value = map->busy[bank] ? 1U << 25 : 0;
			return 0;
		}
		if (reg == result_regs[bank]) {
			if (map->completion[bank] && map->result_delay) {
				map->result_delay--;
				*value = 0;
			} else {
				*value = map->completion[bank];
				map->completion[bank] = 0;
			}
			return 0;
		}
	}
	if (reg >= RESULT_DATA && reg < RESULT_DATA + 36) {
		*value = map->data[0][(reg - RESULT_DATA) / 4];
		return 0;
	}
	assert(reg >= HOST_RESULT_DATA && reg < HOST_RESULT_DATA + 40);
	*value = map->data[1][(reg - HOST_RESULT_DATA) / 4];
	return 0;
}

static int regmap_bulk_write(struct regmap *map, u32 reg, const u32 *data, unsigned count)
{
	for (unsigned i = 0; i < count; i++) {
		int ret = regmap_write(map, reg + i * 4, data[i]);
		if (ret)
			return ret;
	}
	return 0;
}

static int regmap_bulk_read(struct regmap *map, u32 reg, u32 *data, unsigned count)
{
	for (unsigned i = 0; i < count; i++) {
		int ret = regmap_read(map, reg + i * 4, &data[i]);
		if (ret)
			return ret;
	}
	return 0;
}

static int regmap_update_bits(struct regmap *map, u32 reg, u32 mask, u32 value)
{
	u32 observed;
	int ret = regmap_read(map, reg, &observed);
	if (ret)
		return ret;
	u32 desired = (observed & ~mask) | (value & mask);
	if (desired == observed)
		return 0;
	return regmap_write(map, reg, desired);
}

#define regmap_read_poll_timeout(map, reg, value, condition, delay, timeout) \
	({ int rc = -ETIMEDOUT; \
	   for (unsigned attempt = 0; attempt < 8; attempt++) { \
		rc = regmap_read(map, reg, &(value)); \
		if (rc || (condition)) break; \
		rc = -ETIMEDOUT; \
	   } rc; })

/* ENGINE_IMPLEMENTATION */

static struct regmap mmio;
static struct ppe_device ppe;
static struct device device;
static struct ppe_flow_reply reply, unchanged;
static struct ppe_flow_ticket ticket;

/*
 * Exercise the common private host command primitive independently of
 * its upper lifetime owner. Actual host ownership tests use public refs.
 */
static int raw_execute(struct ppe_device *dev, const struct ppe_flow_request *req,
		       struct ppe_flow_ticket *t, struct ppe_flow_reply *out)
{
	int ret;

	mutex_lock(&dev->flow_engine.lock);
	ret = ppe_flow_run_locked(dev, req, t, out);
	mutex_unlock(&dev->flow_engine.lock);
	return ret;
}

static int execute(const struct ppe_flow_request *req)
{
	return raw_execute(&ppe, req, &ticket, &reply);
}

static int recover(const struct ppe_flow_request *req)
{
	assert(ticket.serial);
	return raw_execute(&ppe, req, &ticket, &reply);
}

static int competing(const struct ppe_flow_request *req)
{
	struct ppe_flow_ticket other = {};

	int ret = raw_execute(&ppe, req, &other, &reply);
	assert(!other.serial && !other.owner);
	return ret;
}

static void reset(void)
{
	while (ppe.flow_engine.flows) {
		struct ppe_owned_flow *f = ppe.flow_engine.flows;
		ppe.flow_engine.flows = f->next;
		devm_kfree(&device, f);
	}
	while (ppe.flow_engine.host_refs) {
		struct ppe_host_consumer *c = ppe.flow_engine.host_refs;
		ppe.flow_engine.host_refs = c->next;
		devm_kfree(&device, c);
	}
	while (ppe.flow_engine.hosts) {
		struct ppe_host_entry *e = ppe.flow_engine.hosts;
		ppe.flow_engine.hosts = e->next;
		devm_kfree(&device, e);
	}
	while (ppe.flow_engine.indexed_refs) {
		struct ppe_indexed_consumer *c = ppe.flow_engine.indexed_refs;
		ppe.flow_engine.indexed_refs = c->next;
		devm_kfree(&device, c);
	}
	while (ppe.flow_engine.indexed) {
		struct ppe_indexed_entry *e = ppe.flow_engine.indexed;
		ppe.flow_engine.indexed = e->next;
		devm_kfree(&device, e);
	}
	assert(!device.allocations);
	fail_allocation = false;
	memset(&mmio, 0, sizeof(mmio));
	mmio.fail_access = -1;
	mmio.host_index_base = 0x1000;
	memset(&ppe, 0, sizeof(ppe));
	ppe.type = IPQ5332_PPE;
	ppe.dev = &device;
	ppe.regmap = &mmio;
	ppe_flow_engine_init(&ppe.flow_engine);
	memset(&unchanged, 0xbc, sizeof(unchanged));
	reply = unchanged;
	ticket = (struct ppe_flow_ticket) {};
}

static struct ppe_flow_request flow(enum ppe_flow_shape shape)
{
	bool ipv6 = shape == PPE_FLOW_IPV6_3TUPLE || shape == PPE_FLOW_IPV6_5TUPLE;
	bool five = shape == PPE_FLOW_IPV4_5TUPLE || shape == PPE_FLOW_IPV6_5TUPLE;
	struct ppe_flow_request req = {
		.operation = PPE_FLOW_INSERT,
		.address = PPE_FLOW_BY_KEY,
		.shape = shape,
		.row = { (ipv6 ? 2 : 0) | (five ? 1U << 16 : 0),
			 0x9876, 0x3456, 19, 0x456789ab, 0xcafe, 0xdead, 0x1234, 0xfedc },
	};
	return req;
}

static void unchanged_reply(void)
{
	assert(!memcmp(&reply, &unchanged, sizeof(reply)));
	assert(!ppe.flow_engine.lock.held);
}

static void lifecycles(void)
{
	const unsigned sizes[] = {5, 6, 9, 9};

	for (unsigned shape = 0; shape < 4; shape++) {
		reset();
		struct ppe_flow_request req = flow(shape);
		unsigned index = key_index(req.row);
		mmio.delay = 2;
		assert(!execute(&req));
		assert(!reply.rejected && reply.index == index);
		assert(mmio.table[index].used && mmio.staged[0] == sizes[shape]);
		assert(mmio.staged[1] == 0 && mmio.last_command == 0x300);
		assert(!memcmp(mmio.table[index].data, req.row, sizes[shape] * sizeof(u32)));

		/* Collision is a definite result, not a successful installation. */
		assert(!execute(&req));
		assert(reply.rejected && mmio.table[index].used);
		req.operation = PPE_FLOW_LOOKUP;
		assert(!execute(&req));
		assert(!reply.rejected && reply.index == index);
		assert(mmio.staged[1] == sizes[shape]);
		assert(!memcmp(reply.row, req.row, sizes[shape] * sizeof(u32)));
		for (unsigned i = sizes[shape]; i < 10; i++)
			assert(!reply.row[i]);

		req.address = PPE_FLOW_BY_INDEX;
		req.index = index;
		assert(!execute(&req));
		assert(!reply.rejected && reply.index == index);
		assert(mmio.last_command == (0x700 | (index << 12) | (2U << 5) | 3));
		assert(mmio.staged[1] == sizes[shape]);

		req.operation = PPE_FLOW_DELETE;
		assert(!execute(&req));
		assert(!reply.rejected && !mmio.table[index].used);
		assert(mmio.staged[0] == 2 * sizes[shape]);
		assert(!execute(&req));
		assert(reply.rejected && !mmio.table[index].used);
		assert(ppe.flow_engine.state == PPE_FLOW_IDLE && !ticket.serial);
	}
	puts("PPE flow commands: four row formats, both addressing modes, collision, indexed retirement");
}

static void invalid_requests(void)
{
	reset();
	struct ppe_flow_request req = flow(PPE_FLOW_IPV4_5TUPLE);

	ppe.type = IPQ9574_PPE;
	assert(execute(&req) == -EOPNOTSUPP);
	ppe.type = IPQ5332_PPE;
	req.row[0] |= 1;
	assert(execute(&req) == -EINVAL);
	req.row[0] &= ~1U;
	req.address = PPE_FLOW_BY_INDEX;
	assert(execute(&req) == -EINVAL);
	req.operation = PPE_FLOW_LOOKUP;
	req.index = 4096;
	assert(execute(&req) == -EINVAL);
	req.index = 0;
	req.address = PPE_FLOW_BY_KEY;
	req.row[0] ^= 2;
	assert(execute(&req) == -EINVAL);
	req = flow(PPE_FLOW_IPV4_3TUPLE);
	req.row[0] |= 1U << 16;
	assert(execute(&req) == -EINVAL);
	req.shape = 99;
	assert(execute(&req) == -EINVAL);
	unchanged_reply();
	assert(!mmio.accesses);
}

static void wrap_and_wrong_format(void)
{
	reset();
	struct ppe_flow_request req = flow(PPE_FLOW_IPV6_5TUPLE);

	assert(!execute(&req));
	req.operation = PPE_FLOW_LOOKUP;
	req.address = PPE_FLOW_BY_INDEX;
	req.index = key_index(req.row);
	for (unsigned i = 1; i < 50; i++) {
		assert(!execute(&req));
		assert((mmio.last_command & 15) == i % 16);
		assert(!reply.rejected && reply.index == req.index);
	}
	req.shape = PPE_FLOW_IPV4_5TUPLE;
	reply = unchanged;
	assert(execute(&req) == -EPROTOTYPE);
	unchanged_reply();
	assert(ppe.flow_engine.state == PPE_FLOW_IDLE && !ticket.serial);
	req.shape = PPE_FLOW_IPV6_5TUPLE;
	assert(!execute(&req));
}

static void publication_faults(struct ppe_flow_request req, bool host, unsigned width)
{
	unsigned total, initial = 8, command = initial + width;
	struct cell *cell = host ? &mmio.hosts[model_host_index(req.row)] : &mmio.table[key_index(req.row)];

	reset();
	assert(!execute(&req));
	total = mmio.accesses;
	/* Every read/write failure, including a reported failed command
	 * that did reach the device. Only staging failures may reissue.
	 */
	for (unsigned mode = 0; mode < 2; mode++)
		for (unsigned i = 0; i < total; i++) {
			reset();
			mmio.fail_access = i;
			mmio.fail_reaches_device = mode;
			assert(execute(&req) == -EIO);
			unchanged_reply();
			mmio.fail_access = -1;
			if (i >= initial && i < command) {
				assert(!mmio.submissions && ppe.flow_engine.state == PPE_FLOW_IDLE);
				assert(!ticket.serial && !execute(&req));
				assert(!reply.rejected && cell->used);
			} else if (i < initial) {
				unsigned accesses = mmio.accesses;

				assert(ppe.flow_engine.state == PPE_FLOW_QUARANTINED);
				assert(!ticket.serial && competing(&req) == -EIO);
				assert(mmio.accesses == accesses);
			} else {
				unsigned accesses = mmio.accesses, submissions = mmio.submissions;

				assert(ticket.serial && ppe.flow_engine.state == PPE_FLOW_AWAITING);
				assert(!memcmp(&ppe.flow_engine.pending, &req, sizeof(req)));
				assert(competing(&req) == -EBUSY);
				assert(mmio.accesses == accesses);
				if (i == command && !mode) {
					/* A failed write that never reached hardware is
					 * indistinguishable from an arbitrarily late one.
					 */
					assert(recover(&req) == -ETIMEDOUT);
					assert(ticket.serial && !cell->used);
					unchanged_reply();
				} else {
					assert(!recover(&req));
					assert(!ticket.serial && !reply.rejected && cell->used);
				}
				assert(mmio.submissions == submissions);
			}
		}
	printf("PPE %s command faults: %u before/after-access failures; exact observation, no replay\n", host ? "host" : "flow", 2 * total);
}

static void lookup_faults(struct ppe_flow_request req, bool host, unsigned width)
{
	unsigned total, baseline, initial = 8, command = initial + width;
	unsigned index = host ? 0x1000 + model_host_index(req.row) : key_index(req.row);
	struct cell *cell = host ? &mmio.hosts[index - 0x1000] : &mmio.table[index];

	reset();
	assert(!execute(&req));
	req.operation = PPE_FLOW_LOOKUP;
	baseline = mmio.accesses;
	assert(!execute(&req));
	total = mmio.accesses - baseline;
	for (unsigned i = 0; i < total; i++) {
		reset();
		struct ppe_flow_request insert = req;
		insert.operation = PPE_FLOW_INSERT;
		assert(!execute(&insert));
		reply = unchanged;
		mmio.fail_access = mmio.accesses + i;
		mmio.fail_reaches_device = true;
		assert(execute(&req) == -EIO);
		unchanged_reply();
		assert(cell->used);
		mmio.fail_access = -1;
		if (i >= initial && i < command) {
			assert(ppe.flow_engine.state == PPE_FLOW_IDLE && !ticket.serial);
			assert(!execute(&req));
			assert(!reply.rejected && reply.index == index);
		} else if (i < initial) {
			unsigned accesses = mmio.accesses;

			assert(ppe.flow_engine.state == PPE_FLOW_QUARANTINED);
			assert(competing(&req) == -EIO && mmio.accesses == accesses);
		} else {
			unsigned submissions = mmio.submissions;
			assert(ticket.serial);
			assert(ppe.flow_engine.state ==
			       (i < command + 2 ? PPE_FLOW_AWAITING : PPE_FLOW_READBACK));
			assert(competing(&req) == -EBUSY);
			assert(!recover(&req));
			assert(!ticket.serial && !reply.rejected && reply.index == index);
			assert(!memcmp(reply.row, req.row, sizeof(req.row)));
			assert(mmio.submissions == submissions);
		}
	}
	printf("PPE %s lookup faults: %u failures across staging, submission, result and row readback\n", host ? "host" : "flow", total);
}

static void late_and_stale_recovery(void)
{
	reset();
	struct ppe_flow_request req = flow(PPE_FLOW_IPV4_5TUPLE);
	struct ppe_flow_request changed = req;
	struct ppe_flow_ticket stale;
	unsigned accesses;

	mmio.delay = 12;
	assert(execute(&req) == -ETIMEDOUT);
	assert(ticket.serial && mmio.table[19].used);
	stale = ticket;
	accesses = mmio.accesses;
	changed.row[3]++;
	assert(recover(&changed) == -ESTALE);
	assert(mmio.accesses == accesses);
	assert(!recover(&req));
	assert(!ticket.serial && !reply.rejected);
	req.operation = PPE_FLOW_DELETE;
	req.address = PPE_FLOW_BY_INDEX;
	req.index = 19;
	mmio.delay = 12;
	reply = unchanged;
	assert(execute(&req) == -ETIMEDOUT);
	assert(ticket.serial != stale.serial && !mmio.table[19].used);
	accesses = mmio.accesses;
	assert(raw_execute(&ppe, &req, &stale, &reply) == -ESTALE);
	assert(mmio.accesses == accesses);
	unchanged_reply();
	assert(!recover(&req) && !ticket.serial && !reply.rejected);
	assert(mmio.submissions == 2);
}

static void foreign_provider(void)
{
	reset();
	struct ppe_flow_request req = flow(PPE_FLOW_IPV4_5TUPLE);
	struct regmap other_map = { .fail_access = -1, .delay = 12 };
	struct ppe_device other = { .type = IPQ5332_PPE, .regmap = &other_map };
	struct ppe_flow_ticket other_ticket = {};

	ppe_flow_engine_init(&other.flow_engine);
	mmio.delay = 12;
	assert(execute(&req) == -ETIMEDOUT);
	assert(raw_execute(&other, &req, &other_ticket, &reply) == -ETIMEDOUT);
	assert(ticket.serial == other_ticket.serial);
	unsigned accesses = other_map.accesses;
	assert(raw_execute(&other, &req, &ticket, &reply) == -ESTALE);
	assert(other_map.accesses == accesses);
	assert(!raw_execute(&other, &req, &other_ticket, &reply));
	assert(!other_ticket.owner && !other_ticket.serial);
	assert(!recover(&req));
	assert(!ticket.owner && !ticket.serial);
}

static void key_retirement(void)
{
	reset();
	struct ppe_flow_request req = flow(PPE_FLOW_IPV4_5TUPLE);
	struct ppe_flow_request other = req;
	other.row[3] = 23;

	assert(!execute(&req));
	assert(!execute(&other));
	assert(!reply.rejected && reply.index == 23);
	req.operation = PPE_FLOW_DELETE;
	assert(!execute(&req));
	assert(!reply.rejected && reply.index == 19);
	assert(!mmio.table[19].used && mmio.table[23].used);
	assert(mmio.staged[0] == 18);
	other.operation = PPE_FLOW_LOOKUP;
	assert(!execute(&other));
	assert(!reply.rejected && reply.index == 23);
}

static void completion_faults(void)
{
	struct ppe_flow_request req = flow(PPE_FLOW_IPV4_5TUPLE);

	reset();
	mmio.completion[1] = 1U << 17;
	assert(execute(&req) == -EPROTO);
	assert(!mmio.submissions && ppe.flow_engine.state == PPE_FLOW_QUARANTINED);
	unchanged_reply();
	reset();
	mmio.busy[0] = true;
	assert(execute(&req) == -EBUSY);
	assert(!mmio.submissions && ppe.flow_engine.state == PPE_FLOW_QUARANTINED);
	unchanged_reply();
	reset();
	mmio.wrong_id = true;
	assert(execute(&req) == -EPROTO);
	assert(mmio.table[19].used && ticket.serial && ppe.flow_engine.state == PPE_FLOW_QUARANTINED);
	unchanged_reply();
	reset();
	mmio.force_count = 2;
	assert(execute(&req) == -EPROTO);
	assert(ticket.serial && ppe.flow_engine.state == PPE_FLOW_QUARANTINED);
	unchanged_reply();
	reset();
	mmio.no_result = true;
	assert(execute(&req) == -ETIMEDOUT);
	assert(mmio.table[19].used && ticket.serial && ppe.flow_engine.state == PPE_FLOW_AWAITING);
	unchanged_reply();
	reset();
	assert(!execute(&req));
	req.address = PPE_FLOW_BY_INDEX;
	req.operation = PPE_FLOW_DELETE;
	req.index = 19;
	mmio.wrong_index = true;
	reply = unchanged;
	assert(execute(&req) == -EPROTO);
	assert(!mmio.table[19].used && ticket.serial && ppe.flow_engine.state == PPE_FLOW_QUARANTINED);
	unchanged_reply();
}

/* Golden words independently generated from the APPE+MPPE reference
 * bitfield unions, corroborated by the stock Wave7 ARM packing code.
 */
static void encoding(void)
{
	static const u32 golden[4][10] = {
		{0x94f891a4, 0xf0abcba5, 0xabcdeb6d, 0xbc92fc01, 0x468},
		{0x34f991a4, 0xf6789abc, 0xabcdeb6d, 0x61234c01, 0x68bc9fed, 4},
		{0x94f891a6, 0xf0abcba5, 0x68bc9b6d, 0x0002f004, 0x56789000,
		 0xabcdef23, 0x789ab901, 0x10db8456, 0x200},
		{0x74fa91a6, 0xf014babc, 0x68bc9b6d, 0x61234004, 0x56789fed,
		 0xabcdef23, 0x789ab901, 0x10db8456, 0x200},
	};
	for (unsigned shape = 0; shape < 4; shape++) {
		bool ipv6 = shape >= PPE_FLOW_IPV6_3TUPLE;
		bool three = !(shape & 1);
		struct ppe_flow_fields f = {
			.shape = shape,
			.protocol = three ? PPE_FLOW_OTHER : ipv6 ? PPE_FLOW_UDP : PPE_FLOW_TCP,
			.forwarding = three ? PPE_FLOW_BRIDGE : ipv6 ? PPE_FLOW_ROUTE : PPE_FLOW_SNAT,
			.host_index = 0x1234, .host_index_type = true,
			.source_l3 = 0xa7, .source_l3_valid = true, .age = 2,
			.ip_protocol = three ? 47 : 0,
			.source_port = three ? 0 : 0x1234,
			.destination_port = three ? 0 : 0xfed6,
			.deaccelerate = true, .copy_cpu = true, .syn_toggle = true,
			.priority = 27, .service_code = 0xb6,
			.vpn = 0xc9, .pmtu = 0x2345, .pmtu_l3 = true,
		};
		struct ppe_flow_request req;

		if (ipv6) {
			f.address[0] = 0x20010db8;
			f.address[1] = 0x456789ab;
			f.address[2] = 0x901abcde;
			f.address[3] = 0xf2356789;
		} else {
			f.address[0] = 0xc01abcde;
		}
		if (three) {
			f.action.bridge.next_hop = 0xabc;
			f.action.bridge.port = 0xa5;
			f.action.bridge.next_hop_valid = true;
			f.action.bridge.vlan_format_valid = true;
			f.action.bridge.svlan = true;
		} else if (ipv6) {
			f.action.route.next_hop = 0xabc;
			f.action.route.port = 0xa5;
			f.action.route.port_valid = true;
		} else {
			f.action.nat.next_hop = 0xabc;
			f.action.nat.translated_port = 0x6789;
		}

		assert(!ppe_flow_encode(&f, &req));
		assert(req.shape == shape && req.operation == PPE_FLOW_INSERT);
		assert(req.address == PPE_FLOW_BY_KEY && req.index == 0);
		assert(!memcmp(req.row, golden[shape], sizeof(req.row)));

		/* The original command path consumes precisely the encoded row. */
		reset();
		assert(!execute(&req));
		assert(!reply.rejected);
		assert(!memcmp(mmio.table[reply.index].data, golden[shape],
			       sizeof(req.row)));
	}

	struct ppe_flow_fields f = {
		.shape = PPE_FLOW_IPV4_5TUPLE,
		.protocol = PPE_FLOW_UDPLITE,
		.forwarding = PPE_FLOW_DNAT,
		.action.nat = { .next_hop = 4095, .translated_port = 65535 },
	};
	struct ppe_flow_request req, before;
	assert(!ppe_flow_encode(&f, &req));
	assert(req.row[0] == 0x40030000 && req.row[1] == 0x0fffffff);
	before = req;
	f.host_index = 8192;
	assert(ppe_flow_encode(&f, &req) == -ERANGE);
	assert(!memcmp(&req, &before, sizeof(req)));
	f.host_index = 0;
	f.pmtu = 16384;
	assert(ppe_flow_encode(&f, &req) == -ERANGE);
	f.pmtu = 0;
	f.shape = PPE_FLOW_IPV6_5TUPLE;
	assert(ppe_flow_encode(&f, &req) == -EINVAL);
	f.action.nat.translated_port = 0;
	assert(!ppe_flow_encode(&f, &req));
	assert(req.row[1] == 4095);
	f.shape = PPE_FLOW_IPV4_3TUPLE;
	assert(ppe_flow_encode(&f, &req) == -EINVAL);
	f.protocol = PPE_FLOW_OTHER;
	f.address[1] = 1;
	assert(ppe_flow_encode(&f, &req) == -EINVAL);
	f.address[1] = 0;
	f.action.nat.next_hop = 4096;
	assert(ppe_flow_encode(&f, &req) == -ERANGE);
	puts("PPE flow encoder: stock golden rows and field range checks passed");
}

static struct ppe_flow_request host_request(enum ppe_flow_shape shape)
{
	bool ipv6 = shape == PPE_HOST_IPV6 || shape == PPE_HOST_IPV6_MCAST;
	bool multicast = shape == PPE_HOST_IPV4_MCAST || shape == PPE_HOST_IPV6_MCAST;
	struct ppe_host_fields f = {
		.shape = shape, .valid = true, .forwarding_command = 2,
		.syn_toggle = true, .destination_info = 0x1234, .lan_wan = true,
		.vsi = multicast ? 0x37 : 0,
	};
	struct ppe_flow_request req;

	if (ipv6) {
		const u32 address[] = {0x20010db8, 0x456789ab, 0x901abcde, 0xf2356789};
		const u32 group[] = {0xff020000, 0x12345678, 0x9abcdef0, 0x11223344};

		memcpy(f.address, multicast ? group : address, sizeof(f.address));
		if (multicast)
			memcpy(f.source, address, sizeof(f.source));
	} else {
		f.address[0] = multicast ? 0xef010203 : 0xc01abcde;
		if (multicast)
			f.source[0] = 0xc01abcde;
	}
	assert(!ppe_host_encode(&f, &req));
	return req;
}

static void host_lifecycles(void)
{
	static const u32 golden[][10] = {
		{0x00148d31, 0xc01abcde, 0},
		{0xe2548d35, 0x37bc8d59, 0x6ae406af, 0x6e1159e2, 0x00080043},
		{0x06f48d33, 0, 0x37800000, 0x80f006af, 0x003bc040},
		{0x06f48d37, 0x56789000, 0xabcdef23, 0x789ab901, 0x10db8456,
		 0x23344200, 0xcdef0112, 0x456789ab, 0x20000123, 0x00000ff0},
	};
	static const unsigned sizes[] = {3, 5, 5, 10};

	for (unsigned i = 0; i < ARRAY_SIZE(sizes); i++) {
		reset();
		struct ppe_flow_request req = host_request(PPE_HOST_IPV4 + i);
		unsigned index = 0x1000 + model_host_index(req.row);

		assert(!memcmp(req.row, golden[i], sizeof(req.row)));
		assert(!execute(&req));
		assert(!reply.rejected && reply.index == index);
		assert(mmio.staged[2] == sizes[i] && !mmio.staged[0]);
		assert(mmio.hosts[index - 0x1000].used);
		assert(!execute(&req) && reply.rejected);
		req.operation = PPE_FLOW_LOOKUP;
		assert(!execute(&req) && !reply.rejected && reply.index == index);
		assert(mmio.staged[3] == sizes[i] && !mmio.staged[1]);
		assert(!memcmp(reply.row, golden[i], sizeof(req.row)));
		req.address = PPE_FLOW_BY_INDEX;
		req.index = index;
		assert(!execute(&req) && !reply.rejected);
		assert(mmio.last_command == (0x743 | index << 11));
		req.operation = PPE_FLOW_DELETE;
		assert(!execute(&req) && !reply.rejected);
		assert(!mmio.hosts[index - 0x1000].used);
	}
	puts("PPE host commands: four stock row formats and both addressing modes");
}

static void invalid_host_fields(void)
{
	struct ppe_host_fields f = {
		.shape = PPE_HOST_IPV4,
		.address = {0xc01abcde},
		.valid = true,
	};
	struct ppe_flow_request req, before;
	struct ppe_flow_fields flow_fields = { .shape = PPE_HOST_IPV4 };

	assert(!ppe_host_encode(&f, &req));
	before = req;
	f.destination_info = 0x4000;
	assert(ppe_host_encode(&f, &req) == -ERANGE);
	f.destination_info = 0;
	f.forwarding_command = 4;
	assert(ppe_host_encode(&f, &req) == -ERANGE);
	f.forwarding_command = 0;
	f.vsi = 1;
	assert(ppe_host_encode(&f, &req) == -EINVAL);
	f.vsi = 0;
	f.source[0] = 1;
	assert(ppe_host_encode(&f, &req) == -EINVAL);
	f.source[0] = 0;
	f.address[1] = 1;
	assert(ppe_host_encode(&f, &req) == -EINVAL);
	f.address[1] = 0;
	f.shape = PPE_FLOW_IPV4_5TUPLE;
	assert(ppe_host_encode(&f, &req) == -EINVAL);
	assert(ppe_flow_encode(&flow_fields, &req) == -EINVAL);
	assert(!memcmp(&req, &before, sizeof(req)));

	reset();
	req.operation = PPE_FLOW_LOOKUP;
	req.address = PPE_FLOW_BY_INDEX;
	req.index = 8192;
	assert(execute(&req) == -EINVAL);
	req.address = PPE_FLOW_BY_KEY;
	req.index = 0;
	req.row[0] |= 4;
	assert(execute(&req) == -EINVAL);
	assert(!mmio.accesses);
}

static void cross_table_ownership(void)
{
	reset();
	struct ppe_flow_request host = host_request(PPE_HOST_IPV6_MCAST);
	struct ppe_flow_request req = flow(PPE_FLOW_IPV4_5TUPLE);
	unsigned accesses;

	mmio.delay = 12;
	assert(execute(&host) == -ETIMEDOUT && ticket.serial);
	accesses = mmio.accesses;
	assert(competing(&req) == -EBUSY && mmio.accesses == accesses);
	assert(recover(&req) == -ESTALE && mmio.accesses == accesses);
	assert(!recover(&host) && !ticket.serial);
	mmio.delay = 0;
	assert(!execute(&req) && !reply.rejected);
	assert(mmio.hosts[model_host_index(host.row)].used && mmio.table[19].used);

	/* An orphan result in the other table must not be adopted. */
	reset();
	mmio.completion[3] = 1U << 18;
	assert(execute(&req) == -EPROTO);
	assert(!mmio.submissions && ppe.flow_engine.state == PPE_FLOW_QUARANTINED);
	unchanged_reply();

	reset();
	mmio.delay = 12;
	assert(execute(&req) == -ETIMEDOUT);
	accesses = mmio.accesses;
	assert(competing(&host) == -EBUSY && mmio.accesses == accesses);
	assert(!recover(&req));
	mmio.delay = 0;
	assert(!execute(&host) && !reply.rejected);
	puts("PPE host and flow commands share one exact transaction owner");
}

static void reset_owner(void)
{
	reset();
	mmio.host_index_base = 0;
}

static struct ppe_host_fields owner_fields(u32 address)
{
	return (struct ppe_host_fields) {
		.shape = PPE_HOST_IPV4,
		.address = {address},
		.valid = true,
		.destination_info = 0x1234,
	};
}

static void host_sharing_and_retirement(void)
{
	reset_owner();
	struct ppe_host_fields f = owner_fields(0xc01abcde);
	struct ppe_host_ref a = {}, b = {}, c = {};
	u16 index, second;
	unsigned accesses;

	assert(!ppe_host_acquire(&ppe, &f, &a));
	assert(a.serial && mmio.submissions == 2 && device.allocations == 2);
	assert(!ppe_host_index(&ppe, &a, &index));
	assert(mmio.hosts[index].used);

	/* Reserved bits are not forwarding semantics. */
	mmio.hosts[index].data[0] |= 1U << 31;
	assert(!ppe_host_acquire(&ppe, &f, &b));
	assert(b.serial != a.serial && mmio.submissions == 3 && device.allocations == 3);
	assert(!ppe_host_index(&ppe, &b, &second) && second == index);
	f.destination_info++;
	accesses = mmio.accesses;
	assert(ppe_host_acquire(&ppe, &f, &c) == -EEXIST);
	assert(!c.serial && mmio.accesses == accesses);
	f.destination_info--;

	struct ppe_host_ref stale = a;
	assert(!ppe_host_release(&ppe, &a));
	assert(!a.owner && !a.serial && mmio.submissions == 3);
	assert(mmio.hosts[index].used && device.allocations == 2);
	assert(ppe_host_release(&ppe, &stale) == -ESTALE);
	assert(ppe_host_index(&ppe, &stale, &second) == -ESTALE);
	assert(!ppe_host_index(&ppe, &b, &second));
	assert(!ppe_host_release(&ppe, &b));
	assert(!b.serial && !mmio.hosts[index].used && !device.allocations);
	assert(mmio.submissions == 5);

	/* Old consumers do not acquire authority on index reuse. */
	assert(!ppe_host_acquire(&ppe, &f, &c));
	assert(c.serial != stale.serial);
	assert(!ppe_host_index(&ppe, &c, &second) && second == index);
	assert(ppe_host_release(&ppe, &stale) == -ESTALE);
	assert(!ppe_host_release(&ppe, &c));
	assert(!device.allocations);
	puts("PPE host owner: exact sharing, independent refs, verified final retirement and reuse");
}

static void host_recovery(void)
{
	reset_owner();
	struct ppe_host_fields f = owner_fields(0xc01abcde);
	struct ppe_host_ref a = {}, b = {};
	struct ppe_flow_request flow_req = flow(PPE_FLOW_IPV4_5TUPLE);
	u16 index = 0xffff;
	unsigned accesses;

	/* The command reached hardware, but its result was delayed. */
	mmio.delay = 12;
	assert(ppe_host_acquire(&ppe, &f, &a) == -ETIMEDOUT);
	assert(a.serial && mmio.submissions == 1 && mmio.hosts[30].used);
	assert(ppe_host_index(&ppe, &a, &index) == -ESTALE && index == 0xffff);
	accesses = mmio.accesses;
	assert(ppe_host_acquire(&ppe, &f, &b) == -EBUSY);
	assert(competing(&flow_req) == -EBUSY);
	assert(mmio.accesses == accesses);
	assert(ppe_host_resume(&ppe, &b) == -ESTALE);
	mmio.delay = 0;
	assert(!ppe_host_resume(&ppe, &a));
	assert(mmio.submissions == 2 && !ppe_host_index(&ppe, &a, &index) && index == 30);

	/* Failed readback after the result was consumed is recoverable. */
	mmio.fail_reg = HOST_RESULT_DATA + 4;
	mmio.fail_reg_read = true;
	assert(ppe_host_acquire(&ppe, &f, &b) == -EIO);
	assert(b.serial && mmio.submissions == 3);
	assert(ppe_host_index(&ppe, &b, &index) == -ESTALE);
	assert(!ppe_host_resume(&ppe, &b));
	assert(mmio.submissions == 3 && !ppe_host_index(&ppe, &b, &index));
	assert(!ppe_host_release(&ppe, &a));

	/* Failed delete write that reached the device must not be replayed. */
	mmio.fail_reg = HOST_WRITE_COMMAND;
	mmio.fail_reg_write = true;
	mmio.fail_reaches_device = true;
	assert(ppe_host_release(&ppe, &b) == -EIO);
	assert(b.serial && !mmio.hosts[30].used && mmio.submissions == 5);
	assert(ppe_host_index(&ppe, &b, &index) == -EBUSY);
	assert(!ppe_host_resume(&ppe, &b));
	assert(!b.serial && !device.allocations && mmio.submissions == 5);

	/* Failure before any command publication releases a provisional ref. */
	reset_owner();
	mmio.fail_reg = HOST_WRITE_DATA + 4;
	mmio.fail_reg_write = true;
	assert(ppe_host_acquire(&ppe, &f, &a) == -EIO);
	assert(!a.serial && !mmio.submissions && !device.allocations);
	assert(!ppe_host_acquire(&ppe, &f, &a));
	assert(!ppe_host_release(&ppe, &a));
	puts("PPE host owner: delayed insert, consumed-result recovery and exact delete recovery");
}

static void host_collisions_and_foreign(void)
{
	reset_owner();
	struct ppe_host_fields f = owner_fields(0xc01abcde);
	struct ppe_host_fields collision = owner_fields(0xc01abcfe);
	struct ppe_host_ref a = {}, b = {};
	u16 index;

	/* A different key with the same model hash must not overwrite
	 * the old host or leave the provider unusable after rejection.
	 */
	assert(!ppe_host_acquire(&ppe, &f, &a));
	assert(!ppe_host_index(&ppe, &a, &index));
	assert(ppe_host_acquire(&ppe, &collision, &b) == -EREMOTEIO);
	assert(!b.serial && device.allocations == 2);
	assert(mmio.hosts[index].data[1] == f.address[0]);
	assert(!ppe_host_index(&ppe, &a, &index));
	collision.address[0]++;
	assert(!ppe_host_acquire(&ppe, &collision, &b));
	assert(!ppe_host_release(&ppe, &b));
	assert(!ppe_host_release(&ppe, &a));

	/* A rejected command that nevertheless left a matching row is
	 * not ordinary capacity/collision failure. Retain the reference.
	 */
	reset_owner();
	mmio.inserted_but_reject = true;
	assert(ppe_host_acquire(&ppe, &f, &a) == -EPROTO);
	assert(a.serial && mmio.hosts[30].used && device.allocations == 2);
	assert(ppe_host_resume(&ppe, &a) == -EIO);
	assert(ppe_host_acquire(&ppe, &f, &b) == -EIO);
	reset_owner();
	a = (struct ppe_host_ref) {};

	/* Never adopt a foreign valid row left in the original table. */
	mmio.hosts[20].used = true;
	mmio.hosts[20].data[0] = 1;
	assert(ppe_host_acquire(&ppe, &f, &a) == -EEXIST);
	assert(!a.serial && !device.allocations && !mmio.submissions);
	assert(ppe_host_acquire(&ppe, &f, &a) == -EIO);

	reset_owner();
	assert(!ppe_host_acquire(&ppe, &f, &a));
	assert(!ppe_host_index(&ppe, &a, &index));
	mmio.hosts[index].data[0] ^= 1U << 3; /* foreign action */
	assert(ppe_host_release(&ppe, &a) == -EPROTO);
	assert(a.serial && mmio.hosts[index].used && mmio.submissions == 3);
	assert(ppe_host_resume(&ppe, &a) == -EIO);
	puts("PPE host owner: collision recovery, no foreign adoption, changed-row retirement refusal");
}

static void host_alignment_and_allocation(void)
{
	reset_owner();
	struct ppe_host_fields f = {
		.shape = PPE_HOST_IPV6_MCAST,
		.address = {0xff020000, 0x12345678, 0x9abcdef0, 0x11223344},
		.source = {0x20010db8, 0x456789ab, 0x901abcde, 0xf2356789},
		.vsi = 0x37,
		.valid = true,
	};
	struct ppe_host_ref a = {};
	struct ppe_flow_request raw;
	u16 index;

	assert(!ppe_host_encode(&f, &raw));
	struct ppe_flow_fields invalid = { .shape = raw.shape };
	struct ppe_host_ref no_host = {};
	struct ppe_owned_flow_ref no_flow = {};
	struct ppe_flow_metadata no_meta = {};
	assert(ppe_owned_flow_install(&ppe, &invalid, &no_meta, &no_host, NULL, NULL, &no_flow) == -EINVAL);
	assert(!mmio.accesses);
	fail_allocation = true;
	assert(ppe_host_acquire(&ppe, &f, &a) == -ENOMEM);
	assert(!mmio.submissions && !a.serial);
	fail_allocation = false;
	assert(!ppe_host_acquire(&ppe, &f, &a));
	assert(!ppe_host_index(&ppe, &a, &index) && !(index % 4));
	assert(!ppe_host_release(&ppe, &a));
	assert(!device.allocations);

	reset_owner();
	mmio.wrong_index = true;
	assert(ppe_host_acquire(&ppe, &f, &a) == -EPROTO);
	assert(a.serial && mmio.submissions == 1);
	assert(ppe_host_resume(&ppe, &a) == -EIO);
	puts("PPE host owner: exact aligned span, allocation failure and raw-host bypass rejection");
}

static void reset_generation(void)
{
	reset_owner();
	struct ppe_host_fields f = owner_fields(0xc01abcde);
	struct ppe_host_ref old = {}, current = {};
	struct ppe_flow_request req = flow(PPE_FLOW_IPV4_5TUPLE);
	struct ppe_flow_ticket prior;
	u16 index;

	assert(!ppe_host_acquire(&ppe, &f, &old));
	reset_owner(); /* same provider allocation address, different reset */
	assert(!ppe_host_acquire(&ppe, &f, &current));
	assert(old.owner == current.owner && old.serial == current.serial);
	assert(old.generation != current.generation);
	assert(ppe_host_release(&ppe, &old) == -ESTALE);
	assert(!ppe_host_index(&ppe, &current, &index));
	assert(!ppe_host_release(&ppe, &current));

	reset();
	mmio.delay = 12;
	assert(execute(&req) == -ETIMEDOUT);
	prior = ticket;
	reset();
	mmio.delay = 12;
	assert(execute(&req) == -ETIMEDOUT);
	assert(prior.owner == ticket.owner && prior.serial == ticket.serial);
	assert(prior.generation != ticket.generation);
	assert(raw_execute(&ppe, &req, &prior, &reply) == -ESTALE);
	assert(!recover(&req));
	puts("PPE reset generation: stale command and host receipts cannot alias a new provider");
}

/* INDEXED_OWNER_TESTS */

/* FLOW_OWNER_TESTS */

int main(void)
{
	flow_owner_tests();
	indexed_owner_tests();
	reset_generation();
	host_sharing_and_retirement();
	host_recovery();
	host_collisions_and_foreign();
	host_alignment_and_allocation();
	host_lifecycles();
	invalid_host_fields();
	cross_table_ownership();
	encoding();
	lifecycles();
	invalid_requests();
	wrap_and_wrong_format();
	publication_faults(flow(PPE_FLOW_IPV6_5TUPLE), false, 9);
	lookup_faults(flow(PPE_FLOW_IPV6_5TUPLE), false, 9);
	publication_faults(host_request(PPE_HOST_IPV6_MCAST), true, 10);
	lookup_faults(host_request(PPE_HOST_IPV6_MCAST), true, 10);
	late_and_stale_recovery();
	foreign_provider();
	key_retirement();
	completion_faults();
	reset();
	puts("PPE original flow command engine: all cases passed");
	return 0;
}
