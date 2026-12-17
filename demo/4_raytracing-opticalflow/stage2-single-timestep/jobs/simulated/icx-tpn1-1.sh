#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: SLURM job: DisCostiC simulation (OF_s2_icx_tpn1_100).

#SBATCH --job-name=OF_s2_icx_tpn1_1
#SBATCH --output=stage2-single-timestep/results/simulated/icx-tpn1-1/slurm.out
#SBATCH --error=stage2-single-timestep/results/simulated/icx-tpn1-1/slurm.err
#SBATCH --partition=multinode
#SBATCH --nodes=36
#SBATCH --ntasks=36
#SBATCH --exclusive
#SBATCH --mem=10G
#SBATCH --time=00:10:00
#SBATCH --export=NONE
set -euo pipefail
# Stop a runaway simulator log from filling the quota (2 GiB, KiB blocks).
ulimit -f 2097152
# Workers = measured ranks. World size is workers+1; the coordinator
# is an extra rank (--overcommit) on this allocation.
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
ROOT="${DISCOSTIC_ROOT:-${DISCOSTIC_EXTENSION_ROOT:-$(cd "${REPO_ROOT}/../.." && pwd)}}"
export TC_STAGE_DIR="${REPO_ROOT}/stage2-single-timestep"
export TC_PROCNUMBERS="37"
export TC_CONFIG_FILE="${REPO_ROOT}/stage2-single-timestep/configs/icx-tpn1-1.cfg"
export TC_SIM_OUT="${REPO_ROOT}/stage2-single-timestep/results/simulated/icx-tpn1-1"
export DISCOSTIC_ECM_SUBDIR="job_${SLURM_JOB_ID:-local}"
export DISCOSTIC_SRUN_PLAIN=1
export DISCOSTIC_SRUN_EXTRA="--overcommit --distribution=cyclic"
mkdir -p "${TC_SIM_OUT}"
cd "${ROOT}"
source "${REPO_ROOT}/shared/scripts/run_discostic_common.sh"
