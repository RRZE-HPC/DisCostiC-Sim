#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: SLURM job: Stage 3 DisCostiC simulation for config icx-socket-10000 (O1 case study).

#SBATCH --job-name=TC_s3o1_icx-socket-10000
#SBATCH --output=stage3-multi-timestep/results/simulated-o1/icx-socket-10000/slurm.out
#SBATCH --error=stage3-multi-timestep/results/simulated-o1/icx-socket-10000/slurm.err
#SBATCH --partition=singlenode
#SBATCH --nodes=1
#SBATCH --ntasks=36
#SBATCH --mem=60G
#SBATCH --time=00:15:00
#SBATCH --export=NONE
set -euo pipefail
# Stop a runaway simulator log from filling the quota (2 GiB, KiB blocks).
ulimit -f 2097152
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
ROOT="${DISCOSTIC_ROOT:-${DISCOSTIC_EXTENSION_ROOT:-$(cd "${REPO_ROOT}/../.." && pwd)}}"
export TC_STAGE_DIR="${REPO_ROOT}/stage3-multi-timestep"
export TC_PROCNUMBERS="36"
export TC_CONFIG_FILE="${TC_STAGE_DIR}/configs-o1/icx-socket-10000.cfg"
export TC_SIM_OUT="${TC_STAGE_DIR}/results/simulated-o1/icx-socket-10000"
export DISCOSTIC_ECM_SUBDIR="job_${SLURM_JOB_ID:-local}"
mkdir -p "${TC_SIM_OUT}"
cd "${ROOT}"
source "${REPO_ROOT}/shared/scripts/run_discostic_common.sh"
