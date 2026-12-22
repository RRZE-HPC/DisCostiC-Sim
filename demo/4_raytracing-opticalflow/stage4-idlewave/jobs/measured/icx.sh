#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: SLURM job: measured RT+OF (icx).

#SBATCH --job-name=OF_s4_meas_icx
#SBATCH --output=stage4-idlewave/results/measured/icx/slurm.out
#SBATCH --error=stage4-idlewave/results/measured/icx/slurm.err
#SBATCH --partition=singlenode
#SBATCH --nodes=1
#SBATCH --ntasks=72
#SBATCH --ntasks-per-node=72
#SBATCH --exclusive
#SBATCH --mem=130G
#SBATCH --time=00:10:00
#SBATCH --export=NONE
#SBATCH --cpu-freq=2400000-2400000:performance
set -euo pipefail
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
OUT="${REPO_ROOT}/stage4-idlewave/results/measured"
CASE_OUT="${REPO_ROOT}/stage4-idlewave/results/measured/icx"
mkdir -p "${CASE_OUT}" "${OUT}/tsv_fragments"
module load intel/2023.2.1 intelmpi/2021.16.0 2>/dev/null || module load intel/2025.2.0 intelmpi/2021.16.0
source "${REPO_ROOT}/shared/scripts/measured_common.sh"
export MEASURED_CPU_FREQ=2400000-2400000:performance
measured_benchmark_prepare
echo "benchmark sha256 $(sha256sum "${MEASURED_BENCH_BIN}" | awk '{print $1}')  ${MEASURED_BENCH_BIN}"
# delay = 25 x the delayed rank's median first-compute time (steps 0-9)
export RTOF_IDLEWAVE_RANK=36
export RTOF_IDLEWAVE_STEP=10
export RTOF_IDLEWAVE_MULT=25
export RTOF_STEP_TIMING="${CASE_OUT}/step_timing.csv"
TSV="${OUT}/stage4-measured.tsv"
FRAG="${OUT}/tsv_fragments/job_${SLURM_JOB_ID}.tsv"
OUTFILE="${CASE_OUT}/icx.out"
measured_srun_to_file 72 "9 2 10 0.00001 4 110 0 0.625 0.0" "${OUTFILE}"
read -r wall med nreps < <(measured_parse_wall_seconds "${OUTFILE}")
echo -e "icx\t9\t2\t4\t${nreps}\t72\t${wall}\t${med}\tok" > "${FRAG}"
measured_tsv_append "${TSV}" "${FRAG}"
echo "Measured icx done: wall=${wall}s median_rep=${med}s reps=${nreps}"
