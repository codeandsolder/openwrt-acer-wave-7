/* SPDX-License-Identifier: GPL-2.0-only */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stddef.h>

typedef uint64_t dma_addr_t;
typedef uint64_t phys_addr_t;
enum dma_data_direction { DMA_BIDIRECTIONAL, DMA_TO_DEVICE, DMA_FROM_DEVICE };
#define DMA_MAPPING_ERROR UINT64_MAX
#define DMA_ATTR_MMIO (1UL << 10)
#define DMA_ATTR_SKIP_CPU_SYNC (1UL << 5)
#define BUG_ON(x) assert(!(x))
#define WARN_ON_ONCE(x) (!!(x))
#define unlikely(x) (x)
#define IS_ENABLED(x) 0
#define dev_WARN_ONCE(...) ((void)0)
#define kmsan_handle_dma(...) ((void)0)
#define trace_dma_map_phys(...) ((void)0)
#define debug_dma_map_phys(...) ((void)0)
struct page { phys_addr_t phys; };
struct device;
struct dma_map_ops {
	dma_addr_t (*map_page)(struct device *, struct page *, size_t, size_t, enum dma_data_direction, unsigned long);
	dma_addr_t (*map_resource)(struct device *, phys_addr_t, size_t, enum dma_data_direction, unsigned long);
};
struct device {
	bool force, capable, unaligned, active, coherent, direct, arch_direct, iommu;
	bool iommu_bounce, iova_unaligned, iova_failure;
	unsigned bounces, vendor, syncs, iova_maps, unmaps;
	phys_addr_t last_phys;
	uint64_t *dma_mask;
	const struct dma_map_ops *ops;
};
static bool valid_dma_direction(enum dma_data_direction d) { return d <= DMA_FROM_DEVICE; }
static bool is_swiotlb_force_bounce(struct device *d) { return d->force; }
static bool dma_capable(struct device *d, dma_addr_t a, size_t n, bool ram) { return d->capable; }
static bool dma_kmalloc_needs_bounce(struct device *d, size_t n, enum dma_data_direction dir) { return d->unaligned; }
static bool is_swiotlb_active(struct device *d) { return d->active; }
static bool dev_is_dma_coherent(struct device *d) { return d->coherent; }
static dma_addr_t phys_to_dma(struct device *d, phys_addr_t p) { d->last_phys = p; return p + 0x100000; }
static dma_addr_t swiotlb_map(struct device *d, phys_addr_t p, size_t n, enum dma_data_direction dir, unsigned long attrs) { d->bounces++; return p + 0x200000; }
static struct device *current;
static void arch_sync_dma_for_device(phys_addr_t p, size_t n, enum dma_data_direction dir) { current->syncs++; }
static bool dma_map_direct(struct device *d, const struct dma_map_ops *ops) { return d->direct; }
static bool arch_dma_map_phys_direct(struct device *d, phys_addr_t end) { return d->arch_direct; }
static bool use_dma_iommu(struct device *d) { return d->iommu; }
static const struct dma_map_ops *get_dma_ops(struct device *d) { current = d; return d->ops; }
static size_t offset_in_page(phys_addr_t p) { return p & 4095; }
static struct page *phys_to_page(phys_addr_t p) { static struct page page; page.phys = p & ~4095ULL; return &page; }
static phys_addr_t page_to_phys(struct page *p) { return p->phys; }
static bool is_zone_device_page(struct page *p) { return false; }
static dma_addr_t vendor_page(struct device *d, struct page *p, size_t o, size_t n, enum dma_data_direction dir, unsigned long attrs) { d->vendor++; return p->phys + o + 0x300000; }
static dma_addr_t vendor_resource(struct device *d, phys_addr_t p, size_t n, enum dma_data_direction dir, unsigned long attrs) { d->vendor++; return p + 0x400000; }
static const struct dma_map_ops vendor_ops = { vendor_page, vendor_resource };
struct iova_domain { int dummy; };
struct iommu_dma_cookie { struct iova_domain iovad; };
struct iommu_domain { struct iommu_dma_cookie *iova_cookie; };
static struct iommu_dma_cookie cookie;
static struct iommu_domain domain = { &cookie };
static struct iommu_domain *iommu_get_dma_domain(struct device *d) { return &domain; }
static int dma_info_to_prot(enum dma_data_direction dir, bool coherent, unsigned long attrs) { return 0; }
static dma_addr_t dma_get_mask(struct device *d) { return *d->dma_mask; }
static bool dev_use_swiotlb(struct device *d, size_t n, enum dma_data_direction dir) { return d->iommu_bounce; }
static size_t iova_unaligned(struct iova_domain *d, phys_addr_t p, size_t n) { return current->iova_unaligned; }
static phys_addr_t iommu_dma_map_swiotlb(struct device *d, phys_addr_t p, size_t n, enum dma_data_direction dir, unsigned long attrs) { d->bounces++; return p + 0x200000; }
static dma_addr_t __iommu_dma_map(struct device *d, phys_addr_t p, size_t n, int prot, dma_addr_t mask) { d->iova_maps++; d->last_phys = p; return d->iova_failure ? DMA_MAPPING_ERROR : 0x800000; }
static void swiotlb_tbl_unmap_single(struct device *d, phys_addr_t p, size_t n, enum dma_data_direction dir, unsigned long attrs) { d->unmaps++; }
/* IMPLEMENTATION */
static struct device fresh(void)
{
	static uint64_t mask = UINT64_MAX;
	return (struct device) { .capable = true, .active = true, .direct = true, .dma_mask = &mask, .ops = &vendor_ops };
}
int main(void)
{
	struct page page = { .phys = 0x10000 };
	const size_t offset = 64, len = 128;
	const phys_addr_t phys = page.phys + offset;
	struct device d = fresh();
	assert(dma_map_page_no_bounce(&d, &page, offset, len, DMA_BIDIRECTIONAL) == phys + 0x100000);
	assert(d.last_phys == phys && d.syncs == 1 && !d.bounces);
	d = fresh(); d.coherent = true;
	assert(dma_map_page_no_bounce(&d, &page, offset, len, DMA_BIDIRECTIONAL) == phys + 0x100000);
	assert(!d.syncs && !d.bounces);
	for (unsigned cause = 0; cause < 3; cause++) {
		d = fresh(); d.force = cause == 0; d.capable = cause != 1; d.unaligned = cause == 2;
		assert(dma_map_page_no_bounce(&d, &page, offset, len, DMA_BIDIRECTIONAL) == DMA_MAPPING_ERROR);
		assert(!d.bounces && !d.syncs);
		assert(dma_map_page_attrs(&d, &page, offset, len, DMA_BIDIRECTIONAL, 0) == phys + 0x200000);
		assert(d.bounces == 1);
	}
	d = fresh(); d.direct = false; d.arch_direct = true;
	assert(dma_map_page_no_bounce(&d, &page, offset, len, DMA_BIDIRECTIONAL) == phys + 0x100000);
	assert(!d.vendor);
	d = fresh(); d.direct = false;
	assert(dma_map_page_no_bounce(&d, &page, offset, len, DMA_BIDIRECTIONAL) == DMA_MAPPING_ERROR && !d.vendor);
	assert(dma_map_page_attrs(&d, &page, offset, len, DMA_BIDIRECTIONAL, 0) == phys + 0x300000 && d.vendor == 1);
	assert(dma_map_phys(&d, phys, len, DMA_BIDIRECTIONAL, DMA_ATTR_MMIO) == phys + 0x400000 && d.vendor == 2);
	d = fresh(); d.direct = false; d.iommu = true; d.iommu_bounce = true; d.iova_unaligned = false;
	assert(dma_map_page_no_bounce(&d, &page, offset, len, DMA_BIDIRECTIONAL) == 0x800000);
	assert(d.iova_maps == 1 && d.last_phys == phys && !d.bounces);
	d = fresh(); d.direct = false; d.iommu = true; d.iommu_bounce = true; d.iova_unaligned = true;
	assert(dma_map_page_no_bounce(&d, &page, offset, len, DMA_BIDIRECTIONAL) == DMA_MAPPING_ERROR);
	assert(!d.bounces && !d.iova_maps && !d.syncs);
	assert(dma_map_page_attrs(&d, &page, offset, len, DMA_BIDIRECTIONAL, 0) == 0x800000);
	assert(d.bounces == 1 && d.iova_maps == 1 && d.last_phys == phys + 0x200000);
	d = fresh(); d.direct = false; d.iommu = true; d.iova_failure = true;
	assert(dma_map_page_no_bounce(&d, &page, offset, len, DMA_BIDIRECTIONAL) == DMA_MAPPING_ERROR);
	assert(!d.bounces && d.iova_maps == 1);
	d = fresh();
	assert(dma_map_page_no_bounce(&d, &page, offset, 0, DMA_BIDIRECTIONAL) == DMA_MAPPING_ERROR);
	assert(!d.syncs && !d.bounces);
	puts("DMA: direct and IOMMU no-bounce rejection, vendor rejection and ordinary mapping preserved");
}
