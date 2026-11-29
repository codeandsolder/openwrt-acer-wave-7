#!/usr/bin/env python3
"""Exercise the actual EDMA page-pool allocation, DMA and receive-chain helpers."""
import argparse
from pathlib import Path
import re
import subprocess


def extract(text, name):
    return re.search(r"^(?:static )?[^\n]+\b" + name + r"\([^;]*?\)\n\{.*?^\}", text, re.M | re.S)[0]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ppe_source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    rx = (args.ppe_source / "edma_rx.c").read_text()
    cfg = (args.ppe_source / "edma_cfg_rx.c").read_text()
    header = (args.ppe_source / "edma_rx.h").read_text()
    functions = "\n".join(extract(rx, name) for name in (
        "edma_rx_pool_skb", "edma_rx_release_dma", "edma_rx_segment_valid",
        "edma_rx_drop_chain", "edma_rx_alloc_buffer_list",
        "edma_rx_refill_retry", "edma_rx_napi_poll"))
    functions += "\n" + extract(cfg, "edma_cfg_rx_pool_create")
    definitions = "\n".join(re.search(r"^#define " + name + r"\s+[^\n]+", header, re.M)[0]
                            for name in ("EDMA_RX_SKB_HEADROOM", "EDMA_RX_POOL_HEADROOM",
                                         "EDMA_RX_RING_SIZE", "EDMA_RX_RING_SIZE_MASK",
                                         "EDMA_RXFILL_BUF_SIZE_MASK"))
    fixture = Path(__file__).with_name("rx-page-pool-fixture.c").read_text()
    source = args.output / "fixture.c"
    source.write_text(fixture.replace("/* DEFINITIONS */", definitions)
                      .replace("/* IMPLEMENTATION */", functions))
    # Verify integration order, not a surrogate model of the kernel.
    cleanup = extract(cfg, "edma_cfg_rx_rings_cleanup")
    assert cleanup.index("edma_cfg_rx_desc_ring_cleanup(") < cleanup.index("edma_cfg_rx_fill_ring_cleanup(")
    delete = extract(cfg, "edma_cfg_rx_napi_delete")
    assert delete.index("napi_disable(") < delete.index("page_pool_disable_direct_recycling(") < delete.index("netif_napi_del(")
    add = extract(cfg, "edma_cfg_rx_napi_add")
    assert add.index("netif_napi_add_weight(") < add.index("page_pool_enable_direct_recycling(")
    assert delete.index("timer_shutdown_sync(") < delete.index("netif_napi_del(")
    assert add.index("timer_setup(") < add.index("page_pool_enable_direct_recycling(")
    reap = extract(rx, "edma_rx_reap")
    assert reap.index("next_skb = ", reap.index("/* Get the next Rx descriptor. */")) < reap.index("edma_rx_segment_valid(")
    assert "edma_rx_release_dma(rxdesc_ring->rxfill, skb, dma_addr, len)" in reap
    obj, exe = source.with_suffix(".o"), source.with_suffix("")
    subprocess.run(["sccache", "gcc", "-std=gnu11", "-Wall", "-Wextra", "-Werror",
                    "-O2", "-c", str(source), "-o", str(obj)], check=True)
    subprocess.run(["gcc", str(obj), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)


if __name__ == "__main__":
    main()
