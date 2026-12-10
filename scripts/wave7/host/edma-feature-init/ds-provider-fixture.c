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
#define U16_MAX UINT16_MAX
#define U32_MAX UINT32_MAX
#define EPROBE_DEFER 517
#define GFP_KERNEL 0
#define GFP_DMA32 1
#define __GFP_ZERO 2
#define DMA_BIDIRECTIONAL 0
#define DMA_MAPPING_ERROR UINT64_MAX
#define DL_FLAG_AUTOREMOVE_CONSUMER 1
#define EXPORT_SYMBOL_GPL(name)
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
struct device { bool locked, bound; unsigned refs; void *resource; };
struct resource { void (*release)(struct device *, void *); max_align_t data[]; };
static bool fail_devres, fail_link;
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
struct ppe_device { struct device *dev; };
struct edma_context {
	struct ppe_device *ppe_dev;
	struct edma_ds_layout ds_layout;
	int ds_error;
	struct qcom_ppe_ds_lease *ds_owner[EDMA_DS_MAX_NODES];
};
static struct device supplier = { .bound = true };
static struct ppe_device ppe = { &supplier };
static struct edma_context context = { .ppe_dev = &ppe, .ds_layout = { .count = 2, .nodes = {
	{ .rings = {1,2,3,4}, .queue_start = 32, .queue_count = 8, .irqs = {11,12,13} },
	{ .rings = {5,6,7,8}, .queue_start = 40, .queue_count = 8, .irqs = {21,22,23} }
}} };
static struct { void *cpu; size_t bytes; dma_addr_t address; } allocations[4];
static unsigned attempts, live, frees;
static int fail_at = -1, bad_at = -1;
static dma_addr_t bad_address;
static void *dma_alloc_coherent(struct device *d, size_t bytes, dma_addr_t *address, int flags)
{
	assert(d == &supplier && d->refs && context.ds_owner[0]);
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
	assert(d == &supplier && d->refs && context.ds_owner[0] && live);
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
static struct { struct device *dev; struct page *page; dma_addr_t addr; size_t bytes; } mappings[4];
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
int main(void)
{
	struct device a = {0}, b = {0}, foreign = { .bound = true };
	const struct qcom_ppe_ds_counts counts = { 1024, 512, 256, 128 };
	struct qcom_ppe_ds_rings out;
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 0) == ERR_PTR(-ENODEV));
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
	fail_devres = false; fail_link = true;
	assert(devm_qcom_ppe_ds_get(&a, &supplier, 0) == ERR_PTR(-EINVAL));
	fail_link = false;
	assert(!supplier.refs && !context.ds_owner[0] && !a.resource);
	struct qcom_ppe_ds_lease *lease = devm_qcom_ppe_ds_get(&a, &supplier, 0);
	assert(lease == a.resource && supplier.refs == 1);
	assert(qcom_ppe_ds_dma_device(lease) == &supplier);
	assert(!memcmp(qcom_ppe_ds_resources(lease), &context.ds_layout.nodes[0], sizeof(context.ds_layout.nodes[0])));
	assert(devm_qcom_ppe_ds_get(&b, &supplier, 0) == ERR_PTR(-EBUSY));
	struct qcom_ppe_ds_lease *other = devm_qcom_ppe_ds_get(&b, &supplier, 1);
	assert(other == b.resource && supplier.refs == 2);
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
	reset_dma(); assert(!qcom_ppe_ds_prepare(lease, &counts, &out));
	unbind(&a); assert(!live && frees == 4 && !pages_live && !maps_live && page_frees == 2 && unmaps == 4 && !context.ds_owner[0] && supplier.refs == 1);
	lease = devm_qcom_ppe_ds_get(&a, &supplier, 0); assert(lease == a.resource);
	unbind(&a); unbind(&b); assert(!supplier.refs);
	edma_ds_unpublish(&context); assert(!edma_ds_provider);
	puts("EDMA provider: lease, geometry, DMA rollback, zeroing, teardown and reacquisition passed");
}
