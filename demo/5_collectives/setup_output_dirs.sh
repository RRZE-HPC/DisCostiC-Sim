#!/bin/bash
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Create SLURM output/error parent directories required before job submission.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

for algo in bcast-binomial bcast-ring reduce-binomial allreduce-recdbl; do
  mkdir -p \
    "${SCRIPT_DIR}/stage1-collective-cost/results/measured/${algo}" \
    "${SCRIPT_DIR}/stage1-collective-cost/results/simulated/${algo}-tpn36" \
    "${SCRIPT_DIR}/stage1-collective-cost/results/simulated/${algo}-tpn72"
done

mkdir -p \
  "${SCRIPT_DIR}/stage1-collective-cost/figures" \
  "${SCRIPT_DIR}/job_configs"

echo "All SLURM output directories created under: ${SCRIPT_DIR}"
