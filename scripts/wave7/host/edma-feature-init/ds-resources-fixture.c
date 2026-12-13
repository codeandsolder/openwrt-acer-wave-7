/* SPDX-License-Identifier: GPL-2.0-only */
#include <assert.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdbool.h>

typedef uint32_t u32;
typedef uint8_t u8;
/* DEFINITIONS */
/* IMPLEMENTATION */

static unsigned cases;

static struct edma_ring_info rings[] = {
	[QCOM_PPE_DS_RXFILL] = {8, 4, 4},
	[QCOM_PPE_DS_TXCMPL] = {24, 4, 12},
	[QCOM_PPE_DS_RXDESC] = {16, 12, 4},
	[QCOM_PPE_DS_TXDESC] = {24, 4, 12},
};

static const struct edma_hw_info hw = {
	.rxfill = &rings[QCOM_PPE_DS_RXFILL],
	.txcmpl = &rings[QCOM_PPE_DS_TXCMPL],
	.rx = &rings[QCOM_PPE_DS_RXDESC],
	.tx = &rings[QCOM_PPE_DS_TXDESC],
};

static const struct edma_ds_layout valid = {
	.count = 2,
	.nodes = {
		{ .rings = {1, 1, 1, 1}, .queue_start = 32, .queue_count = 8,
		  .irqs = {152, 160, 128} },
		{ .rings = {2, 2, 2, 2}, .queue_start = 40, .queue_count = 8,
		  .irqs = {153, 161, 129} },
	},
};

static u32 rx_irqs[] = {139, 140, 141, 142};
static u32 tx_irqs[] = {163, 164, 165, 166, 167, 168, 169, 170,
			171, 172, 173, 174};
static const struct edma_intr_info intr = {
	.intr_rx = rx_irqs,
	.intr_txcmpl = tx_irqs,
	.intr_misc = 191,
};

static void check(const struct edma_ds_layout *layout, bool expected)
{
	assert((edma_ds_validate(layout, &hw, 32, 0, 63) == 0) == expected);
	cases++;
}

static void check_irqs(const struct edma_ds_layout *layout, bool expected)
{
	assert((edma_ds_validate_irqs(layout, &hw, &intr) == 0) == expected);
	cases++;
}

int main(void)
{
	struct edma_ds_layout l = valid;

	check(&l, true);
	check_irqs(&l, true);
	/* Every ring namespace is independent. Check the entire address
	 * range, including the first unavailable ring and overflow values.
	 */
	l.count = 1;
	for (unsigned r = 0; r < QCOM_PPE_DS_RING_COUNT; r++) {
		for (u32 id = 0; id <= 64; id++) {
			const struct edma_ring_info *info = &rings[r];

			l.nodes[0].rings[r] = id;
			check(&l, id < info->max_rings &&
			      !(id >= info->ring_start &&
				id - info->ring_start < info->num_rings));
		}
		l.nodes[0].rings[r] = UINT32_MAX;
		check(&l, false);
		l.nodes[0].rings[r] = 1;
	}
	/* Validate every short interval, including invalid lengths and the
	 * exact upper bound. No wraparound may create an admitted range.
	 */
	for (u32 start = 0; start <= 65; start++) {
		for (u32 count = 0; count <= 65; count++) {
			l.nodes[0].queue_start = start;
			l.nodes[0].queue_count = count;
			check(&l, start >= 32 && start <= 63 &&
			      count && count <= 64 - start);
		}
	}
	l.nodes[0].queue_start = UINT32_MAX;
	l.nodes[0].queue_count = 2;
	check(&l, false);
	l.nodes[0].queue_start = 32;
	l.nodes[0].queue_count = UINT32_MAX;
	check(&l, false);

	/* Pairwise conflicts: reject even a single ring collision, and
	 * accept adjacent ranges regardless of ordering.
	 */
	l = valid;
	for (unsigned r = 0; r < QCOM_PPE_DS_RING_COUNT; r++) {
		l.nodes[1].rings[r] = l.nodes[0].rings[r];
		check(&l, false);
		l.nodes[1].rings[r] = 2;
	}
	for (u32 a = 32; a <= 63; a++) {
		for (u32 b = 32; b <= 63; b++) {
			l.nodes[0].queue_start = a;
			l.nodes[1].queue_start = b;
			for (u32 na = 1; na <= 64 - a; na++) {
				for (u32 nb = 1; nb <= 64 - b; nb++) {
					l.nodes[0].queue_count = na;
					l.nodes[1].queue_count = nb;
					check(&l, a + na <= b || b + nb <= a);
				}
			}
		}
	}
	l = valid;
	l.count = 0;
	check(&l, false);
	check_irqs(&l, false);
	l.count = EDMA_DS_MAX_NODES + 1;
	check(&l, false);
	check_irqs(&l, false);
	l = valid;
	l.count = 4;
	l.nodes[2] = (struct qcom_ppe_ds_resources) {
		.rings = {0, 0, 0, 0}, .queue_start = 48, .queue_count = 8,
		.irqs = {151, 159, 127},
	};
	l.nodes[3] = (struct qcom_ppe_ds_resources) {
		.rings = {3, 3, 3, 3}, .queue_start = 56, .queue_count = 8,
		.irqs = {154, 162, 130},
	};
	check(&l, true);
	check_irqs(&l, true);
	/* Interrupts must be exclusive within and across nodes and from
	 * all ordinary RX/TX completion/misc IRQs.
	 */
	for (unsigned i = 0; i < l.count; i++) {
		for (unsigned r = 0; r < QCOM_PPE_DS_IRQ_COUNT; r++) {
			u32 saved = l.nodes[i].irqs[r];

			for (u32 irq = 0; irq <= 200; irq++) {
				bool ok = irq != 0 && irq != intr.intr_misc;

				for (unsigned j = 0; j < l.count; j++)
					for (unsigned s = 0; s < QCOM_PPE_DS_IRQ_COUNT; s++)
						if (j != i || s != r)
							ok &= irq != l.nodes[j].irqs[s];
				for (unsigned j = 0; j < hw.rx->num_rings; j++)
					ok &= irq != rx_irqs[j];
				for (unsigned j = 0; j < hw.txcmpl->num_rings; j++)
					ok &= irq != tx_irqs[j];
				l.nodes[i].irqs[r] = irq;
				check_irqs(&l, ok);
			}
			l.nodes[i].irqs[r] = saved;
		}
	}
	/* Limits are supplied by the actual SoC; no IPQ5332 assumptions
	 * belong in the resource validator itself.
	 */
	l = valid;
	assert(edma_ds_validate(&l, &hw, 40, 0, 63) != 0);
	assert(edma_ds_validate(&l, &hw, 32, 40, 63) != 0);
	assert(edma_ds_validate(&l, &hw, 32, 0, 46) != 0);
	assert(edma_ds_validate(&l, &hw, 32, 64, 63) != 0);
	cases += 4;
	printf("EDMA_DS_RESOURCES_PASS cases=%u\n", cases);
}
