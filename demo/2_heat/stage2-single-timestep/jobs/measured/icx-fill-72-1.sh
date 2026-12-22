#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Stage 2 ICX node fill, 72 cores, one timestep.

#SBATCH --job-name=HEAT_fill_m_72
#SBATCH --output=stage2-single-timestep/results/measured/icx-fill-72-1-slurm.out
#SBATCH --error=stage2-single-timestep/results/measured/icx-fill-72-1-slurm.err
#SBATCH --partition=singlenode
#SBATCH --nodes=1
#SBATCH --ntasks=72
#SBATCH --exclusive
#SBATCH --mem=80G
#SBATCH --time=00:30:00
#SBATCH --export=NONE
#SBATCH --cpu-freq=2400000-2400000:performance
set -euo pipefail
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
OUT="${REPO_ROOT}/stage2-single-timestep/results/measured"
module load intel/2023.2.1 intelmpi/2021.16.0 2>/dev/null || module load intel/2025.2.0 intelmpi/2021.16.0
source "${REPO_ROOT}/shared/scripts/measured_common.sh"
export MEASURED_CPU_FREQ=2400000-2400000:performance
export MEASURED_CPU_BIND="map_cpu:$(seq -s, 0 71)"
export HEAT_PER_ITER=1
measured_benchmark_prepare
TSV="${OUT}/stage2-measured-1.tsv"
FRAG="${OUT}/tsv_fragments/job_${SLURM_JOB_ID}.tsv"
out="${OUT}/icx-fill-72-1.out"
measured_srun_to_file 72 92160 16384 20 "${out}"
read -r wall med mn mx nrep rmed < <(measured_parse_iter_max "${out}")
TSV_HEADER=$'config\tdim_y\tdim_x\tntimes\tnprocs\twall_seconds\twall_min\twall_max\tn_repeats\twall_rank_median\twall_step_max_median'
echo -e "icx-fill-72-1\t92160\t16384\t1\t72\t${wall}\t${mn}\t${mx}\t${nrep}\t${rmed}\t${med}" > "${FRAG}"
measured_tsv_append "${TSV}" "${FRAG}"
