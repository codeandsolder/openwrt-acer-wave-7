/* SPDX-License-Identifier: GPL-2.0-only */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
#define BIT(n) (1U << (n))
#define GENMASK(h, l) ((UINT32_MAX >> (31 - (h))) & (UINT32_MAX << (l)))
#define FIELD_MAX(mask) ((mask) >> __builtin_ctz(mask))
#define FIELD_GET(mask, v) (((v) & (mask)) >> __builtin_ctz(mask))
#define FIELD_PREP(mask, v) (((u32)(v) << __builtin_ctz(mask)) & (mask))

struct mutex { bool held; };
static void mutex_init(struct mutex *lock) { lock->held = false; }
static void mutex_lock(struct mutex *lock) { assert(!lock->held); lock->held = true; }
static void mutex_unlock(struct mutex *lock) { assert(lock->held); lock->held = false; }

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
	ROW_COUNT = 32
};
struct cell {
	bool used;
	u32 data[9];
};
struct regmap {
	struct cell table[ROW_COUNT];
	u32 staging[2][9], data[9], completion[2];
	unsigned staged[2], accesses, submissions, reads, writes;
	unsigned delay, result_delay, force_count;
	int fail_access;
	bool fail_reaches_device, no_result, wrong_id, wrong_index, force_reject;
	bool busy[2];
	u32 last_command;
};
enum ppe_type { IPQ9574_PPE, IPQ5424_PPE, IPQ5332_PPE };
struct ppe_device {
	enum ppe_type type;
	struct regmap *regmap;
	struct ppe_flow_engine flow_engine;
};

static bool fault(struct regmap *map)
{
	return (int)map->accesses++ == map->fail_access;
}

static unsigned key_index(const u32 *row)
{
	/* A model of collision/slot selection, not the driver's hash logic. */
	return row[3] % ROW_COUNT;
}

static void submit(struct regmap *map, unsigned bank, u32 command)
{
	unsigned op = (command >> 5) & 7;
	bool by_index = command & (1U << 10);
	unsigned index = by_index ? (command >> 12) & 0xfff :
		key_index(map->staging[bank]);
	bool rejected = map->force_reject || index >= ROW_COUNT;

	assert((command & 0x300) == 0x300);
	assert(!(command & 0xff000810));
	assert(!map->completion[bank]);
	assert(bank == (op == 2));
	if (!rejected) {
		struct cell *cell = &map->table[index];

		if (op == 0) {
			assert(!by_index);
			rejected = cell->used;
			if (!rejected) {
				cell->used = true;
				memcpy(cell->data, map->staging[bank], sizeof(cell->data));
			}
		} else if (op == 1) {
			rejected = !cell->used;
			if (!rejected)
				cell->used = false;
		} else {
			assert(op == 2);
			rejected = !cell->used;
			if (!rejected)
				memcpy(map->data, cell->data, sizeof(map->data));
		}
	}
	map->last_command = command;
	map->submissions++;
	map->result_delay = map->delay;
	if (map->no_result)
		return;
	if (map->wrong_index)
		index = (index + 1) & 0xfff;
	map->completion[bank] =
		((command + map->wrong_id) & 15) |
		(rejected ? 16 : 0) | (index << 5) |
		((map->force_count ? map->force_count : 1) << 17);
}

static int regmap_write(struct regmap *map, u32 reg, u32 value)
{
	bool fail = fault(map);

	map->writes++;
	if (fail && !map->fail_reaches_device)
		return -EIO;
	if (reg == WRITE_COMMAND || reg == READ_COMMAND) {
		submit(map, reg == READ_COMMAND, value);
	} else {
		unsigned bank = reg >= READ_DATA;
		u32 offset = reg - (bank ? READ_DATA : WRITE_DATA);

		assert(!(offset % 4) && offset / 4 < 9);
		map->staging[bank][offset / 4] = value;
		map->staged[bank]++;
	}
	return fail ? -EIO : 0;
}

static int regmap_read(struct regmap *map, u32 reg, u32 *value)
{
	map->reads++;
	if (fault(map))
		return -EIO;
	switch (reg) {
	case WRITE_COMMAND:
	case READ_COMMAND:
		*value = map->busy[reg == READ_COMMAND] ? 1U << 25 : 0;
		break;
	case WRITE_RESULT:
	case READ_RESULT: {
		unsigned bank = reg == READ_RESULT;

		if (map->completion[bank] && map->result_delay) {
			map->result_delay--;
			*value = 0;
		} else {
			*value = map->completion[bank];
			map->completion[bank] = 0;
		}
		break;
	}
	default:
		assert(reg >= RESULT_DATA && reg < RESULT_DATA + 36);
		*value = map->data[(reg - RESULT_DATA) / 4];
	}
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
static struct ppe_flow_reply reply, unchanged;
static struct ppe_flow_ticket ticket;

static int execute(const struct ppe_flow_request *req)
{
	return ppe_flow_engine_execute(&ppe, req, &ticket, &reply);
}

static int recover(const struct ppe_flow_request *req)
{
	return ppe_flow_engine_recover(&ppe, req, &ticket, &reply);
}

static int competing(const struct ppe_flow_request *req)
{
	struct ppe_flow_ticket other = {};

	int ret = ppe_flow_engine_execute(&ppe, req, &other, &reply);
	assert(!other.serial && !other.owner);
	return ret;
}

static void reset(void)
{
	memset(&mmio, 0, sizeof(mmio));
	mmio.fail_access = -1;
	memset(&ppe, 0, sizeof(ppe));
	ppe.type = IPQ5332_PPE;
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
		mmio.delay = 2;
		assert(!execute(&req));
		assert(!reply.rejected && reply.index == 19);
		assert(mmio.table[19].used && mmio.staged[0] == sizes[shape]);
		assert(mmio.staged[1] == 0 && mmio.last_command == 0x300);
		assert(!memcmp(mmio.table[19].data, req.row, sizes[shape] * sizeof(u32)));

		/* Collision is a definite result, not a successful installation. */
		assert(!execute(&req));
		assert(reply.rejected && mmio.table[19].used);
		req.operation = PPE_FLOW_LOOKUP;
		assert(!execute(&req));
		assert(!reply.rejected && reply.index == 19);
		assert(mmio.staged[1] == sizes[shape]);
		assert(!memcmp(reply.row, req.row, sizes[shape] * sizeof(u32)));
		for (unsigned i = sizes[shape]; i < 9; i++)
			assert(!reply.row[i]);

		req.address = PPE_FLOW_BY_INDEX;
		req.index = 19;
		assert(!execute(&req));
		assert(!reply.rejected && reply.index == 19);
		assert(mmio.last_command == (0x700 | (19U << 12) | (2U << 5) | 3));
		assert(mmio.staged[1] == sizes[shape]);

		req.operation = PPE_FLOW_DELETE;
		assert(!execute(&req));
		assert(!reply.rejected && !mmio.table[19].used);
		assert(mmio.staged[0] == 2 * sizes[shape]);
		assert(!execute(&req));
		assert(reply.rejected && !mmio.table[19].used);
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
	req.index = 19;
	for (unsigned i = 1; i < 50; i++) {
		assert(!execute(&req));
		assert((mmio.last_command & 15) == i % 16);
		assert(!reply.rejected && reply.index == 19);
	}
	req.shape = PPE_FLOW_IPV4_5TUPLE;
	reply = unchanged;
	assert(execute(&req) == -EPROTOTYPE);
	unchanged_reply();
	assert(ppe.flow_engine.state == PPE_FLOW_IDLE && !ticket.serial);
	req.shape = PPE_FLOW_IPV6_5TUPLE;
	assert(!execute(&req));
}

static void publication_faults(void)
{
	struct ppe_flow_request req = flow(PPE_FLOW_IPV6_5TUPLE);
	unsigned total;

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
			if (i >= 4 && i < 13) {
				assert(!mmio.submissions && ppe.flow_engine.state == PPE_FLOW_IDLE);
				assert(!ticket.serial && !execute(&req));
				assert(!reply.rejected && mmio.table[19].used);
			} else if (i < 4) {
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
				if (i == 13 && !mode) {
					/* A failed write that never reached hardware is
					 * indistinguishable from an arbitrarily late one.
					 */
					assert(recover(&req) == -ETIMEDOUT);
					assert(ticket.serial && !mmio.table[19].used);
					unchanged_reply();
				} else {
					assert(!recover(&req));
					assert(!ticket.serial && !reply.rejected && mmio.table[19].used);
				}
				assert(mmio.submissions == submissions);
			}
		}
	printf("PPE flow command faults: %u before/after-access failures; exact observation, no replay\n", 2 * total);
}

static void lookup_faults(void)
{
	struct ppe_flow_request req = flow(PPE_FLOW_IPV6_5TUPLE);
	unsigned total, initial;

	reset();
	assert(!execute(&req));
	req.operation = PPE_FLOW_LOOKUP;
	initial = mmio.accesses;
	assert(!execute(&req));
	total = mmio.accesses - initial;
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
		assert(mmio.table[19].used);
		mmio.fail_access = -1;
		if (i >= 4 && i < 13) {
			assert(ppe.flow_engine.state == PPE_FLOW_IDLE && !ticket.serial);
			assert(!execute(&req));
			assert(!reply.rejected && reply.index == 19);
		} else if (i < 4) {
			unsigned accesses = mmio.accesses;

			assert(ppe.flow_engine.state == PPE_FLOW_QUARANTINED);
			assert(competing(&req) == -EIO && mmio.accesses == accesses);
		} else {
			unsigned submissions = mmio.submissions;
			assert(ticket.serial);
			assert(ppe.flow_engine.state ==
			       (i < 15 ? PPE_FLOW_AWAITING : PPE_FLOW_READBACK));
			assert(competing(&req) == -EBUSY);
			assert(!recover(&req));
			assert(!ticket.serial && !reply.rejected && reply.index == 19);
			assert(!memcmp(reply.row, req.row, sizeof(req.row)));
			assert(mmio.submissions == submissions);
		}
	}
	printf("PPE flow lookup faults: %u failures across staging, submission, result and row readback\n", total);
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
	assert(ppe_flow_engine_recover(&ppe, &req, &stale, &reply) == -ESTALE);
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
	assert(ppe_flow_engine_execute(&other, &req, &other_ticket, &reply) == -ETIMEDOUT);
	assert(ticket.serial == other_ticket.serial);
	unsigned accesses = other_map.accesses;
	assert(ppe_flow_engine_recover(&other, &req, &ticket, &reply) == -ESTALE);
	assert(other_map.accesses == accesses);
	assert(!ppe_flow_engine_recover(&other, &req, &other_ticket, &reply));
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
	static const u32 golden[4][9] = {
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

int main(void)
{
	encoding();
	lifecycles();
	invalid_requests();
	wrap_and_wrong_format();
	publication_faults();
	lookup_faults();
	late_and_stale_recovery();
	foreign_provider();
	key_retirement();
	completion_faults();
	puts("PPE original flow command engine: all cases passed");
	return 0;
}
