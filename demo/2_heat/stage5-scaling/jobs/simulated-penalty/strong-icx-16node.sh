#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
#
# Purpose: SLURM job: Stage 5 scaling DisCostiC simulation (penalty case) (strong-icx-16node).

#SBATCH --job-name=HEAT_s5p_strong_16node
#SBATCH --output=stage5-scaling/results/simulated-penalty/strong-icx-16node/slurm.out
#SBATCH --error=stage5-scaling/results/simulated-penalty/strong-icx-16node/slurm.err
#SBATCH --partition=multinode
#SBATCH --nodes=16
#SBATCH --ntasks=1152
#SBATCH --ntasks-per-node=72
#SBATCH --exclusive
#SBATCH --mem=130G
#SBATCH --time=00:38:00
#SBATCH --export=NONE
set -euo pipefail
# Stop a runaway simulator log from filling the quota (2 GiB, KiB blocks).
ulimit -f 2097152
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
ROOT="${DISCOSTIC_ROOT:-${DISCOSTIC_EXTENSION_ROOT:-$(cd "${REPO_ROOT}/../.." && pwd)}}"
export TC_STAGE_DIR="${REPO_ROOT}/stage5-scaling"
export TC_PROCNUMBERS="1152"
export TC_CONFIG_FILE="${TC_STAGE_DIR}/configs-penalty/strong-icx-16node.cfg"
export TC_SIM_OUT="${TC_STAGE_DIR}/results/simulated-penalty/strong-icx-16node"
export DISCOSTIC_ECM_SUBDIR="job_${SLURM_JOB_ID:-local}"
mkdir -p "${TC_SIM_OUT}"
cd "${ROOT}"
source "${REPO_ROOT}/shared/scripts/run_discostic_common.sh"
