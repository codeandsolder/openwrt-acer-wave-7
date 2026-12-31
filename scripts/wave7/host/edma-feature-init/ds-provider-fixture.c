/* SPDX-License-Identifier: GPL-2.0-only */
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef uint32_t u32;
typedef uint64_t u64;
typedef uint64_t dma_addr_t;
#define U8_MAX UINT8_MAX
#define U16_MAX UINT16_MAX
#define U32_MAX UINT32_MAX
#define U64_MAX UINT64_MAX
#define EPROBE_DEFER 517
#define GFP_KERNEL 0
#define GFP_DMA32 1
#define __GFP_ZERO 2
#define DMA_BIDIRECTIONAL 0
#define DMA_MAPPING_ERROR UINT64_MAX
#define DL_FLAG_AUTOREMOVE_CONSUMER 1
#define EXPORT_SYMBOL_GPL(name)
#define min(a,b) ((a) < (b) ? (a) : (b))
#define cpu_to_le32(a) (a)
#define le32_to_cpu(a) (a)
#define BIT(n) (1UL << (n))
#define GENMASK(h,l) ((u32)((UINT32_MAX >> (31 - (h))) & (UINT32_MAX << (l))))
#define DIV_ROUND_UP(n,d) (((n)+(d)-1)/(d))
#define ARRAY_SIZE(x) (sizeof(x) / sizeof((x)[0]))
#define IS_ALIGNED(x, a) (!((x) & ((a) - 1)))
#define ERR_PTR(n) ((void *)(intptr_t)(n))
#define WARN_ON(c) ({ bool warning = !!(c); assert(!warning); warning; })
static bool is_power_of_2(u32 n) { return n && !(n & (n - 1)); }
struct mutex { bool held; };
#define DEFINE_MUTEX(n) struct mutex n = {0}
static void mutex_init(struct mutex *m) { m->held = false; }
static void mutex_lock(struct mutex *m) { assert(!m->held); m->held = true; }
static void mutex_unlock(struct mutex *m) { assert(m->held); m->held = false; }
struct device {
	bool locked, bound;
	unsigned refs;
	void *resource;
	struct device *parent;
};
enum { NETREG_REGISTERED = 1, NETREG_UNREGISTERING };
enum { ARPHRD_ETHER = 1, NETDEV_UNREGISTER = 2, NOTIFY_DONE = 0 };
struct net;
struct net_device {
	struct device dev;
	int reg_state, type, ifindex;
	struct net *net;
	unsigned refs;
};
typedef bool netdevice_tracker;
struct notifier_block {
	int (*notifier_call)(struct notifier_block *, unsigned long, void *);
};
struct netdev_notifier_info { struct net_device *dev; };
static struct notifier_block *netdev_notifier;
static bool rtnl_locked;
#define ASSERT_RTNL() assert(rtnl_locked)
#define READ_ONCE(x) (x)
static struct net_device *netdev_notifier_info_to_dev(const struct netdev_notifier_info *info)
{
	return info->dev;
}
static int register_netdevice_notifier(struct notifier_block *nb)
{
	assert(!netdev_notifier);
	netdev_notifier = nb;
	return 0;
}
static int unregister_netdevice_notifier(struct notifier_block *nb)
{
	assert(netdev_notifier == nb);
	netdev_notifier = NULL;
	return 0;
}
static void netdev_hold(struct net_device *dev, netdevice_tracker *tracker, int gfp)
{
	assert(rtnl_locked && !*tracker && dev->reg_state == NETREG_REGISTERED);
	*tracker = true;
	dev->refs++;
}
static void netdev_put(struct net_device *dev, netdevice_tracker *tracker)
{
	assert(*tracker && dev->refs);
	*tracker = false;
	dev->refs--;
}
static void netdev_unregister(struct net_device *dev)
{
	struct netdev_notifier_info info = { dev };

	assert(rtnl_locked && netdev_notifier);
	dev->reg_state = NETREG_UNREGISTERING;
	netdev_notifier->notifier_call(netdev_notifier, NETDEV_UNREGISTER, &info);
	assert(!dev->refs);
}
/* Minimal flowtable callback and namespace environment. The provider
 * implementation below is compiled unchanged from the kernel source.
 */
struct net { struct net_device *devices[4]; };
static struct net *dev_net(const struct net_device *dev) { return dev->net; }
static bool net_eq(const struct net *a, const struct net *b) { return a == b; }
static struct net_device *netdev_get_by_index(struct net *net, int ifindex,
					      netdevice_tracker *tracker, int gfp)
{
	assert(!rtnl_locked);
	for (unsigned i = 0; i < ARRAY_SIZE(net->devices); i++) {
		struct net_device *dev = net->devices[i];
		if (dev && dev->ifindex == ifindex && dev->reg_state == NETREG_REGISTERED) {
			dev->refs++;
			*tracker = true;
			return dev;
		}
	}
	return NULL;
}
enum { FLOW_CLS_REPLACE, FLOW_CLS_DESTROY };
enum { FLOW_DISSECTOR_KEY_META };
enum { FLOW_ACTION_REDIRECT, FLOW_ACTION_REDIRECT_INGRESS, FLOW_ACTION_MIRRED,
	FLOW_ACTION_MIRRED_INGRESS, FLOW_ACTION_DROP, FLOW_ACTION_TRAP,
	FLOW_ACTION_GOTO, FLOW_ACTION_JUMP, FLOW_ACTION_MANGLE,
	FLOW_ACTION_ACCEPT, FLOW_ACTION_CONTINUE };
struct flow_dissector_key_meta { int ingress_ifindex; };
struct flow_match_meta { const struct flow_dissector_key_meta *key, *mask; };
struct flow_action_entry { int id; struct net_device *dev; };
struct flow_action { int num_entries; struct flow_action_entry entries[4]; };
struct flow_rule {
	bool has_meta;
	struct flow_dissector_key_meta key, mask;
	struct flow_action action;
};
struct flow_cls_offload { int command; struct flow_rule *rule; };
static struct flow_rule *flow_cls_offload_flow_rule(const struct flow_cls_offload *cls)
{ return cls->rule; }
static bool flow_rule_match_key(const struct flow_rule *rule, int key)
{ assert(key == FLOW_DISSECTOR_KEY_META); return rule->has_meta; }
static void flow_rule_match_meta(const struct flow_rule *rule, struct flow_match_meta *meta)
{ meta->key = &rule->key; meta->mask = &rule->mask; }
#define flow_action_for_each(i, act, actions) \
	for ((i) = 0, (act) = (actions)->entries; (i) < (actions)->num_entries; (i)++, (act)++)

struct resource { void (*release)(struct device *, void *); max_align_t data[]; };
static bool fail_devres, fail_link, fail_alloc, fail_module;
static unsigned module_refs, heap_leases;
#define THIS_MODULE NULL
static bool try_module_get(void *unused) { if (fail_module) return false; module_refs++; return true; }
static void module_put(void *unused) { assert(module_refs); module_refs--; }
static void *kvzalloc(size_t bytes, int flags) { if (fail_alloc) return NULL; void *p = calloc(1, bytes); assert(p); heap_leases++; return p; }
static void kvfree(void *p) { assert(p && heap_leases); heap_leases--; free(p); }
static void *devres_alloc(void (*release)(struct device *, void *), size_t bytes, int flags)
{
	if (fail_devres) return NULL;
	struct resource *r = calloc(1, sizeof(*r) + bytes);
	assert(r); r->release = release; return r->data;
}
static struct resource *resource_of(void *p) { return (void *)((char *)p - offsetof(struct resource, data)); }
static void devres_free(void *p) { free(resource_of(p)); }
static void devres_add(struct device *d, void *p) { assert(!d->resource); d->resource = p; }
static void unbind(struct device *d)
{
	assert(d->resource);
	resource_of(d->resource)->release(d, d->resource);
	devres_free(d->resource); d->resource = NULL;
}
static bool device_trylock(struct device *d) { if (d->locked) return false; return d->locked = true; }
static bool device_is_bound(struct device *d) { assert(d->locked); return d->bound; }
static void device_unlock(struct device *d) { assert(d->locked); d->locked = false; }
static void *device_link_add(struct device *c, struct device *s, unsigned flags)
{ assert(c != s && s->locked && s->bound && flags == DL_FLAG_AUTOREMOVE_CONSUMER); return fail_link ? NULL : s; }
static struct device *get_device(struct device *d) { d->refs++; return d; }
static void put_device(struct device *d) { assert(d->refs); d->refs--; }
/* DEFINITIONS */
/* Sparse real-address register model. Faults can occur before a write,
 * after it reached the device, or while observing its readback.
 */
struct regmap { u32 words[0xc00000 / 4]; };
static struct regmap mmio, original;
static unsigned reads, writes, barriers, read_barriers, full_barriers;
static bool allow_controls;
static void dma_rmb(void) { read_barriers++; }
static void dma_mb(void) { full_barriers++; }
static void dma_wmb(void) { barriers++; }
static int fail_read = -1, fail_write = -1, fail_restore = -1;
static bool write_reaches_device = true;
static int lost_write = -1;
static int regmap_read(struct regmap *map, u32 reg, u32 *value)
{
	assert(map == &mmio && !(reg % 4) && reg / 4 < ARRAY_SIZE(map->words));
	if ((int)reads++ == fail_read) return -EIO;
	*value = map->words[reg / 4];
	return 0;
}
static int regmap_update_bits(struct regmap *map, u32 reg, u32 mask, u32 value)
{
	assert(map == &mmio && !(reg % 4) && reg / 4 < ARRAY_SIZE(map->words));
	/* A registration cannot ever enable either engine or IRQ. */
	if (!allow_controls) {
		assert(reg != EDMA_BASE_OFFSET + EDMA_REG_RXFILL_RING_EN(1));
		assert(reg != EDMA_BASE_OFFSET + EDMA_REG_RXDESC_CTRL(3));
		assert(reg != EDMA_BASE_OFFSET + EDMA_REG_TXDESC_CTRL(4));
		assert(reg != EDMA_BASE_OFFSET + EDMA_REG_RXDESC_DISABLE(3));
		assert(reg != EDMA_BASE_OFFSET + EDMA_REG_RXFILL_DISABLE(1));
	}
	assert(reg != EDMA_BASE_OFFSET + EDMA_REG_RXFILL_INT_MASK(1));
	assert(reg != EDMA_BASE_OFFSET + EDMA_REG_RXDESC_INT_MASK(3));
	assert(reg != EDMA_BASE_OFFSET + EDMA_REG_TX_INT_MASK(2));
	/* Neither node may rewind a hardware-owned index. */
	for (u32 n = 0; n < 2; n++) {
		assert(reg != EDMA_BASE_OFFSET + EDMA_REG_RXFILL_CONS_IDX(1 + 4 * n));
		assert(reg != EDMA_BASE_OFFSET + EDMA_REG_TXCMPL_PROD_IDX(2 + 4 * n));
		assert(reg != EDMA_BASE_OFFSET + EDMA_REG_RXDESC_PROD_IDX(3 + 4 * n));
		assert(reg != EDMA_BASE_OFFSET + EDMA_REG_TXDESC_CONS_IDX(4 + 4 * n));
	}
	unsigned i = writes++;
	bool fail = (int)i == fail_write || (int)i == fail_restore;
	if ((int)i != lost_write && (!fail || write_reaches_device))
		map->words[reg / 4] = (map->words[reg / 4] & ~mask) | (value & mask);
	return fail ? -EIO : 0;
}
static u32 *reg(u32 offset) { return &mmio.words[(EDMA_BASE_OFFSET + offset) / 4]; }
static u32 *ppe_reg(u32 address) { return &mmio.words[address / 4]; }
struct ppe_device { struct device *dev; struct regmap *regmap; unsigned num_ports; };
struct edma_hw_info { u32 max_ports; };
struct edma_context {
	struct ppe_device *ppe_dev;
	const struct edma_hw_info *hw_info;
	struct net_device **netdev_arr;
	struct edma_ds_layout ds_layout;
	int ds_error;
	u64 ds_generation;
	struct qcom_ppe_ds_lease *ds_owner[EDMA_DS_MAX_NODES];
	bool ds_poisoned[EDMA_DS_MAX_NODES];
};
static struct device supplier = { .bound = true };
static struct ppe_device ppe = { &supplier, &mmio, 4 };
static struct net_device physical = {
	.dev.parent = &supplier, .reg_state = NETREG_REGISTERED, .type = ARPHRD_ETHER,
};
static struct net_device *netdev_arr[] = { NULL, &physical, NULL };
static const struct edma_hw_info hw_info = { .max_ports = ARRAY_SIZE(netdev_arr) };
static struct edma_context context = { .ppe_dev = &ppe, .hw_info = &hw_info,
	.netdev_arr = netdev_arr, .ds_layout = { .count = 2, .nodes = {
	{ .rings = {1,2,3,4}, .queue_start = 32, .queue_count = 8, .irqs = {11,12,13} },
	{ .rings = {5,6,7,8}, .queue_start = 40, .queue_count = 8, .irqs = {21,22,23} }
}} };
static struct { void *cpu; size_t bytes; dma_addr_t address; } allocations[8];
static unsigned attempts, live, frees;
static int fail_at = -1, bad_at = -1;
static dma_addr_t bad_address;
static void *dma_alloc_coherent(struct device *d, size_t bytes, dma_addr_t *address, int flags)
{
	assert(d == &supplier && d->refs && (context.ds_owner[0] || context.ds_owner[1]));
	unsigned i = attempts++;
	assert(i < ARRAY_SIZE(allocations));
	if ((int)i == fail_at) return NULL;
	void *p = malloc(bytes); assert(p); memset(p, 0xab, bytes);
	*address = (int)i == bad_at ? bad_address : 0x100000 + i * 0x200000;
	allocations[live++] = (typeof(allocations[0])) { p, bytes, *address };
	return p;
}
static void dma_free_coherent(struct device *d, size_t bytes, void *p, dma_addr_t address)
{
	assert(d == &supplier && d->refs && (context.ds_owner[0] || context.ds_owner[1]) && live);
	assert(allocations[live-1].cpu == p && allocations[live-1].bytes == bytes && allocations[live-1].address == address);
	live--; frees++; free(p);
}
struct page { unsigned id, order, maps; unsigned char *ram; };
static unsigned page_attempts, pages_live, page_frees, map_attempts, maps_live, unmaps;
static int fail_page = -1, fail_map = -1, bad_map = -1;
static dma_addr_t bad_shared_address;
static unsigned get_order(size_t bytes)
{
	unsigned order = 0;
	while (((size_t)4096 << order) < bytes) order++;
	return order;
}
static struct page *alloc_pages(unsigned flags, unsigned order)
{
	assert(flags == (GFP_KERNEL | GFP_DMA32 | __GFP_ZERO));
	unsigned i = page_attempts++;
	if ((int)i == fail_page) return NULL;
	struct page *p = calloc(1, sizeof(*p)); assert(p);
	p->id = i; p->order = order; p->ram = calloc(1, (size_t)4096 << order); assert(p->ram);
	pages_live++;
	return p;
}
static void __free_pages(struct page *p, unsigned order)
{
	assert(p && p->order == order && !p->maps && pages_live);
	pages_live--; page_frees++; free(p->ram); free(p);
}
static struct { struct device *dev; struct page *page; dma_addr_t addr; size_t bytes; } mappings[8];
static dma_addr_t dma_map_page_no_bounce(struct device *d, struct page *p, size_t offset, size_t bytes, int direction)
{
	assert(d && p && !offset && direction == DMA_BIDIRECTIONAL);
	assert(bytes <= ((size_t)4096 << p->order));
	for (size_t i = 0; i < bytes; i++) assert(!p->ram[i]);
	unsigned i = map_attempts++;
	if ((int)i == fail_map) return DMA_MAPPING_ERROR;
	assert(maps_live < ARRAY_SIZE(mappings));
	assert((p->maps == 0) == (d == &supplier));
	dma_addr_t addr = (int)i == bad_map ? bad_shared_address : 0x10000000 + p->id * 0x200000;
	mappings[maps_live++] = (typeof(mappings[0])) { d, p, addr, bytes };
	p->maps++;
	return addr;
}
static int dma_mapping_error(struct device *d, dma_addr_t addr) { return addr == DMA_MAPPING_ERROR; }
static void dma_unmap_page(struct device *d, dma_addr_t addr, size_t bytes, int direction)
{
	assert(maps_live && direction == DMA_BIDIRECTIONAL);
	const typeof(mappings[0]) *m = &mappings[maps_live - 1];
	assert(m->dev == d && m->addr == addr && m->bytes == bytes && m->page->maps);
	m->page->maps--; maps_live--; unmaps++;
}
/* IMPLEMENTATION */
static void reset_dma(void)
{
	assert(!live && !pages_live && !maps_live);
	attempts = frees = page_attempts = page_frees = map_attempts = unmaps = 0;
	fail_at = bad_at = fail_page = fail_map = bad_map = -1;
}
static void expect_failure(struct qcom_ppe_ds_lease *lease, struct qcom_ppe_ds_counts counts, int error)
{
	struct qcom_ppe_ds_rings out, original;
	memset(&out, 0xaa, sizeof(out)); original = out;
	assert(qcom_ppe_ds_prepare(lease, &counts, &out) == error);
	assert(!memcmp(&out, &original, sizeof(out)) && !live && !pages_live && !maps_live);
}
static void reset_mmio(void)
{
	memset(&mmio, 0, sizeof(mmio));
	/* Nonzero equal producer/consumer indices, in each original ring's
	 * own units. Neighbor fields are deliberately nonzero.
	 */
	*reg(EDMA_REG_RXFILL_PROD_IDX(1)) = *reg(EDMA_REG_RXFILL_CONS_IDX(1)) = 255;
	*reg(EDMA_REG_TXCMPL_PROD_IDX(2)) = *reg(EDMA_REG_TXCMPL_CONS_IDX(2)) = 127;
	*reg(EDMA_REG_RXDESC_PROD_IDX(3)) = *reg(EDMA_REG_RXDESC_CONS_IDX(3)) = 511;
	*reg(EDMA_REG_TXDESC_PROD_IDX(4)) = *reg(EDMA_REG_TXDESC_CONS_IDX(4)) = 1023;
	*reg(EDMA_REG_TXDESC2CMPL_MAP_0_ADDR) = 0xafe731ab;
	*reg(EDMA_REG_RXDESC2FILL_MAP_0_ADDR) = 0xdeadbeef;
	*reg(0xb9000 + 4 * (32 / 4)) = 0x04050607;
	*reg(0xb9000 + 4 * (36 / 4)) = 0x08090a0b;
	*reg(0xb9000 + 4 * (40 / 4)) = 0x0c0d0e0f;
	/* Real initialization leaves both reserved queue spans in ring 0;
	 * stale backpressure in other rows must not couple their producers.
	 */
	*ppe_reg(PPE_RING_Q_MAP_TBL_ADDR + 4) = 0x5a5affff;
	*ppe_reg(PPE_RING_Q_MAP_TBL_ADDR + PPE_RING_Q_MAP_TBL_INC * 12 + 4) = 0x7654ffff;
	*ppe_reg(PPE_RING_Q_MAP_TBL_ADDR + PPE_RING_Q_MAP_TBL_INC * 3 + 4) = 0xaaff0000;
	*ppe_reg(PPE_RING_Q_MAP_TBL_ADDR + PPE_RING_Q_MAP_TBL_INC * 7 + 4) = 0xbbccdd00;
	for (u32 i = 0; i < PPE_UCAST_PRIORITY_MAP_TBL_ENTRIES; i++)
		*ppe_reg(PPE_UCAST_PRIORITY_MAP_TBL_ADDR + i * PPE_UCAST_PRIORITY_MAP_TBL_INC) = 0xabcd000f;
	for (u32 i = 0; i < PPE_UCAST_HASH_MAP_TBL_ENTRIES; i++)
		*ppe_reg(PPE_UCAST_HASH_MAP_TBL_ADDR + i * PPE_UCAST_HASH_MAP_TBL_INC) = 0xbcde00ff;
	original = mmio;
	reads = writes = barriers = read_barriers = full_barriers = 0;
	allow_controls = false;
	fail_read = fail_write = fail_restore = lost_write = -1;
	write_reaches_device = true;
}
static void assert_mmio_restored(void)
{
	assert(!memcmp(&mmio, &original, sizeof(mmio)));
}
/* Original provider must configure every offset in the dedicated
 * profile and leave ordinary physical/host profiles intact. */
static void assert_queue_profile(u32 profile, u32 count)
{
	for (u32 i = 0; i < PPE_QUEUE_INTERNAL_PRI_NUM; i++) {
		u32 reg = PPE_UCAST_PRIORITY_MAP_TBL_ADDR + PPE_UCAST_PRIORITY_MAP_TBL_INC *
			(profile * PPE_QUEUE_INTERNAL_PRI_NUM + i);
		assert((*ppe_reg(reg) & PPE_UCAST_PRIORITY_MAP_TBL_CLASS) == min(i, count - 1));
		assert((*ppe_reg(reg) & ~PPE_UCAST_PRIORITY_MAP_TBL_CLASS) ==
		       (original.words[reg / 4] & ~PPE_UCAST_PRIORITY_MAP_TBL_CLASS));
	}
	for (u32 i = 0; i < PPE_QUEUE_HASH_NUM; i++) {
		u32 reg = PPE_UCAST_HASH_MAP_TBL_ADDR + PPE_UCAST_HASH_MAP_TBL_INC *
			(profile * PPE_QUEUE_HASH_NUM + i);
		assert(!(*ppe_reg(reg) & PPE_UCAST_HASH_MAP_TBL_HASH));
		assert((*ppe_reg(reg) & ~PPE_UCAST_HASH_MAP_TBL_HASH) ==
		       (original.words[reg / 4] & ~PPE_UCAST_HASH_MAP_TBL_HASH));
	}
}

static void registration(struct qcom_ppe_ds_lease *lease,
			 const struct qcom_ppe_ds_counts *counts)
{
	struct qcom_ppe_ds_rings rings;
	struct qcom_ppe_ds_indices indices, untouched = { 0xdead, 0xface, 0xbeef, 0xcafe };
	unsigned all_reads, all_writes;
	reset_mmio();
	assert(qcom_ppe_ds_register(lease, &indices) == -EBUSY && !reads && !writes);
	reset_dma(); assert(!qcom_ppe_ds_prepare(lease, counts, &rings));
	assert(qcom_ppe_ds_register(lease, NULL) == -EINVAL && !reads && !writes);
	/* Every early invalid hardware state is side-effect-free. */
	const u32 blocked[] = { EDMA_REG_RXFILL_RING_EN(1), EDMA_REG_RXDESC_CTRL(3),
		EDMA_REG_TXDESC_CTRL(4), EDMA_REG_RXFILL_BA(1), EDMA_REG_TXCMPL_BA(2),
		EDMA_REG_RXDESC_BA(3), EDMA_REG_TXDESC_BA(4), EDMA_REG_RXDESC_PREHEADER_BA(3),
		EDMA_REG_TXDESC_BA2(4), EDMA_REG_RXFILL_INT_MASK(1), EDMA_REG_RXDESC_INT_MASK(3),
		EDMA_REG_TX_INT_MASK(2), EDMA_REG_RXDESC_RING_SIZE(3) };
	for (unsigned i = 0; i < ARRAY_SIZE(blocked); i++) {
		reset_mmio(); *reg(blocked[i]) = 1; indices = untouched;
		assert(qcom_ppe_ds_register(lease, &indices) == -EBUSY);
		assert(!writes && !memcmp(&indices, &untouched, sizeof(indices)));
	}
	reset_mmio(); *reg(EDMA_REG_TXDESC_CONS_IDX(4)) = 0;
	assert(qcom_ppe_ds_register(lease, &indices) == -EBUSY && !writes);
	reset_mmio(); *reg(EDMA_REG_TXDESC_CONS_IDX(4)) = *reg(EDMA_REG_TXDESC_PROD_IDX(4)) = 1024;
	assert(qcom_ppe_ds_register(lease, &indices) == -EBUSY && !writes);
	reset_mmio();
	ppe.num_ports = EDMA_DS_PROFILE_FIRST + 1;
	assert(qcom_ppe_ds_register(lease, &indices) == -EINVAL && !writes);
	ppe.num_ports = 4;
	reset_mmio();
	assert(!qcom_ppe_ds_register(lease, &indices));
	assert_queue_profile(EDMA_DS_PROFILE_FIRST, 8);
	assert(*ppe_reg(PPE_UCAST_PRIORITY_MAP_TBL_ADDR) == 0xabcd000f);
	assert(*ppe_reg(PPE_UCAST_HASH_MAP_TBL_ADDR) == 0xbcde00ff);
	all_reads = reads; all_writes = writes;
	assert(indices.tcl_head == 511 && indices.reo_tail == 1023);
	assert(indices.refill_producer == 255 && indices.completion_consumer == 127);
	assert(*reg(EDMA_REG_RXFILL_BA(1)) == rings.arrays[QCOM_PPE_DS_FILL].address);
	assert(*reg(EDMA_REG_RXFILL_RING_SIZE(1)) == counts->refill);
	assert(*reg(EDMA_REG_TXCMPL_BA(2)) == rings.arrays[QCOM_PPE_DS_COMPLETION].address);
	assert(*reg(EDMA_REG_TXCMPL_RING_SIZE(2)) == counts->completion);
	assert(*reg(EDMA_REG_RXDESC_BA(3)) == rings.shared[QCOM_PPE_DS_PPE_TO_TCL].address);
	assert(*reg(EDMA_REG_RXDESC_PREHEADER_BA(3)) == rings.arrays[QCOM_PPE_DS_RX_PREHEADER].address);
	assert(*reg(EDMA_REG_RXDESC_RING_SIZE(3)) == counts->tcl);
	assert(*reg(EDMA_REG_TXDESC_BA(4)) == rings.shared[QCOM_PPE_DS_REO_TO_PPE].address);
	assert(*reg(EDMA_REG_TXDESC_BA2(4)) == rings.arrays[QCOM_PPE_DS_TX_SECONDARY].address);
	assert(*reg(EDMA_REG_TXDESC_RING_SIZE(4)) == counts->reo);
	assert(*reg(EDMA_REG_TXDESC2CMPL_MAP_0_ADDR) == ((0xafe731ab & ~(0x1fU << 20)) | (2U << 20)));
	assert(*reg(EDMA_REG_RXDESC2FILL_MAP_0_ADDR) == ((0xdeadbeef & ~(7U << 9)) | (1U << 9)));
	assert(*reg(0xb9000 + 4 * (32 / 4)) == 0x03030303);
	assert(*reg(0xb9000 + 4 * (36 / 4)) == 0x03030303);
	assert(*reg(0xb9000 + 4 * (40 / 4)) == 0x0c0d0e0f);
	assert(*ppe_reg(PPE_RING_Q_MAP_TBL_ADDR + PPE_RING_Q_MAP_TBL_INC * 3 + 4) == 0xaaff00ff);
	assert(*ppe_reg(PPE_RING_Q_MAP_TBL_ADDR + PPE_RING_Q_MAP_TBL_INC * 7 + 4) == 0xbbccdd00);
	assert(*ppe_reg(PPE_RING_Q_MAP_TBL_ADDR + 4) == 0x5a5aff00);
	assert(*ppe_reg(PPE_RING_Q_MAP_TBL_ADDR + PPE_RING_Q_MAP_TBL_INC * 12 + 4) == 0x7654ff00);
	assert(qcom_ppe_ds_register(lease, &indices) == -EBUSY);
	assert(!qcom_ppe_ds_unprepare(lease)); assert_mmio_restored();
	assert(!live && !maps_live && !pages_live);
	/* Fault every read, including the final readback, and every write,
	 * including writes that report failure after reaching hardware.
	 */
	for (unsigned i = 0; i < all_reads; i++) {
		reset_mmio(); reset_dma(); assert(!qcom_ppe_ds_prepare(lease, counts, &rings));
		fail_read = i; indices = untouched;
		assert(qcom_ppe_ds_register(lease, &indices) == -EIO);
		assert(!memcmp(&indices, &untouched, sizeof(indices)));
		assert_mmio_restored(); assert(live == 4 && maps_live == 4);
		assert(!qcom_ppe_ds_unprepare(lease)); assert(!live && !maps_live);
	}
	for (unsigned i = 0; i < all_writes; i++) {
		for (unsigned reached = 0; reached < 2; reached++) {
			reset_mmio(); reset_dma(); assert(!qcom_ppe_ds_prepare(lease, counts, &rings));
			fail_write = i; write_reaches_device = reached; indices = untouched;
			assert(qcom_ppe_ds_register(lease, &indices) == -EIO);
			assert(!memcmp(&indices, &untouched, sizeof(indices)));
			assert_mmio_restored(); assert(live == 4 && maps_live == 4);
			assert(!qcom_ppe_ds_unprepare(lease));
		}
	}
	/* A successful write whose value never reached the device is also
	 * a registration failure, not a basis for a successful receipt.
	 */
	reset_mmio(); reset_dma(); assert(!qcom_ppe_ds_prepare(lease, counts, &rings));
	lost_write = 0; indices = untouched;
	assert(qcom_ppe_ds_register(lease, &indices) == -EIO);
	assert(!memcmp(&indices, &untouched, sizeof(indices)));
	assert_mmio_restored(); assert(!qcom_ppe_ds_unprepare(lease));
	/* A peer can update different packed fields after registration.
	 * Rollback of this node must not replay the entire old word.
	 */
	reset_mmio(); reset_dma(); assert(!qcom_ppe_ds_prepare(lease, counts, &rings));
	assert(!qcom_ppe_ds_register(lease, &indices));
	*reg(EDMA_REG_TXDESC2CMPL_MAP_0_ADDR) ^= 0x1f;
	original.words[(EDMA_BASE_OFFSET + EDMA_REG_TXDESC2CMPL_MAP_0_ADDR) / 4] ^= 0x1f;
	*reg(EDMA_REG_RXDESC2FILL_MAP_0_ADDR) ^= 7;
	original.words[(EDMA_BASE_OFFSET + EDMA_REG_RXDESC2FILL_MAP_0_ADDR) / 4] ^= 7;
	assert(!qcom_ppe_ds_unprepare(lease)); assert_mmio_restored();
	/* A second fault during rollback must retain all allocations and
	 * reject another registration until the original undo is joined.
	 */
	reset_mmio(); reset_dma(); assert(!qcom_ppe_ds_prepare(lease, counts, &rings));
	fail_write = 3; fail_restore = 4; indices = untouched;
	assert(qcom_ppe_ds_register(lease, &indices) == -EIO);
	assert(!memcmp(&indices, &untouched, sizeof(indices)) && live == 4 && maps_live == 4);
	assert(qcom_ppe_ds_register(lease, &indices) == -EBUSY);
	fail_write = writes; write_reaches_device = false;
	assert(qcom_ppe_ds_unprepare(lease) == -EIO && live == 4 && maps_live == 4);
	fail_write = fail_restore = -1;
	assert(!qcom_ppe_ds_unprepare(lease)); assert_mmio_restored();
	assert(!live && !maps_live && !pages_live);
	printf("EDMA registration: %u register reads and %u writes fault-injected; exact field restore passed\n", all_reads, all_writes);
}

static void prefill(struct qcom_ppe_ds_lease *lease,
		    const struct qcom_ppe_ds_counts *counts)
{
	struct qcom_ppe_ds_rings rings;
	struct qcom_ppe_ds_indices indices;
	u32 space, first[] = {0x100000, 2048U << 16, 0x12345, 0};
	u32 second[] = {0x200000, 4096U << 16, 0x12346, 0};
	reset_mmio(); reset_dma();
	assert(!qcom_ppe_ds_prepare(lease, counts, &rings));
	assert(qcom_ppe_ds_refill_space(lease, 5, &space) == -EBUSY);
	assert(!qcom_ppe_ds_register(lease, &indices));
	struct edma_rxfill_desc *fill = allocations[QCOM_PPE_DS_FILL].cpu;
	const u32 last = counts->refill - 1;
	assert(!qcom_ppe_ds_refill_space(lease, UINT32_MAX, &space) && space == last);
	assert(!qcom_ppe_ds_refill_space(lease, 2, &space) && space == 2);
	assert(qcom_ppe_ds_stage_refill(lease, 1, second) == -EINVAL);
	for (unsigned field = 0; field < 4; field++) {
		u32 invalid[4]; memcpy(invalid, first, sizeof(invalid));
		const u32 values[] = {0xffffff00, 1, 1U << 20, 1};
		invalid[field] = values[field];
		assert(qcom_ppe_ds_stage_refill(lease, 0, invalid) == -EINVAL);
	}
	assert(!qcom_ppe_ds_stage_refill(lease, 0, first));
	assert(!memcmp(&fill[last], first, sizeof(first)));
	assert(qcom_ppe_ds_stage_refill(lease, 0, first) == -EINVAL);
	assert(qcom_ppe_ds_refill_space(lease, 3, &space) == -EBUSY);
	assert(qcom_ppe_ds_publish_refill(lease, 2) == -EINVAL);
	assert(*reg(EDMA_REG_RXFILL_PROD_IDX(1)) == last && !barriers);
	assert(!qcom_ppe_ds_stage_refill(lease, 1, second));
	assert(!memcmp(&fill[0], second, sizeof(second)));
	assert(qcom_ppe_ds_stage_refill(lease, 2, first) == -EINVAL);
	assert(!qcom_ppe_ds_publish_refill(lease, 2));
	assert(*reg(EDMA_REG_RXFILL_PROD_IDX(1)) == 1 && barriers == 1);
	assert(*reg(EDMA_REG_RXFILL_CONS_IDX(1)) == last);
	assert(qcom_ppe_ds_stage_refill(lease, 0, first) == -EINVAL);
	assert(!qcom_ppe_ds_refill_space(lease, UINT32_MAX, &space) && space == last - 2);
	/* A caller may stage fewer entries than the acquired space. Only the
	 * exact staged prefix can be published, never the unused capacity.
	 */
	assert(!qcom_ppe_ds_stage_refill(lease, 0, first));
	assert(!qcom_ppe_ds_publish_refill(lease, 1));
	assert(*reg(EDMA_REG_RXFILL_PROD_IDX(1)) == 2 && barriers == 2);
	assert(!qcom_ppe_ds_unprepare(lease)); assert_mmio_restored();
	assert(!live && !maps_live && !pages_live);
	/* Fill every available slot and preserve the one-empty-slot invariant. */
	reset_mmio(); reset_dma(); assert(!qcom_ppe_ds_prepare(lease, counts, &rings));
	assert(!qcom_ppe_ds_register(lease, &indices));
	assert(!qcom_ppe_ds_refill_space(lease, UINT32_MAX, &space) && space == last);
	for (u32 i = 0; i < space; i++) {
		first[2] = i;
		assert(!qcom_ppe_ds_stage_refill(lease, i, first));
	}
	assert(!qcom_ppe_ds_publish_refill(lease, space));
	assert(!qcom_ppe_ds_refill_space(lease, 1, &space) && !space);
	assert(qcom_ppe_ds_stage_refill(lease, 0, first) == -EINVAL);
	assert(!qcom_ppe_ds_unprepare(lease)); assert_mmio_restored();
	/* Failed producer write or readback must retain the original arrays
	 * and close the stage/publish interface until exact restoration.
	 */
	for (unsigned mode = 0; mode < 3; mode++) {
		reset_mmio(); reset_dma(); assert(!qcom_ppe_ds_prepare(lease, counts, &rings));
		assert(!qcom_ppe_ds_register(lease, &indices));
		assert(!qcom_ppe_ds_refill_space(lease, 1, &space) && space == 1);
		assert(!qcom_ppe_ds_stage_refill(lease, 0, first));
		if (mode == 0) { fail_write = writes; write_reaches_device = false; }
		if (mode == 1) fail_write = writes;
		if (mode == 2) fail_read = reads;
		assert(qcom_ppe_ds_publish_refill(lease, 1) == -EIO && barriers == 1);
		assert(*reg(EDMA_REG_RXFILL_PROD_IDX(1)) == (mode ? 0 : last));
		assert(qcom_ppe_ds_refill_space(lease, 1, &space) == -EBUSY);
		assert(qcom_ppe_ds_stage_refill(lease, 0, first) == -EBUSY);
		assert(live == 4 && maps_live == 4);
		assert(!qcom_ppe_ds_unprepare(lease)); assert_mmio_restored();
	}
	puts("EDMA RXFILL: wraparound, bounded exact prefix, one-empty-slot, barrier and ambiguous doorbell recovery passed");
}

/* Set up a real registered node, not an independently synthesized lease.
 * Hardware progress is modeled only by writes to hardware-owned fields.
 */
static void prepared_prefill(struct qcom_ppe_ds_lease *lease,
			     const struct qcom_ppe_ds_counts *counts)
{
	struct qcom_ppe_ds_rings rings;
	struct qcom_ppe_ds_indices indices;
	u32 space, record[] = {0x100000, 2048U << 16, 0x12345, 0};
	reset_mmio(); reset_dma();
	assert(!qcom_ppe_ds_prepare(lease, counts, &rings));
	assert(!qcom_ppe_ds_register(lease, &indices));
	assert(!qcom_ppe_ds_refill_space(lease, 2, &space) && space == 2);
	assert(!qcom_ppe_ds_stage_refill(lease, 0, record));
	record[2]++;
	assert(!qcom_ppe_ds_stage_refill(lease, 1, record));
	assert(!qcom_ppe_ds_publish_refill(lease, 2));
}

static void observed_stop(struct qcom_ppe_ds_lease *lease)
{
	assert(!qcom_ppe_ds_stop(lease));
	assert(!qcom_ppe_ds_stop_observed(lease));
	assert(qcom_ppe_ds_group_unprepare(lease) == -EBUSY);
	assert(live == 4 && maps_live == 4);
	*reg(EDMA_REG_RXDESC_DISABLE_DONE(3)) = 1;
	assert(!qcom_ppe_ds_stop_observed(lease));
	*reg(EDMA_REG_RXFILL_DISABLE_DONE(1)) = 1;
	assert(qcom_ppe_ds_stop_observed(lease) == 1);
}

static void active_expected_registers(struct qcom_ppe_ds_lease *lease)
{
	/* Only the writable cursor half is realigned to the final hardware
	 * index. The engine's stop request and ack are retained until start.
	 */
	const u32 *r = qcom_ppe_ds_resources(lease)->rings;
	const u32 cursors[][2] = {
		{EDMA_REG_RXFILL_PROD_IDX(r[QCOM_PPE_DS_RXFILL]), EDMA_REG_RXFILL_CONS_IDX(r[QCOM_PPE_DS_RXFILL])},
		{EDMA_REG_TXCMPL_CONS_IDX(r[QCOM_PPE_DS_TXCMPL]), EDMA_REG_TXCMPL_PROD_IDX(r[QCOM_PPE_DS_TXCMPL])},
		{EDMA_REG_RXDESC_CONS_IDX(r[QCOM_PPE_DS_RXDESC]), EDMA_REG_RXDESC_PROD_IDX(r[QCOM_PPE_DS_RXDESC])},
		{EDMA_REG_TXDESC_PROD_IDX(r[QCOM_PPE_DS_TXDESC]), EDMA_REG_TXDESC_CONS_IDX(r[QCOM_PPE_DS_TXDESC])},
	};
	for (unsigned i = 0; i < ARRAY_SIZE(cursors); i++) {
		const u32 h = (EDMA_BASE_OFFSET + cursors[i][0]) / 4;
		const u32 p = (EDMA_BASE_OFFSET + cursors[i][1]) / 4;
		original.words[h] = (original.words[h] & ~U16_MAX) | (mmio.words[p] & U16_MAX);
		original.words[p] = mmio.words[p];
	}
	const u32 controls[] = {EDMA_REG_RXDESC_DISABLE(r[QCOM_PPE_DS_RXDESC]), EDMA_REG_RXDESC_DISABLE_DONE(r[QCOM_PPE_DS_RXDESC]),
		EDMA_REG_RXFILL_DISABLE(r[QCOM_PPE_DS_RXFILL]), EDMA_REG_RXFILL_DISABLE_DONE(r[QCOM_PPE_DS_RXFILL])};
	for (unsigned i = 0; i < ARRAY_SIZE(controls); i++)
		original.words[(EDMA_BASE_OFFSET + controls[i]) / 4] = *reg(controls[i]);
}

static void vp_queue_configuration(struct qcom_ppe_ds_lease *lease)
{
	struct qcom_ppe_ds_vp vp, wrong;
	u32 regs[4], before[4], expected;
	unsigned initial_reads, initial_writes;

	assert(!qcom_ppe_ds_vp_reserve(lease, 12, 1, &vp));
	expected = (32U << 4) | EDMA_DS_PROFILE_FIRST;
	for (u32 i = 0; i < ARRAY_SIZE(regs); i++) {
		regs[i] = PPE_UCAST_QUEUE_MAP_TBL_ADDR + PPE_UCAST_QUEUE_MAP_TBL_INC *
			  (i * 256 + vp.port);
		before[i] = 0xa0000000U | (i * 0x10000) | 0x765;
		*ppe_reg(regs[i]) = before[i];
		original.words[regs[i] / 4] = before[i];
	}
	initial_reads = reads; initial_writes = writes;
	wrong = vp; wrong.serial++;
	assert(qcom_ppe_ds_vp_prepare(lease, &wrong) == -ESTALE);
	assert(reads == initial_reads && writes == initial_writes);
	/* Fault every snapshot/readback and both ambiguous-write modes. */
	for (u32 i = 0; i < 8; i++) {
		fail_read = reads + i;
		assert(qcom_ppe_ds_vp_prepare(lease, &vp) == -EIO);
		fail_read = -1;
		for (u32 j = 0; j < ARRAY_SIZE(regs); j++)
			assert(*ppe_reg(regs[j]) == before[j]);
	}
	for (u32 i = 0; i < ARRAY_SIZE(regs); i++) {
		for (u32 reached = 0; reached < 2; reached++) {
			fail_write = writes + i; write_reaches_device = reached;
			assert(qcom_ppe_ds_vp_prepare(lease, &vp) == -EIO);
			fail_write = -1;
			for (u32 j = 0; j < ARRAY_SIZE(regs); j++)
				assert(*ppe_reg(regs[j]) == before[j]);
		}
	}
	write_reaches_device = true;
	/* Ambiguous rollback must retain the token and prevent reuse. */
	fail_write = writes + 1; fail_restore = writes + 2;
	assert(qcom_ppe_ds_vp_prepare(lease, &vp) == -EIO);
	fail_write = fail_restore = -1;
	assert(qcom_ppe_ds_vp_prepare(lease, &vp) == -EBUSY);
	assert(!qcom_ppe_ds_vp_release(lease, &vp));
	for (u32 j = 0; j < ARRAY_SIZE(regs); j++)
		assert(*ppe_reg(regs[j]) == before[j]);
	assert(!qcom_ppe_ds_vp_reserve(lease, 12, 2, &vp));
	assert(!qcom_ppe_ds_vp_prepare(lease, &vp));
	for (u32 i = 0; i < ARRAY_SIZE(regs); i++)
		assert(*ppe_reg(regs[i]) == ((before[i] & ~EDMA_DS_QUEUE_FIELDS) | expected));
	assert(qcom_ppe_ds_vp_prepare(lease, &vp) == -EBUSY);
	/* Preserve a concurrently changed unowned field through restore. */
	*ppe_reg(regs[0]) ^= 0x10000000;
	before[0] ^= 0x10000000;
	original.words[regs[0] / 4] = before[0];
	fail_write = writes + 1; write_reaches_device = false;
	assert(qcom_ppe_ds_vp_release(lease, &vp) == -EIO);
	assert(qcom_ppe_ds_vp_reserve(lease, 12, 3, &wrong) == -EEXIST);
	fail_write = -1; write_reaches_device = true;
	assert(!qcom_ppe_ds_vp_release(lease, &vp));
	for (u32 i = 0; i < ARRAY_SIZE(regs); i++)
		assert(*ppe_reg(regs[i]) == before[i]);
	puts("EDMA external VP queue mapping: all four profiles, partial rollback, stale token, retained failed release passed");
}

static void active_ring_lifecycle(struct qcom_ppe_ds_lease *lease,
				  const struct qcom_ppe_ds_counts *counts)
{
	u32 space, words[4], untouched[] = {0xdead, 0xbeef, 0xcafe, 0xface};
	struct qcom_ppe_ds_indices indices;
	struct qcom_ppe_ds_rings rings;
	const u32 fill_last = counts->refill - 1, completion_last = counts->completion - 1;
	prepared_prefill(lease, counts);
	assert(qcom_ppe_ds_start(lease) == -EBUSY); /* no group hold */
	assert(!qcom_ppe_ds_unprepare(lease));
	assert(!qcom_ppe_ds_group_hold(lease));
	prepared_prefill(lease, counts);
	allow_controls = true;
	memcpy(words, untouched, sizeof(words));
	assert(qcom_ppe_ds_next_completion(lease, words) == -EBUSY);
	unsigned first_write = writes;
	assert(!qcom_ppe_ds_start(lease));
	struct qcom_ppe_ds_vp active_vp;
	assert(!qcom_ppe_ds_vp_reserve(lease, 7, 1, &active_vp));
	assert(writes - first_write == 5);
	vp_queue_configuration(lease);
	assert(*reg(EDMA_REG_RXDESC_CTRL(3)) == 1 && *reg(EDMA_REG_RXFILL_RING_EN(1)) == 1);
	assert(*reg(EDMA_REG_TXDESC_CTRL(4)) == 1 && !qcom_ppe_ds_stop_observed(lease));
	assert(qcom_ppe_ds_group_unprepare(lease) == -EBUSY);
	assert(qcom_ppe_ds_group_release(lease) == -EBUSY);
	assert(qcom_ppe_ds_start(lease) == -EBUSY);
	assert(!qcom_ppe_ds_next_completion(lease, words));
	assert(!memcmp(words, untouched, sizeof(words)) && !read_barriers && !full_barriers);
	/* Actual progress permits running refill to reclaim exactly one slot. */
	*reg(EDMA_REG_RXFILL_CONS_IDX(1)) = 0;
	assert(!qcom_ppe_ds_refill_space(lease, UINT32_MAX, &space) && space == fill_last - 1);
	struct edma_txcmpl_desc *ring = allocations[QCOM_PPE_DS_COMPLETION].cpu;
	ring[completion_last] = (struct edma_txcmpl_desc){0x12345678, 0, 0x123, 0x5};
	ring[0] = (struct edma_txcmpl_desc){0x23456789, 0, 0x456, 0};
	*reg(EDMA_REG_TXCMPL_PROD_IDX(2)) = 1;
	assert(qcom_ppe_ds_next_completion(lease, words) == 1);
	assert(words[0] == 0x12345678 && words[2] == 0x123 && words[3] == 5);
	assert(*reg(EDMA_REG_TXCMPL_CONS_IDX(2)) == 0 && read_barriers == 1 && full_barriers == 1);
	assert(qcom_ppe_ds_next_completion(lease, words) == 1 && words[0] == 0x23456789);
	assert(*reg(EDMA_REG_TXCMPL_CONS_IDX(2)) == 1 && read_barriers == 2 && full_barriers == 2);
	assert(!qcom_ppe_ds_next_completion(lease, words));
	/* Hardware leaves other pending records when both engines stop. */
	*reg(EDMA_REG_RXDESC_PROD_IDX(3)) = 7;
	*reg(EDMA_REG_TXDESC_CONS_IDX(4)) = 9;
	*reg(EDMA_REG_TXCMPL_PROD_IDX(2)) = 3;
	observed_stop(lease);
	assert(qcom_ppe_ds_refill_space(lease, 1, &space) == -EBUSY);
	active_expected_registers(lease);
	struct qcom_ppe_ds_vp rejected = active_vp;
	assert(qcom_ppe_ds_vp_reserve(lease, 8, 1, &rejected) == -EBUSY);
	assert(!memcmp(&active_vp, &rejected, sizeof(rejected)));
	assert(qcom_ppe_ds_group_unprepare(lease) == -EBUSY);
	/* Actual route fence is supplied by this fixture. */
	assert(!qcom_ppe_ds_vp_release(lease, &active_vp));
	/* The explicit external fence is supplied by the test only here. */
	assert(!qcom_ppe_ds_group_unprepare(lease) && module_refs == 1);
	assert_mmio_restored(); assert(!live && !maps_live && !pages_live);
	/* Re-register using final cursors, without a hardware reset. */
	reset_dma(); assert(!qcom_ppe_ds_prepare(lease, counts, &rings));
	assert(!qcom_ppe_ds_register(lease, &indices));
	assert(indices.tcl_head == 7 && indices.reo_tail == 9 && indices.refill_producer == 0 && indices.completion_consumer == 3);
	assert(!qcom_ppe_ds_group_unprepare(lease)); assert_mmio_restored();
	/* Every possible ambiguous start retains all backing. */
	for (unsigned i = 0; i < 5; i++) {
		for (unsigned mode = 0; mode < 3; mode++) {
			prepared_prefill(lease, counts); allow_controls = true;
			if (mode < 2) { fail_write = writes + i; write_reaches_device = mode; }
			else fail_read = reads + i;
			assert(qcom_ppe_ds_start(lease) == -EIO);
			assert(live == 4 && maps_live == 4 && qcom_ppe_ds_group_unprepare(lease) == -EBUSY);
			fail_write = fail_read = -1;
			observed_stop(lease); active_expected_registers(lease);
			assert(!qcom_ppe_ds_group_unprepare(lease)); assert_mmio_restored();
		}
	}
	/* Completion read, malformed opaque, fragmented record and ambiguous
	 * consumer write must never return a packet owner to the caller. */
	for (unsigned mode = 0; mode < 8; mode++) {
		prepared_prefill(lease, counts); allow_controls = true;
		assert(!qcom_ppe_ds_start(lease));
		ring = allocations[QCOM_PPE_DS_COMPLETION].cpu;
		ring[completion_last] = (struct edma_txcmpl_desc){0x12345678, 0, 0, 0};
		*reg(EDMA_REG_TXCMPL_PROD_IDX(2)) = 0;
		if (mode == 0) fail_read = reads;
		if (mode == 1) fail_read = reads + 1;
		if (mode == 2) ring[completion_last].word1 = 1;
		if (mode == 3) ring[completion_last].word2 = BIT(30);
		if (mode == 4) { fail_write = writes; write_reaches_device = false; }
		if (mode == 5) fail_write = writes;
		if (mode == 6) fail_read = reads + 2;
		if (mode == 7) *reg(EDMA_REG_TXCMPL_PROD_IDX(2)) = counts->completion;
		memcpy(words, untouched, sizeof(words));
		assert(qcom_ppe_ds_next_completion(lease, words) == -EIO);
		assert(!memcmp(words, untouched, sizeof(words)));
		assert(qcom_ppe_ds_next_completion(lease, words) == -EBUSY && live == 4 && maps_live == 4);
		fail_read = fail_write = -1;
		if (mode == 7) *reg(EDMA_REG_TXCMPL_PROD_IDX(2)) = 0;
		observed_stop(lease); active_expected_registers(lease);
		assert(!qcom_ppe_ds_group_unprepare(lease)); assert_mmio_restored();
	}
	/* A failed stop attempts every local engine control and preserves the
	 * original backing until the requested stop has actually completed. */
	for (unsigned i = 0; i < 5; i++) {
		prepared_prefill(lease, counts); allow_controls = true;
		assert(!qcom_ppe_ds_start(lease));
		first_write = writes; fail_write = writes + i; write_reaches_device = false;
		assert(qcom_ppe_ds_stop(lease) == -EIO && writes - first_write == 5);
		assert(qcom_ppe_ds_group_unprepare(lease) == -EBUSY);
		fail_write = -1; observed_stop(lease); active_expected_registers(lease);
		assert(!qcom_ppe_ds_group_unprepare(lease)); assert_mmio_restored();
	}
	assert(!qcom_ppe_ds_group_release(lease) && !module_refs);
	puts("EDMA active local controls: ambiguous start/stop, running refill, completion wrap/faults and final-cursor scoped retirement passed");
}

static void exchange_setup(struct qcom_ppe_ds_lease *lease,
			   const struct qcom_ppe_ds_counts *counts)
{
	prepared_prefill(lease, counts);
	allow_controls = true;
	assert(!qcom_ppe_ds_start(lease));
	/* EDMA produces two TCL entries across wrap; WLAN publishes two REO
	 * entries across wrap from the original registration indices. */
	*reg(EDMA_REG_RXDESC_PROD_IDX(3)) = 1;
	struct qcom_ppe_ds_peer_indices peer;
	assert(!qcom_ppe_ds_exchange(lease, counts->tcl - 1, 1, &peer));
	assert(peer.tcl_head == 1 && peer.reo_tail == counts->reo - 1);
	assert(*reg(EDMA_REG_RXDESC_CONS_IDX(3)) == counts->tcl - 1);
	assert(*reg(EDMA_REG_TXDESC_PROD_IDX(4)) == 1);
	*reg(EDMA_REG_TXDESC_CONS_IDX(4)) = 0;
}

static void shared_cursor_exchange(struct qcom_ppe_ds_lease *lease,
				   const struct qcom_ppe_ds_counts *counts)
{
	struct qcom_ppe_ds_peer_indices peer, untouched = {0xdead, 0xbeef};
	assert(!qcom_ppe_ds_group_hold(lease));
	exchange_setup(lease, counts);
	unsigned before = writes;
	assert(!qcom_ppe_ds_exchange(lease, 0, 2, &peer));
	assert(peer.tcl_head == 1 && peer.reo_tail == 0);
	assert(*reg(EDMA_REG_RXDESC_CONS_IDX(3)) == 0 && *reg(EDMA_REG_TXDESC_PROD_IDX(4)) == 2);
	assert(writes - before == 2);
	*reg(EDMA_REG_RXDESC_PROD_IDX(3)) = 2;
	*reg(EDMA_REG_TXDESC_CONS_IDX(4)) = 2;
	assert(!qcom_ppe_ds_exchange(lease, 1, 3, &peer));
	assert(peer.tcl_head == 2 && peer.reo_tail == 2);
	before = writes;
	assert(!qcom_ppe_ds_exchange(lease, 1, 3, &peer) && writes == before);
	observed_stop(lease); active_expected_registers(lease);
	assert(qcom_ppe_ds_exchange(lease, 2, 4, &peer) == -EBUSY);
	assert(!qcom_ppe_ds_group_unprepare(lease)); assert_mmio_restored();
	/* Invalid caller delta is rejected before any hardware write, even if
	 * a more recent, not-yet-exposed peer cursor would have made it legal. */
	for (unsigned mode = 0; mode < 6; mode++) {
		exchange_setup(lease, counts);
		before = writes; peer = untouched;
		u32 tail = 0, head = 2;
		if (mode == 0) { *reg(EDMA_REG_RXDESC_PROD_IDX(3)) = 2; tail = 2; }
		if (mode == 1) head = counts->reo - 1; /* would wrap past free capacity */
		if (mode == 2) tail = counts->tcl;
		if (mode == 3) *reg(EDMA_REG_TXDESC_CONS_IDX(4)) = 2; /* consume unsubmitted */
		if (mode == 4) *reg(EDMA_REG_RXDESC_PROD_IDX(3)) = counts->tcl - 1; /* overrun */
		if (mode == 5) *reg(EDMA_REG_RXDESC_CONS_IDX(3)) = 0; /* foreign host writer */
		assert(qcom_ppe_ds_exchange(lease, tail, head, &peer) == (mode < 3 ? -EINVAL : -EIO));
		assert(writes == before && !memcmp(&peer, &untouched, sizeof(peer)));
		assert(qcom_ppe_ds_exchange(lease, 0, 2, &peer) == -EBUSY);
		observed_stop(lease); active_expected_registers(lease);
		assert(!qcom_ppe_ds_group_unprepare(lease)); assert_mmio_restored();
	}
	/* All four index reads, both cursor writes and their readbacks are
	 * injected. Ambiguity of the second write retains both ring owners. */
	for (unsigned mode = 0; mode < 10; mode++) {
		exchange_setup(lease, counts); peer = untouched;
		if (mode < 6) fail_read = reads + mode;
		else { fail_write = writes + (mode - 6) / 2; write_reaches_device = mode & 1; }
		assert(qcom_ppe_ds_exchange(lease, 0, 2, &peer) == -EIO);
		assert(!memcmp(&peer, &untouched, sizeof(peer)) && live == 4 && maps_live == 4);
		assert(qcom_ppe_ds_exchange(lease, 0, 2, &peer) == -EBUSY);
		fail_read = fail_write = -1;
		observed_stop(lease); active_expected_registers(lease);
		assert(!qcom_ppe_ds_group_unprepare(lease)); assert_mmio_restored();
	}
	assert(!qcom_ppe_ds_group_release(lease));
	puts("EDMA shared cursor exchange: wrapped progress, bounded peer/caller advances and ambiguous pair publication passed");
}


static void recovery_setup(struct qcom_ppe_ds_lease *lease,
			   const struct qcom_ppe_ds_counts *counts)
{
	exchange_setup(lease, counts);
	/* Original engines still have pending descriptors across wrap. */
	*reg(EDMA_REG_RXFILL_CONS_IDX(1)) = 0;
	*reg(EDMA_REG_TXCMPL_PROD_IDX(2)) = 3;
	observed_stop(lease);
}

static void retained_prefill(struct qcom_ppe_ds_lease *lease)
{
	u32 space, record[] = {0x200000, 2048U << 16, 0x23456, 0};
	assert(!qcom_ppe_ds_refill_space(lease, 1, &space) && space == 1);
	assert(!qcom_ppe_ds_stage_refill(lease, 0, record));
	assert(!qcom_ppe_ds_publish_refill(lease, 1));
}

static void retained_cleanup(struct qcom_ppe_ds_lease *lease)
{
	/* Explicit bilateral fence supplied by the fixture. */
	active_expected_registers(lease);
	assert(!qcom_ppe_ds_group_unprepare(lease));
	assert_mmio_restored();
	assert(!live && !maps_live && !pages_live);
}

static void retained_recovery(struct qcom_ppe_ds_lease *lease,
			      const struct qcom_ppe_ds_counts *counts)
{
	struct qcom_ppe_ds_indices indices, untouched = {0xdead, 0xbeef, 0xcafe, 0xface};
	struct qcom_ppe_ds_vp vp;
	assert(!qcom_ppe_ds_group_hold(lease));
	exchange_setup(lease, counts);
	assert(!qcom_ppe_ds_vp_reserve(lease, 7, 1, &vp));
	assert(!qcom_ppe_ds_vp_prepare(lease, &vp));
	*reg(EDMA_REG_RXFILL_CONS_IDX(1)) = 0;
	*reg(EDMA_REG_TXCMPL_PROD_IDX(2)) = 3;
	observed_stop(lease);
	struct edma_ds_change *journal = malloc(sizeof(lease->changes));
	assert(journal);
	memcpy(journal, lease->changes, sizeof(lease->changes));
	unsigned before = writes;
	assert(!qcom_ppe_ds_recover(lease, 17, &indices));
	assert(indices.refill_producer == 0 && indices.completion_consumer == 3);
	assert(indices.tcl_head == 1 && indices.reo_tail == 0);
	assert(*reg(EDMA_REG_RXFILL_PROD_IDX(1)) == 0);
	assert(*reg(EDMA_REG_TXCMPL_CONS_IDX(2)) == 3);
	assert(*reg(EDMA_REG_RXDESC_CONS_IDX(3)) == 1);
	assert(*reg(EDMA_REG_TXDESC_PROD_IDX(4)) == 0);
	assert(writes - before == 4 && full_barriers == 2);
	assert(!memcmp(journal, lease->changes, sizeof(lease->changes)));
	assert(live == 4 && maps_live == 4 && pages_live == 2 && module_refs == 1);
	assert(qcom_ppe_ds_group_unprepare(lease) == -EBUSY);
	indices = untouched; before = writes;
	assert(qcom_ppe_ds_recover(lease, 17, &indices) == -ESTALE);
	assert(qcom_ppe_ds_recover(lease, 18, &indices) == -EBUSY);
	assert(qcom_ppe_ds_restart(lease, 17) == -EBUSY);
	assert(!memcmp(&indices, &untouched, sizeof(indices)) && writes == before);
	retained_prefill(lease);
	before = writes;
	assert(qcom_ppe_ds_start(lease) == -EBUSY);
	assert(qcom_ppe_ds_restart(lease, 16) == -ESTALE);
	assert(writes == before);
	assert(!qcom_ppe_ds_restart(lease, 17));
	assert(*reg(EDMA_REG_RXFILL_PROD_IDX(1)) == 1);
	assert(*reg(EDMA_REG_RXFILL_RING_EN(1)) == 1);
	assert(*reg(EDMA_REG_RXDESC_CTRL(3)) == 1);
	assert(*reg(EDMA_REG_TXDESC_CTRL(4)) == 1);
	assert(qcom_ppe_ds_restart(lease, 17) == -EBUSY);
	u32 words[4] = {0xdead, 0xbeef, 0xcafe, 0xface};
	assert(!qcom_ppe_ds_next_completion(lease, words)); /* old completions discarded */
	assert(words[0] == 0xdead && words[3] == 0xface);
	/* Another recovery on exactly the same allocations and VP token. */
	*reg(EDMA_REG_RXFILL_CONS_IDX(1)) = 1;
	*reg(EDMA_REG_RXDESC_PROD_IDX(3)) = 2;
	*reg(EDMA_REG_RXDESC_DISABLE_DONE(3)) = 0;
	*reg(EDMA_REG_RXFILL_DISABLE_DONE(1)) = 0;
	observed_stop(lease);
	assert(!qcom_ppe_ds_recover(lease, 18, &indices));
	assert(indices.refill_producer == 1 && indices.tcl_head == 2);
	assert(!memcmp(journal, lease->changes, sizeof(lease->changes)));
	assert(!qcom_ppe_ds_vp_release(lease, &vp));
	retained_cleanup(lease);
	free(journal);

	/* Local stop readback and original registration are mandatory.
	 * Failure never changes the output or frees retained owners. */
	for (unsigned mode = 0; mode < 4; mode++) {
		recovery_setup(lease, counts);
		u32 *fault = mode == 0 ? reg(EDMA_REG_RXFILL_DISABLE_DONE(1)) :
			mode == 1 ? reg(EDMA_REG_RXDESC_INT_MASK(3)) :
			mode == 2 ? reg(EDMA_REG_RXFILL_BA(1)) :
			reg(EDMA_REG_TXDESC_CONS_IDX(4));
		u32 saved = *fault;
		*fault = mode == 0 ? 0 : mode == 3 ? counts->reo : saved ^ 1;
		before = writes; indices = untouched;
		assert(qcom_ppe_ds_recover(lease, 1, &indices) == (mode == 0 ? -EBUSY : -EIO));
		assert(writes == before && !memcmp(&indices, &untouched, sizeof(indices)));
		assert(live == 4 && maps_live == 4);
		*fault = saved;
		assert(qcom_ppe_ds_recover(lease, 2, &indices) == -EBUSY);
		retained_cleanup(lease);
	}
	/* External VP configuration remains part of the retained provider
	 * inventory, not merely an allocated software token. */
	exchange_setup(lease, counts);
	assert(!qcom_ppe_ds_vp_reserve(lease, 7, 1, &vp));
	assert(!qcom_ppe_ds_vp_prepare(lease, &vp));
	observed_stop(lease);
	u32 *queue = ppe_reg(PPE_UCAST_QUEUE_MAP_TBL_ADDR +
		PPE_UCAST_QUEUE_MAP_TBL_INC * vp.port);
	u32 saved_queue = *queue;
	*queue ^= 0x10;
	before = writes; indices = untouched;
	assert(qcom_ppe_ds_recover(lease, 1, &indices) == -EIO);
	assert(writes == before && !memcmp(&indices, &untouched, sizeof(indices)));
	assert(live == 4 && maps_live == 4);
	*queue = saved_queue;
	assert(!qcom_ppe_ds_vp_release(lease, &vp));
	retained_cleanup(lease);
	/* Every ambiguous host cursor write must latch failure, regardless
	 * of whether the write reached the original device. */
	for (unsigned i = 0; i < 4; i++) {
		for (unsigned mode = 0; mode < 3; mode++) {
			recovery_setup(lease, counts);
			before = writes; indices = untouched;
			if (mode < 2) { fail_write = writes + i; write_reaches_device = mode; }
			else lost_write = writes + i;
			assert(qcom_ppe_ds_recover(lease, 1, &indices) == -EIO);
			assert(writes == before + i + 1);
			assert(!memcmp(&indices, &untouched, sizeof(indices)));
			assert(live == 4 && maps_live == 4);
			assert(qcom_ppe_ds_recover(lease, 2, &indices) == -EBUSY);
			assert(qcom_ppe_ds_restart(lease, 1) == -EBUSY);
			fail_write = lost_write = -1;
			retained_cleanup(lease);
		}
	}
	/* A peer that moves while restart authority is held invalidates it,
	 * even after a valid new RXFILL prefix has been published. */
	recovery_setup(lease, counts);
	assert(!qcom_ppe_ds_recover(lease, 1, &indices));
	retained_prefill(lease);
	*reg(EDMA_REG_TXCMPL_PROD_IDX(2)) = 4;
	before = writes;
	assert(qcom_ppe_ds_restart(lease, 1) == -EIO && writes == before);
	assert(qcom_ppe_ds_restart(lease, 1) == -EBUSY);
	retained_cleanup(lease);
	assert(!qcom_ppe_ds_group_release(lease));
	puts("EDMA retained recovery: exact nonzero indices, original mappings/journal/VP, repeated recovery, preflight and ambiguous writes passed");
}

static void vp_reservations(struct qcom_ppe_ds_lease *lease,
			    struct qcom_ppe_ds_lease *other)
{
	struct qcom_ppe_ds_vp first[32], second[32], fresh;
	struct qcom_ppe_ds_vp untouched = { .serial = 1, .incarnation = 2,
					    .vdev = 3, .port = 4 };
	struct qcom_ppe_ds_vp output = untouched;
	unsigned old_writes = writes, old_reads = reads;

	assert(qcom_ppe_ds_vp_reserve(lease, 0, 1, &output) == -EBUSY);
	assert(!qcom_ppe_ds_group_hold(lease));
	assert(!qcom_ppe_ds_group_hold(other));
	assert(qcom_ppe_ds_vp_reserve(lease, 256, 1, &output) == -EINVAL);
	assert(qcom_ppe_ds_vp_reserve(lease, 0, 0, &output) == -EINVAL);
	assert(!memcmp(&output, &untouched, sizeof(output)));
	for (u32 i = 0; i < 32; i++) {
		assert(!qcom_ppe_ds_vp_reserve(lease, i, 1, &first[i]));
		assert(!qcom_ppe_ds_vp_reserve(other, i, 1, &second[i]));
		assert(first[i].port >= 64 && first[i].port <= 255);
		assert(second[i].port >= 64 && second[i].port <= 255);
		assert(first[i].serial && second[i].serial);
		for (u32 j = 0; j <= i; j++) {
			assert(first[i].port != second[j].port);
			assert(second[i].port != first[j].port);
			if (j < i) {
				assert(first[i].port != first[j].port);
				assert(second[i].port != second[j].port);
			}
		}
	}
	assert(qcom_ppe_ds_vp_reserve(lease, 0, 2, &output) == -EEXIST);
	assert(qcom_ppe_ds_vp_reserve(lease, 32, 1, &output) == -ENOSPC);
	assert(!memcmp(&output, &untouched, sizeof(output)));
	assert(qcom_ppe_ds_vp_release(other, &first[0]) == -ESTALE);
	assert(qcom_ppe_ds_group_unprepare(lease) == -EBUSY);
	assert(qcom_ppe_ds_group_release(other) == -EBUSY);
	assert(!qcom_ppe_ds_vp_release(lease, &first[0]));
	assert(!qcom_ppe_ds_vp_reserve(lease, 0, 2, &fresh));
	assert(fresh.port == first[0].port && fresh.serial != first[0].serial);
	assert(qcom_ppe_ds_vp_release(lease, &first[0]) == -ESTALE);
	assert(!qcom_ppe_ds_vp_release(lease, &fresh));
	for (u32 i = 1; i < 32; i++)
		assert(!qcom_ppe_ds_vp_release(lease, &first[i]));
	for (u32 i = 0; i < 32; i++)
		assert(!qcom_ppe_ds_vp_release(other, &second[i]));
	assert(!qcom_ppe_ds_group_release(lease));
	assert(!qcom_ppe_ds_group_release(other));
	assert(writes == old_writes && reads == old_reads && !module_refs);
	puts("EDMA external VP reservation: original cross-node identity, exhaustion, stale handle and group retirement passed");
}

/* Both nodes use the actual provider, including independent queue profiles,
 * shared-register journals and reverse-order scoped DMA release. */
static void simultaneous_vp_queues(struct qcom_ppe_ds_lease *first,
                                   struct qcom_ppe_ds_lease *second,
                                   const struct qcom_ppe_ds_counts *counts)
{
	struct qcom_ppe_ds_lease *nodes[] = {first, second};
	struct qcom_ppe_ds_vp vps[2];
	struct qcom_ppe_ds_rings rings;
	struct qcom_ppe_ds_indices indices;
	u32 records[] = {0x100000, 2048U << 16, 0x12345, 0};
	u32 space;
	reset_mmio(); reset_dma();
	for (u32 n = 0; n < ARRAY_SIZE(nodes); n++) {
		assert(!qcom_ppe_ds_group_hold(nodes[n]));
		assert(!qcom_ppe_ds_prepare(nodes[n], counts, &rings));
		assert(!qcom_ppe_ds_register(nodes[n], &indices));
		assert_queue_profile(EDMA_DS_PROFILE_FIRST + n, 8);
		assert(!qcom_ppe_ds_refill_space(nodes[n], 1, &space) && space == 1);
		records[2]++;
		assert(!qcom_ppe_ds_stage_refill(nodes[n], 0, records));
		assert(!qcom_ppe_ds_publish_refill(nodes[n], 1));
		allow_controls = true;
		assert(!qcom_ppe_ds_start(nodes[n]));
		assert(!qcom_ppe_ds_vp_reserve(nodes[n], 12, 1, &vps[n]));
		assert(!qcom_ppe_ds_vp_prepare(nodes[n], &vps[n]));
	}
	/* Both nodes exclusively own their leased queue bits across all rows. */
	for (u32 row = 0; row < PPE_RING_Q_MAP_TBL_ENTRIES; row++) {
		u32 reg = PPE_RING_Q_MAP_TBL_ADDR + PPE_RING_Q_MAP_TBL_INC * row + 4;
		u32 expected = (row == 3 ? 0xff : 0) | (row == 7 ? 0xff00 : 0);
		assert((*ppe_reg(reg) & 0xffff) == expected);
		assert((*ppe_reg(reg) & ~0xffffU) == (original.words[reg / 4] & ~0xffffU));
	}
	assert(vps[0].port != vps[1].port);
	assert(qcom_ppe_ds_vp_prepare(first, &vps[1]) == -ESTALE);
	assert(qcom_ppe_ds_vp_release(second, &vps[0]) == -ESTALE);
	for (u32 n = 0; n < ARRAY_SIZE(nodes); n++)
		for (u32 i = 0; i < 4; i++)
			assert((*ppe_reg(PPE_UCAST_QUEUE_MAP_TBL_ADDR +
				PPE_UCAST_QUEUE_MAP_TBL_INC * (i * 256 + vps[n].port)) &
				EDMA_DS_QUEUE_FIELDS) ==
				(((32U + n * 8) << 4) | (EDMA_DS_PROFILE_FIRST + n)));
	assert(!qcom_ppe_ds_stop(second));
	*reg(EDMA_REG_RXDESC_DISABLE_DONE(7)) = 1;
	*reg(EDMA_REG_RXFILL_DISABLE_DONE(5)) = 1;
	assert(qcom_ppe_ds_stop_observed(second) == 1);
	assert(qcom_ppe_ds_group_unprepare(second) == -EBUSY);
	/* A retained recovery of the second node must preserve the first
	 * node's active controls and disjoint fields in shared registers. */
	*reg(EDMA_REG_RXFILL_CONS_IDX(5)) = 1;
	*reg(EDMA_REG_TXCMPL_PROD_IDX(6)) = 2;
	*reg(EDMA_REG_RXDESC_PROD_IDX(7)) = 3;
	*reg(EDMA_REG_TXDESC_CONS_IDX(8)) = 4;
	struct regmap *before_recovery = malloc(sizeof(mmio));
	assert(before_recovery);
	*before_recovery = mmio;
	assert(!qcom_ppe_ds_recover(second, 1, &indices));
	assert(indices.refill_producer == 1 && indices.completion_consumer == 2);
	assert(indices.tcl_head == 3 && indices.reo_tail == 4);
	before_recovery->words[(EDMA_BASE_OFFSET + EDMA_REG_RXFILL_PROD_IDX(5)) / 4] = 1;
	before_recovery->words[(EDMA_BASE_OFFSET + EDMA_REG_TXCMPL_CONS_IDX(6)) / 4] = 2;
	before_recovery->words[(EDMA_BASE_OFFSET + EDMA_REG_RXDESC_CONS_IDX(7)) / 4] = 3;
	before_recovery->words[(EDMA_BASE_OFFSET + EDMA_REG_TXDESC_PROD_IDX(8)) / 4] = 4;
	assert(!memcmp(before_recovery, &mmio, sizeof(mmio)));
	free(before_recovery);
	assert(live == 8 && maps_live == 8 && module_refs == 2);
	retained_prefill(second);
	assert(!qcom_ppe_ds_restart(second, 1));
	assert(*reg(EDMA_REG_TXDESC_CTRL(4)) == 1);
	assert(*reg(EDMA_REG_TXDESC_CTRL(8)) == 1);
	assert(!qcom_ppe_ds_refill_space(first, 1, &space) && space == 1);
	assert(!qcom_ppe_ds_stop(second));
	*reg(EDMA_REG_RXDESC_DISABLE_DONE(7)) = 1;
	*reg(EDMA_REG_RXFILL_DISABLE_DONE(5)) = 1;
	assert(qcom_ppe_ds_stop_observed(second) == 1);
	assert(!qcom_ppe_ds_vp_release(second, &vps[1]));
	assert(!qcom_ppe_ds_group_unprepare(second));
	assert(!qcom_ppe_ds_group_release(second));
	assert(live == 4 && maps_live == 4 && module_refs == 1);
	/* Second node restoration may restore its bits but must not
	 * resurrect the first node's stale ring-0/host-row mappings. */
	for (u32 row = 0; row < PPE_RING_Q_MAP_TBL_ENTRIES; row++) {
		u32 reg = PPE_RING_Q_MAP_TBL_ADDR + PPE_RING_Q_MAP_TBL_INC * row + 4;
		u32 expected = (original.words[reg / 4] & ~0xffU) | (row == 3 ? 0xff : 0);
		assert(*ppe_reg(reg) == expected);
	}
	assert_queue_profile(EDMA_DS_PROFILE_FIRST, 8);
	assert(*ppe_reg(PPE_UCAST_PRIORITY_MAP_TBL_ADDR +
	       PPE_UCAST_PRIORITY_MAP_TBL_INC * (EDMA_DS_PROFILE_FIRST + 1) *
	       PPE_QUEUE_INTERNAL_PRI_NUM) == 0xabcd000f);
	for (u32 i = 0; i < 4; i++)
		assert((*ppe_reg(PPE_UCAST_QUEUE_MAP_TBL_ADDR +
			PPE_UCAST_QUEUE_MAP_TBL_INC * (i * 256 + vps[0].port)) &
			EDMA_DS_QUEUE_FIELDS) == ((32U << 4) | EDMA_DS_PROFILE_FIRST));
	assert(!qcom_ppe_ds_refill_space(first, 1, &space) && space == 1);
	observed_stop(first);
	assert(!qcom_ppe_ds_vp_release(first, &vps[0]));
	assert(!qcom_ppe_ds_group_unprepare(first));
	assert(!qcom_ppe_ds_group_release(first));
	assert(!live && !maps_live && !pages_live && !module_refs);
	active_expected_registers(first);
	active_expected_registers(second);
	assert_mmio_restored();
	puts("EDMA simultaneous nodes: independent VP queues and scoped retirement passed");
}

static void flow_endpoints(struct net_device *mld, struct device *foreign,
			   const struct qcom_ppe_ds_endpoint *expected)
{
	struct net net = { .devices = { &physical, mld } };
	struct net_device alias = { .reg_state = NETREG_REGISTERED, .ifindex = 12 };
	struct net other = { .devices = { &alias } };
	struct qcom_ppe_ds_endpoint in[3], out[3], untouched[3];
	struct qcom_ppe_ds_endpoint_set ingress = { in, 3, 91 }, egress = { out, 3, 92 };
	struct flow_rule rule = {
		.has_meta = true, .key.ingress_ifindex = 12, .mask.ingress_ifindex = -1,
		.action = { .num_entries = 2,
			.entries = { { FLOW_ACTION_MANGLE, NULL }, { FLOW_ACTION_REDIRECT, mld } } },
	};
	struct flow_cls_offload cls = { FLOW_CLS_REPLACE, &rule };
	unsigned original_refs = mld->refs;

	assert(!rtnl_locked);
	physical.net = mld->net = &net;
	physical.ifindex = 12;
	mld->ifindex = 13;
	alias.net = &other;
	memset(untouched, 0xbc, sizeof(untouched));
	memcpy(in, untouched, sizeof(in));
	memcpy(out, untouched, sizeof(out));
#define RESOLVE() qcom_ppe_ds_resolve_flow_endpoints(&supplier, &net, &cls, &ingress, &egress)
#define UNCHANGED() do { \
	assert(ingress.count == 91 && egress.count == 92); \
	assert(!memcmp(in, untouched, sizeof(in)) && !memcmp(out, untouched, sizeof(out))); \
	assert(!physical.refs && mld->refs == original_refs && !alias.refs); \
} while (0)
	egress.capacity = 2;
	assert(RESOLVE() == -ENOSPC);
	UNCHANGED();
	egress.capacity = 3;
	ingress.capacity = 0;
	assert(RESOLVE() == -ENOSPC);
	UNCHANGED();
	ingress.capacity = 3;
	assert(qcom_ppe_ds_resolve_flow_endpoints(foreign, &net, &cls,
						 &ingress, &egress) == -ENODEV);
	UNCHANGED();
	assert(qcom_ppe_ds_resolve_flow_endpoints(&supplier, &other, &cls,
						 &ingress, &egress) == -ENODEV);
	UNCHANGED();
	rule.action.entries[1].dev = &alias;
	assert(RESOLVE() == -ENODEV);
	UNCHANGED();
	/* A registered device in the correct namespace is not necessarily
	 * a provider endpoint, even if its ifindex matches another netns.
	 */
	alias.net = &net;
	alias.ifindex = 14;
	net.devices[2] = &alias;
	assert(RESOLVE() == -ENOENT);
	UNCHANGED();
	rule.key.ingress_ifindex = 14;
	rule.action.entries[1].dev = mld;
	assert(RESOLVE() == -ENOENT);
	UNCHANGED();
	rule.key.ingress_ifindex = 12;
	rule.mask.ingress_ifindex = 0xff;
	assert(RESOLVE() == -EOPNOTSUPP);
	UNCHANGED();
	rule.mask.ingress_ifindex = -1;
	rule.action.num_entries = 1;
	assert(RESOLVE() == -EOPNOTSUPP);
	UNCHANGED();
	rule.action.num_entries = 3;
	rule.action.entries[2] = (struct flow_action_entry){ FLOW_ACTION_REDIRECT, &physical };
	assert(RESOLVE() == -EOPNOTSUPP);
	UNCHANGED();
	const int ambiguous[] = { FLOW_ACTION_DROP, FLOW_ACTION_ACCEPT,
		FLOW_ACTION_CONTINUE, FLOW_ACTION_MIRRED, FLOW_ACTION_REDIRECT_INGRESS,
		FLOW_ACTION_MIRRED_INGRESS, FLOW_ACTION_TRAP, FLOW_ACTION_GOTO,
		FLOW_ACTION_JUMP };
	for (unsigned i = 0; i < ARRAY_SIZE(ambiguous); i++) {
		rule.action.entries[2].id = ambiguous[i];
		assert(RESOLVE() == -EOPNOTSUPP);
		UNCHANGED();
	}
	rule.action.num_entries = 2;
	rule.has_meta = false;
	assert(RESOLVE() == -EOPNOTSUPP);
	UNCHANGED();
	rule.has_meta = true;
	cls.command = FLOW_CLS_DESTROY;
	assert(RESOLVE() == -EINVAL);
	UNCHANGED();
	cls.command = FLOW_CLS_REPLACE;
	mld->reg_state = NETREG_UNREGISTERING;
	assert(RESOLVE() == -ENODEV);
	UNCHANGED();
	mld->reg_state = NETREG_REGISTERED;
	rule.key.ingress_ifindex = 19;
	assert(RESOLVE() == -ENODEV);
	UNCHANGED();
	rule.key.ingress_ifindex = 12;
	assert(qcom_ppe_ds_resolve_flow_endpoints(&supplier, &net, &cls,
						 &ingress, &ingress) == -EINVAL);
	UNCHANGED();
	context.ds_error = -EIO;
	assert(RESOLVE() == -EIO);
	context.ds_error = 0;
	UNCHANGED();
	ingress.entries = egress.entries = NULL;
	ingress.capacity = egress.capacity = 0;
	assert(!RESOLVE() && ingress.count == 1 && egress.count == 3);
	ingress = (struct qcom_ppe_ds_endpoint_set){ in, 3, 0 };
	egress = (struct qcom_ppe_ds_endpoint_set){ out, 3, 0 };
	assert(!RESOLVE() && ingress.count == 1 && egress.count == 3);
	assert(in[0].port == 2 && !in[0].vp_serial);
	for (unsigned i = 0; i < 3; i++)
		assert(out[i].vp_serial == expected[i].vp_serial &&
		       out[i].incarnation == expected[i].incarnation &&
		       out[i].port == expected[i].port);
	/* Reverse direction from the same logical MLD must retain all links. */
	rule.key.ingress_ifindex = 13;
	rule.action.entries[1].dev = &physical;
	assert(!RESOLVE() && ingress.count == 3 && egress.count == 1);
	for (unsigned i = 0; i < 3; i++)
		assert(in[i].vp_serial == expected[i].vp_serial);
	assert(out[0].port == 2 && !out[0].vp_serial);
	assert(!physical.refs && mld->refs == original_refs && !alias.refs);
	physical.net = mld->net = NULL;
#undef RESOLVE
#undef UNCHANGED
	puts("EDMA flow endpoint projection: namespace, exact rule, paired capacity and all MLD links passed");
}

static void endpoint_bindings(struct qcom_ppe_ds_lease *lease,
			      struct qcom_ppe_ds_lease *other,
			      struct device *a, struct device *b,
			      struct device *foreign)
{
	struct net_device mld = {
		.dev.parent = a, .reg_state = NETREG_REGISTERED, .type = ARPHRD_ETHER,
	};
	struct net_device replacement = {
		.dev.parent = b, .reg_state = NETREG_REGISTERED, .type = ARPHRD_ETHER,
	};
	struct qcom_ppe_ds_endpoint observed[3], untouched[3];
	struct qcom_ppe_ds_vp local, second, partner, next;
	unsigned old_writes = writes, old_reads = reads;

	assert(!qcom_ppe_ds_group_hold(lease));
	assert(!qcom_ppe_ds_group_hold(other));
	assert(!qcom_ppe_ds_vp_reserve(lease, 7, 100, &local));
	assert(!qcom_ppe_ds_vp_reserve(lease, 8, 101, &second));
	assert(!qcom_ppe_ds_vp_reserve(other, 7, 102, &partner));
	rtnl_locked = true;
	memset(untouched, 0xab, sizeof(untouched));
	memcpy(observed, untouched, sizeof(observed));
	assert(qcom_ppe_ds_resolve_netdev(foreign, &physical, observed, 3) == -ENODEV);
	assert(qcom_ppe_ds_resolve_netdev(&supplier, &mld, observed, 3) == -ENOENT);
	assert(!memcmp(observed, untouched, sizeof(observed)));
	assert(qcom_ppe_ds_resolve_netdev(&supplier, &physical, NULL, 0) == 1);
	assert(qcom_ppe_ds_resolve_netdev(&supplier, &physical, observed, 1) == 1);
	assert(observed[0].generation == qcom_ppe_ds_generation(lease));
	assert(observed[0].port == 2 && !observed[0].vp_serial && !observed[0].incarnation);
	assert(observed[0].node == U32_MAX && observed[0].netdev_owner_node == U32_MAX);
	assert(qcom_ppe_ds_vp_bind_netdev(lease, &local, other, &mld) == -EINVAL);
	assert(qcom_ppe_ds_vp_bind_netdev(lease, &local, lease, &physical) == -EINVAL);
	assert(qcom_ppe_ds_vp_bind_netdev(other, &local, lease, &mld) == -ESTALE);
	assert(!mld.refs);
	assert(!qcom_ppe_ds_vp_bind_netdev(lease, &local, lease, &mld));
	assert(qcom_ppe_ds_vp_bind_netdev(lease, &local, lease, &mld) == -EALREADY);
	assert(!qcom_ppe_ds_vp_bind_netdev(lease, &second, lease, &mld));
	assert(!qcom_ppe_ds_vp_bind_netdev(other, &partner, lease, &mld));
	assert(mld.refs == 3);
	assert(qcom_ppe_ds_resolve_netdev(&supplier, &mld, NULL, 0) == 3);
	memcpy(observed, untouched, sizeof(observed));
	assert(qcom_ppe_ds_resolve_netdev(&supplier, &mld, observed, 2) == -ENOSPC);
	assert(!memcmp(observed, untouched, sizeof(observed)));
	assert(qcom_ppe_ds_resolve_netdev(&supplier, &mld, observed, 3) == 3);
	const struct qcom_ppe_ds_vp *originals[] = { &local, &second, &partner };
	for (unsigned i = 0; i < ARRAY_SIZE(originals); i++) {
		unsigned matches = 0;
		const struct qcom_ppe_ds_vp *vp = originals[i];

		for (unsigned j = 0; j < ARRAY_SIZE(observed); j++) {
			if (observed[j].vp_serial != vp->serial)
				continue;
			matches++;
			assert(observed[j].generation == qcom_ppe_ds_generation(lease));
			assert(observed[j].incarnation == vp->incarnation);
			assert(observed[j].node == (i == 2 ? 1 : 0));
			assert(observed[j].netdev_owner_node == 0);
			assert(observed[j].port == vp->port && observed[j].vdev == vp->vdev);
		}
		assert(matches == 1);
	}
	rtnl_locked = false;
	flow_endpoints(&mld, foreign, observed);
	assert(!qcom_ppe_ds_vp_release(lease, &local));
	assert(!qcom_ppe_ds_vp_release(lease, &second));
	assert(mld.refs == 1);
	/* A partner still depends on the original MLD netdevice owner, not
	 * just on a numeric port. Group release must not retire that owner.
	 */
	assert(qcom_ppe_ds_group_release(lease) == -EBUSY);
	rtnl_locked = true;
	netdev_unregister(&mld);
	assert(qcom_ppe_ds_resolve_netdev(&supplier, &mld, observed, 3) == -EINVAL);
	/* Even a new registration at the same address cannot revive a
	 * withdrawn original token. The hardware VP still needs retirement.
	 */
	mld.reg_state = NETREG_REGISTERED;
	assert(qcom_ppe_ds_resolve_netdev(&supplier, &mld, observed, 3) == -ENOENT);
	assert(qcom_ppe_ds_vp_bind_netdev(other, &partner, lease, &mld) == -ESTALE);
	assert(!mld.refs);
	rtnl_locked = false;
	assert(!qcom_ppe_ds_group_release(lease));
	assert(qcom_ppe_ds_group_release(other) == -EBUSY);
	assert(!qcom_ppe_ds_vp_release(other, &partner));
	assert(!qcom_ppe_ds_vp_reserve(other, 7, 103, &next));
	assert(next.serial != partner.serial);
	rtnl_locked = true;
	assert(qcom_ppe_ds_vp_bind_netdev(other, &partner, other, &replacement) == -ESTALE);
	assert(!qcom_ppe_ds_vp_bind_netdev(other, &next, other, &replacement));
	assert(replacement.refs == 1);
	assert(qcom_ppe_ds_resolve_netdev(&supplier, &replacement, observed, 3) == 1);
	assert(observed[0].vp_serial == next.serial && observed[0].incarnation == 103);
	assert(observed[0].node == 1 && observed[0].netdev_owner_node == 1);
	rtnl_locked = false;
	assert(!qcom_ppe_ds_vp_release(other, &next));
	assert(!replacement.refs);
	assert(!qcom_ppe_ds_group_release(other));
	assert(!module_refs);
	assert(reads == old_reads && writes == old_writes);
	puts("EDMA original Linux endpoint identities: physical ports, multi-link MLD, parent lifetime and unregister passed");
}

int main(void)
{
	struct device a = {0}, b = {0}, foreign = { .bound = true };
	const struct qcom_ppe_ds_counts counts = { 1024, 512, 256, 128 };
	struct qcom_ppe_ds_rings out;
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 0) == ERR_PTR(-ENODEV));
	assert(!edma_ds_netdev_init());
	edma_ds_publish(&context);
	assert(devm_qcom_ppe_ds_get(&a, &foreign, 0) == ERR_PTR(-ENODEV));
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 2) == ERR_PTR(-ENODEV));
	context.ds_error = -EINVAL;
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 0) == ERR_PTR(-EINVAL));
	context.ds_error = 0;
	supplier.locked = true;
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 0) == ERR_PTR(-EPROBE_DEFER));
	supplier.locked = false; supplier.bound = false;
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 0) == ERR_PTR(-EPROBE_DEFER));
	supplier.bound = true; fail_devres = true;
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 0) == ERR_PTR(-ENOMEM));
	fail_devres = false; fail_alloc = true;
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 0) == ERR_PTR(-ENOMEM));
	assert(!heap_leases && !a.resource && !a.refs && !supplier.refs);
	fail_alloc = false; fail_link = true;
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 0) == ERR_PTR(-EINVAL));
	fail_link = false;
	assert(!supplier.refs && !context.ds_owner[0] && !a.resource && !heap_leases && !a.refs);
	struct qcom_ppe_ds_lease *lease = devm_qcom_ppe_ds_get(&a, &supplier, 0);
	assert(lease == *(struct qcom_ppe_ds_lease **)a.resource && supplier.refs == 1);
	const u64 first_generation = qcom_ppe_ds_generation(lease);
	assert(first_generation != 0);
	assert(qcom_ppe_ds_dma_device(lease) == &supplier);
	assert(!memcmp(qcom_ppe_ds_resources(lease), &context.ds_layout.nodes[0], sizeof(context.ds_layout.nodes[0])));
	assert(devm_qcom_ppe_ds_get(&b, &supplier, 0) == ERR_PTR(-EBUSY));
	struct qcom_ppe_ds_lease *other = devm_qcom_ppe_ds_get(&b, &supplier, 1);
	assert(other == *(struct qcom_ppe_ds_lease **)b.resource && supplier.refs == 2);
	assert(qcom_ppe_ds_generation(other) == first_generation);
	assert(!edma_ds_release_node(&context, 0, other));
	for (unsigned field = 0; field < 4; field++) {
		const u32 invalid[] = {0, 1, 3, 65536, UINT32_MAX};
		for (unsigned j = 0; j < ARRAY_SIZE(invalid); j++) {
			struct qcom_ppe_ds_counts c = counts;
			u32 *fields[] = {&c.reo, &c.tcl, &c.refill, &c.completion};
			*fields[field] = invalid[j];
			expect_failure(lease, c, -EINVAL); assert(!attempts);
		}
	}
	for (int i = 0; i < 4; i++) {
		reset_dma(); fail_at = i;
		expect_failure(lease, counts, -ENOMEM); assert(frees == (unsigned)i);
		const dma_addr_t bad[] = { 0x100000000ULL, 0xfffffff0, 0x100001 };
		for (unsigned j = 0; j < ARRAY_SIZE(bad); j++) {
			reset_dma(); bad_at = i; bad_address = bad[j];
			expect_failure(lease, counts, -ERANGE); assert(frees == (unsigned)i + 1);
		}
	}
	for (int i = 0; i < 2; i++) {
		reset_dma(); fail_page = i;
		expect_failure(lease, counts, -ENOMEM);
		assert(frees == 4 && page_frees == (unsigned)i && unmaps == (unsigned)i * 2);
	}
	for (int i = 0; i < 4; i++) {
		reset_dma(); fail_map = i;
		expect_failure(lease, counts, -EIO);
		assert(frees == 4 && page_frees == (unsigned)i / 2 + 1 && unmaps == (unsigned)i);
		reset_dma(); bad_map = i; bad_shared_address = 0x100000001ULL;
		expect_failure(lease, counts, i % 2 ? -EXDEV : -ERANGE);
		assert(frees == 4 && page_frees == (unsigned)i / 2 + 1 && unmaps == (unsigned)i + 1);
	}
	reset_dma(); bad_map = 1; bad_shared_address = 0x18000000;
	expect_failure(lease, counts, -EXDEV);
	assert(frees == 4 && page_frees == 1 && unmaps == 2);
	reset_dma(); assert(!qcom_ppe_ds_prepare(lease, &counts, &out));
	assert(pages_live == 2 && maps_live == 4);
	assert(out.shared[QCOM_PPE_DS_REO_TO_PPE].entries == counts.reo);
	assert(out.shared[QCOM_PPE_DS_REO_TO_PPE].bytes == counts.reo * 32);
	assert(out.shared[QCOM_PPE_DS_REO_TO_PPE].address == mappings[0].addr);
	assert(mappings[0].page == mappings[1].page);
	assert(out.shared[QCOM_PPE_DS_PPE_TO_TCL].entries == counts.tcl);
	assert(out.shared[QCOM_PPE_DS_PPE_TO_TCL].bytes == counts.tcl * 32);
	assert(out.shared[QCOM_PPE_DS_PPE_TO_TCL].address == mappings[2].addr);
	assert(mappings[2].page == mappings[3].page && mappings[0].page != mappings[2].page);
	const u32 sizes[] = {4096, 2048, 16384, 32768}, entries[] = {256,128,512,1024};
	for (unsigned i = 0; i < 4; i++) {
		assert(out.arrays[i].bytes == sizes[i] && out.arrays[i].entries == entries[i]);
		assert(out.arrays[i].address == allocations[i].address);
		for (unsigned j = 0; j < sizes[i]; j++) assert(((unsigned char *)allocations[i].cpu)[j] == 0);
	}
	assert(qcom_ppe_ds_prepare(lease, &counts, &out) == -EBUSY && attempts == 4);
	qcom_ppe_ds_unprepare(lease); assert(frees == 4 && !live && !pages_live && !maps_live && page_frees == 2 && unmaps == 4);
	qcom_ppe_ds_unprepare(lease); assert(frees == 4 && page_frees == 2 && unmaps == 4);
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 0) == ERR_PTR(-EBUSY));
	registration(lease, &counts);
	prefill(lease, &counts);
	active_ring_lifecycle(lease, &counts);
	shared_cursor_exchange(lease, &counts);
	retained_recovery(lease, &counts);
	vp_reservations(lease, other);
	simultaneous_vp_queues(lease, other, &counts);
	endpoint_bindings(lease, other, &a, &b, &foreign);
	/* Group hold joins original provider and DMA lifetime before exposure. */
	fail_module = true;
	assert(qcom_ppe_ds_group_hold(lease) == -ENODEV && !module_refs);
	fail_module = false;
	assert(qcom_ppe_ds_group_release(lease) == -EINVAL);
	assert(qcom_ppe_ds_group_unprepare(lease) == -EINVAL);
	assert(!qcom_ppe_ds_group_hold(lease) && module_refs == 1);
	assert(qcom_ppe_ds_group_hold(lease) == -EBUSY && module_refs == 1);
	reset_mmio(); reset_dma(); assert(!qcom_ppe_ds_prepare(lease, &counts, &out));
	struct qcom_ppe_ds_indices group_indices;
	assert(!qcom_ppe_ds_register(lease, &group_indices));
	unsigned group_writes = writes;
	assert(qcom_ppe_ds_unprepare(lease) == -EBUSY && writes == group_writes && live == 4 && maps_live == 4);
	/* Scoped retirement after a bilateral fence retains the group hold. */
	fail_write = writes; write_reaches_device = false;
	assert(qcom_ppe_ds_group_unprepare(lease) == -EIO && module_refs == 1 && live == 4 && maps_live == 4);
	fail_write = -1;
	assert(!qcom_ppe_ds_group_unprepare(lease) && module_refs == 1);
	assert_mmio_restored(); assert(!live && !maps_live && !pages_live);
	assert(qcom_ppe_ds_group_hold(lease) == -EBUSY);
	assert(qcom_ppe_ds_unprepare(lease) == -EBUSY);
	assert(devm_qcom_ppe_ds_get(&b, &supplier, 0) == ERR_PTR(-EBUSY));
	reset_mmio(); reset_dma(); assert(!qcom_ppe_ds_prepare(lease, &counts, &out));
	assert(!qcom_ppe_ds_register(lease, &group_indices));
	fail_write = writes; write_reaches_device = false;
	assert(qcom_ppe_ds_group_release(lease) == -EIO && module_refs == 1 && live == 4 && maps_live == 4);
	assert(qcom_ppe_ds_unprepare(lease) == -EBUSY);
	fail_write = -1;
	assert(!qcom_ppe_ds_group_release(lease) && !module_refs);
	assert_mmio_restored(); assert(!live && !maps_live && !pages_live);
	assert(qcom_ppe_ds_group_release(lease) == -EINVAL);
	reset_dma(); assert(!qcom_ppe_ds_prepare(lease, &counts, &out));
	unbind(&a); assert(!live && frees == 4 && !pages_live && !maps_live && page_frees == 2 && unmaps == 4 && !context.ds_owner[0] && supplier.refs == 1);
	lease = devm_qcom_ppe_ds_get(&a, &supplier, 0); assert(lease == *(struct qcom_ppe_ds_lease **)a.resource);
	/* Unbind of a never-enabled node after failed inactive register
	 * restoration forbids reacquisition until the supplier resets.
	 */
	reset_mmio(); reset_dma(); assert(!qcom_ppe_ds_prepare(lease, &counts, &out));
	struct qcom_ppe_ds_indices indices;
	assert(!qcom_ppe_ds_register(lease, &indices));
	fail_write = writes; write_reaches_device = false;
	unbind(&a);
	assert(!live && !maps_live && !pages_live && !context.ds_owner[0]);
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 0) == ERR_PTR(-EIO));
	unbind(&b); assert(!supplier.refs && !a.refs && !b.refs && !heap_leases);
	edma_ds_unpublish(&context); assert(!edma_ds_provider);
	/* Supplier reprobe clears the inactive-only node poison, but not a
	 * group abandonment. No managed release may free exposed backing. */
	context.ds_poisoned[0] = false;
	edma_ds_publish(&context);
	lease = devm_qcom_ppe_ds_get(&a, &supplier, 0);
	other = devm_qcom_ppe_ds_get(&b, &supplier, 1);
	const u64 second_generation = qcom_ppe_ds_generation(lease);
	assert(second_generation > first_generation && qcom_ppe_ds_generation(other) == second_generation);
	assert(!qcom_ppe_ds_group_hold(lease));
	assert(!qcom_ppe_ds_group_hold(other));
	reset_mmio(); reset_dma(); assert(!qcom_ppe_ds_prepare(lease, &counts, &out));
	assert(!qcom_ppe_ds_register(lease, &indices));
	struct net_device abandoned_mld = {
		.dev.parent = &a, .reg_state = NETREG_REGISTERED, .type = ARPHRD_ETHER,
	};
	struct qcom_ppe_ds_vp abandoned_vp;
	assert(!qcom_ppe_ds_vp_reserve(other, 9, 401, &abandoned_vp));
	rtnl_locked = true;
	assert(!qcom_ppe_ds_vp_bind_netdev(other, &abandoned_vp, lease, &abandoned_mld));
	assert(abandoned_mld.refs == 1);
	rtnl_locked = false;
	group_writes = writes;
	unbind(&a);
	assert(!abandoned_mld.refs);
	assert(!a.resource && a.refs == 1 && supplier.refs == 2 && module_refs == 2);
	assert(live == 4 && maps_live == 4 && pages_live == 2 && !frees && !unmaps);
	assert(writes == group_writes && !context.ds_owner[0]);
	assert(qcom_ppe_ds_group_release(lease) == -ENODEV);
	assert(qcom_ppe_ds_group_unprepare(lease) == -ENODEV);
	assert(qcom_ppe_ds_prepare(lease, &counts, &out) == -ENODEV);
	assert(qcom_ppe_ds_register(lease, &indices) == -ENODEV);
	assert(qcom_ppe_ds_unprepare(lease) == -EBUSY);
	assert(qcom_ppe_ds_prepare(other, &counts, &out) == -ENODEV);
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 0) == ERR_PTR(-EIO));
	assert(qcom_ppe_ds_group_release(other) == -EBUSY);
	assert(!qcom_ppe_ds_vp_release(other, &abandoned_vp));
	assert(!qcom_ppe_ds_group_release(other));
	unbind(&b); assert(module_refs == 1 && supplier.refs == 1 && heap_leases == 1);
	edma_ds_unpublish(&context); assert(!edma_ds_provider);
	context.ds_poisoned[0] = false;
	edma_ds_publish(&context);
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 0) == ERR_PTR(-EIO));
	assert(devm_qcom_ppe_ds_get(&b, &supplier, 1) == ERR_PTR(-EIO));
	assert(qcom_ppe_ds_generation(lease) == second_generation);
	edma_ds_unpublish(&context);
	edma_ds_netdev_exit();
	assert(live == 4 && maps_live == 4 && pages_live == 2 && module_refs == 1);
	puts("EDMA group retention: scoped restart, failed release retry and permanent abandoned-domain quarantine passed");
	puts("EDMA provider: lease, geometry, DMA rollback, zeroing, teardown and reacquisition passed");
}
