#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: SLURM job: Stage 4 idlewave DisCostiC simulation (spr-idlewave).

#SBATCH --job-name=TC_s4_spr_idlewave
#SBATCH --output=stage4-idlewave/results/simulated/spr/slurm.out
#SBATCH --error=stage4-idlewave/results/simulated/spr/slurm.err
#SBATCH --partition=spr1tb
#SBATCH --nodes=1
#SBATCH --ntasks=104
#SBATCH --ntasks-per-node=104
#SBATCH --exclusive
#SBATCH --mem=130G
#SBATCH --time=00:35:00
#SBATCH --export=NONE
set -euo pipefail
# Stop a runaway simulator log from filling the quota (2 GiB, KiB blocks).
ulimit -f 2097152
# Workers = 104 measured ranks. World size is 105; the coordinator is overcommitted.
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
ROOT="${DISCOSTIC_ROOT:-${DISCOSTIC_EXTENSION_ROOT:-$(cd "${REPO_ROOT}/../.." && pwd)}}"
export TC_STAGE_DIR="${REPO_ROOT}/stage4-idlewave"
export TC_PROCNUMBERS="105"
export TC_CONFIG_FILE="${TC_STAGE_DIR}/configs/spr-idlewave.cfg"
export TC_SIM_OUT="${TC_STAGE_DIR}/results/simulated/spr"
export DISCOSTIC_ECM_SUBDIR="job_${SLURM_JOB_ID:-local}"
export DISCOSTIC_SRUN_EXTRA="--overcommit"
mkdir -p "${TC_SIM_OUT}"
cd "${ROOT}"
source "${REPO_ROOT}/shared/scripts/run_discostic_common.sh"
