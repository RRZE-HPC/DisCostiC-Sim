#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: SLURM job: measured RT+OF (icx-socket-100).

#SBATCH --job-name=OF_s2_meas_sock
#SBATCH --output=stage2-single-timestep/results/measured/icx-socket-1/slurm.out
#SBATCH --error=stage2-single-timestep/results/measured/icx-socket-1/slurm.err
#SBATCH --partition=singlenode
#SBATCH --nodes=1
#SBATCH --ntasks=36
#SBATCH --ntasks-per-node=36
#SBATCH --exclusive
#SBATCH --mem=60G
#SBATCH --time=00:10:00
#SBATCH --export=NONE
#SBATCH --cpu-freq=2400000-2400000:performance
set -euo pipefail
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
OUT="${REPO_ROOT}/stage2-single-timestep/results/measured"
CASE_OUT="${REPO_ROOT}/stage2-single-timestep/results/measured/icx-socket-1"
mkdir -p "${CASE_OUT}" "${OUT}/tsv_fragments"
module load intel/2023.2.1 intelmpi/2021.16.0 2>/dev/null || module load intel/2025.2.0 intelmpi/2021.16.0
source "${REPO_ROOT}/shared/scripts/measured_common.sh"
export MEASURED_CPU_FREQ=2400000-2400000:performance
measured_benchmark_prepare
TSV="${OUT}/stage2-measured-1.tsv"
FRAG="${OUT}/tsv_fragments/job_${SLURM_JOB_ID}.tsv"
OUTFILE="${CASE_OUT}/icx-socket-1.out"
measured_srun_to_file 36 "9 2 10 0.00001 4 20 0 0.625 0.0" "${OUTFILE}"
read -r wall med mn mx nrep rmed < <(measured_parse_steady_steps "${OUTFILE}")
TSV_HEADER=$'config\tlevels\tss\tinner_steps\tnreps\tnprocs\twall_seconds\tmedian_rep_s\tcheck\twall_min\twall_max\tn_repeats\twall_rank_median\twall_step_max_median'
echo -e "icx-socket-1\t9\t2\t4\t1\t36\t${wall}\t${wall}\tok\t${mn}\t${mx}\t${nrep}\t${rmed}\t${med}" > "${FRAG}"
measured_tsv_append "${TSV}" "${FRAG}"
echo "Measured icx-socket-1 done: wall=${med}s repeats=${nrep}"
