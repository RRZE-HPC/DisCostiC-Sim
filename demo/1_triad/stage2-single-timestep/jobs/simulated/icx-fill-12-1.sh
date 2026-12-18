#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Stage 2 ICX node fill, 12 cores, one timestep.

#SBATCH --job-name=tria_fill_12
#SBATCH --output=stage2-single-timestep/results/simulated/icx-fill-12-1/slurm.out
#SBATCH --error=stage2-single-timestep/results/simulated/icx-fill-12-1/slurm.err
#SBATCH --partition=singlenode
#SBATCH --nodes=1
#SBATCH --ntasks=12
#SBATCH --exclusive
#SBATCH --mem=80G
#SBATCH --time=00:40:00
#SBATCH --export=NONE
#SBATCH --cpu-freq=2400000-2400000:performance
set -euo pipefail
# Stop a runaway simulator log from filling the quota (2 GiB, KiB blocks).
ulimit -f 2097152
# Workers = 12 measured ranks. World size is 13; the coordinator is overcommitted.
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
ROOT="${DISCOSTIC_ROOT:-${DISCOSTIC_EXTENSION_ROOT:-$(cd "${REPO_ROOT}/../.." && pwd)}}"
export TC_STAGE_DIR="${REPO_ROOT}/stage2-single-timestep"
export TC_PROCNUMBERS="13"
export TC_CONFIG_FILE="${TC_STAGE_DIR}/configs/icx-fill-12-1.cfg"
export TC_SIM_OUT="${TC_STAGE_DIR}/results/simulated/icx-fill-12-1"
export DISCOSTIC_ECM_SUBDIR="job_${SLURM_JOB_ID:-local}"
export DISCOSTIC_CPU_FREQ=2400000-2400000:performance
export DISCOSTIC_SRUN_EXTRA="--overcommit"
mkdir -p "${TC_SIM_OUT}"
cd "${ROOT}"
source "${REPO_ROOT}/shared/scripts/run_discostic_common.sh"
