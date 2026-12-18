#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Stage 2 SPR node fill, 104 cores, one timestep.

#SBATCH --job-name=TC_sprfill_104
#SBATCH --output=stage2-single-timestep/results/simulated/spr-fill-104-1/slurm.out
#SBATCH --error=stage2-single-timestep/results/simulated/spr-fill-104-1/slurm.err
#SBATCH --partition=spr1tb
#SBATCH --nodes=1
#SBATCH --ntasks=104
#SBATCH --exclusive
#SBATCH --mem=80G
#SBATCH --time=00:30:00
#SBATCH --export=NONE
#SBATCH --cpu-freq=2000000-2000000:performance
set -euo pipefail
# Stop a runaway simulator log from filling the quota (2 GiB, KiB blocks).
ulimit -f 2097152
# Workers = 104 measured ranks. World size is 105; the coordinator is overcommitted.
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
ROOT="${DISCOSTIC_ROOT:-${DISCOSTIC_EXTENSION_ROOT:-$(cd "${REPO_ROOT}/../.." && pwd)}}"
export TC_STAGE_DIR="${REPO_ROOT}/stage2-single-timestep"
export TC_PROCNUMBERS="105"
export TC_CONFIG_FILE="${TC_STAGE_DIR}/configs/spr-fill-104-1.cfg"
export TC_SIM_OUT="${TC_STAGE_DIR}/results/simulated/spr-fill-104-1"
export DISCOSTIC_ECM_SUBDIR="job_${SLURM_JOB_ID:-local}"
export DISCOSTIC_CPU_FREQ=2000000-2000000:performance
export DISCOSTIC_SRUN_EXTRA="--overcommit"
mkdir -p "${TC_SIM_OUT}"
cd "${ROOT}"
source "${REPO_ROOT}/shared/scripts/run_discostic_common.sh"
