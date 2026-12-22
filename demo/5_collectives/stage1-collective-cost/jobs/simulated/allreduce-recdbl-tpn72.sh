#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: SLURM job: Stage 1 DisCostiC simulation, Allreduce recursive doubling, allreduce-recdbl-tpn72.

#SBATCH --job-name=COLL_s1_allreducer72
#SBATCH --output=stage1-collective-cost/results/simulated/allreduce-recdbl-tpn72/slurm.out
#SBATCH --error=stage1-collective-cost/results/simulated/allreduce-recdbl-tpn72/slurm.err
#SBATCH --partition=singlenode
#SBATCH --nodes=1
#SBATCH --ntasks=72
#SBATCH --exclusive
#SBATCH --mem=130G
#SBATCH --time=00:10:00
#SBATCH --export=NONE
#SBATCH --cpu-freq=2400000-2400000:performance
set -euo pipefail
# Stop a runaway simulator log from filling the quota (2 GiB, KiB blocks).
ulimit -f 2097152
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
ROOT="${DISCOSTIC_ROOT:-${DISCOSTIC_EXTENSION_ROOT:-$(cd "${REPO_ROOT}/../.." && pwd)}}"
EXPECTED_SHA_FILE="${REPO_ROOT}/chain-logs/discostic.sha256"
if [ ! -f "${EXPECTED_SHA_FILE}" ]; then
    echo "ERROR: missing ${EXPECTED_SHA_FILE}. Submit this job through run_job_chain.py." >&2
    exit 1
fi
EXPECTED_SHA=$(awk '{print $1; exit}' "${EXPECTED_SHA_FILE}")
ACTUAL_SHA=$(sha256sum "${ROOT}/discostic" | awk '{print $1}')
echo "discostic sha256 expected=${EXPECTED_SHA}"
echo "discostic sha256 actual  =${ACTUAL_SHA}"
if [ "${ACTUAL_SHA}" != "${EXPECTED_SHA}" ]; then
    echo "ERROR: ./discostic checksum differs from ${EXPECTED_SHA_FILE}" >&2
    echo "ERROR: expected ${EXPECTED_SHA}" >&2
    echo "ERROR: actual   ${ACTUAL_SHA}" >&2
    echo "ERROR: aborting simulation job. This job does not rebuild DisCostiC." >&2
    exit 1
fi
export TC_STAGE_DIR="${REPO_ROOT}/stage1-collective-cost"
export TC_PROCNUMBERS="73"
export TC_CONFIG_FILE="${TC_STAGE_DIR}/configs/allreduce-recdbl-tpn72.cfg"
export TC_SIM_OUT="${TC_STAGE_DIR}/results/simulated/allreduce-recdbl-tpn72"
export DISCOSTIC_ECM_SUBDIR="job_${SLURM_JOB_ID:-local}"
export DISCOSTIC_CPU_FREQ=2400000-2400000:performance
export DISCOSTIC_SRUN_EXTRA="--overcommit"
mkdir -p "${TC_SIM_OUT}"
cd "${ROOT}"
source "${REPO_ROOT}/shared/scripts/run_discostic_common.sh"
