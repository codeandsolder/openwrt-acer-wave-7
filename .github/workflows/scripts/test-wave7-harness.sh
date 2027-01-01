#!/usr/bin/env bash
# Hardware-independent evidence, policy and orchestration regression gates.
set -euo pipefail
root=$(git rev-parse --show-toplevel)
h="$root/scripts/wave7/host/wmi-transport-lifetime"
cd "$h"
for test in \
    test-compare-load.py test-flow-plans.py test-flow-contrast.py \
    test-load-series.py test-doorbell-series.py test-module-ab-summary.py \
    test-control-variation.py test-aql-limit-profile.py test-completion-factorial.py \
    test-ppe-rss.py test-load-pm.py test-band-profile.py \
    test-edma-affinity.py test-rps-profile.py test-rebuild-module-roots.py test-rf-state.py kernel-module-inventory.py test-kernel-module-closure.py; do
    uv run --offline --no-project python -B "$test"
done
for test in summarize-mgmt-lifetime.py summarize-mgmt-driver-lifetime.py summarize-boot-wmi.py summarize-vdev-boot-log.py check-client-width.py summarize-client-width-contrast.py; do
    uv run --offline --no-project python -B "$test" --selftest
done
for test in \
    test-band-load-options.sh test-profiled-native-trial.sh test-profiled-module-ab.sh test-guarded-native-load.sh \
    test-association-trace.sh test-peer-wmi-contrast.sh test-client-width-contrast.sh test-boot-wmi-observer.sh test-lab-lock.sh test-native-predecessor.sh test-trial-output.sh test-client-restore.sh; do
    bash "$test"
done
uv run --offline --no-project python -B ../bridge-flowtable/check-source-inventory.py selftest
uv run --offline --no-project python -B bridge-load-witness.py selftest
bash ../secondary-ap/test-stage.sh
uv run --offline --no-project python -B ../tests/test-wave7-recovery-irqs.py
bash "$root/.github/workflows/scripts/test-wave7-apk-dependencies.sh"
bash "$root/.github/workflows/scripts/test-wave7-rust-cache.sh"
sh "$root/.github/workflows/scripts/test-wave7-native-radio-boot.sh"
bash "$root/.github/workflows/scripts/test-wave7-coldboot-policy.sh"
sh "$root/.github/workflows/scripts/test-wave7-ap-dp-affinity.sh"
bash "$root/.github/workflows/scripts/test-wave7-native-preinit-order.sh"
bash "$root/.github/workflows/scripts/test-wave7-firstboot-service.sh"
bash "$root/.github/workflows/scripts/test-wave7-initramfs-failure.sh"
bash "$root/.github/workflows/scripts/test-wave7-upgrade-identity.sh"
bash "$root/.github/workflows/scripts/test-wave7-upgrade-overlay.sh"
bash "$root/.github/workflows/scripts/test-wave7-runtime-build-id.sh"
echo 'Wave 7 hardware-independent harness fixtures passed'
