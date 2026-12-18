#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Stage 2 SPR node fill, 104 cores, one timestep.

#SBATCH --job-name=TC_sprfill_m_104
#SBATCH --output=stage2-single-timestep/results/measured/spr-fill-104-1-slurm.out
#SBATCH --error=stage2-single-timestep/results/measured/spr-fill-104-1-slurm.err
#SBATCH --partition=spr1tb
#SBATCH --nodes=1
#SBATCH --ntasks=104
#SBATCH --exclusive
#SBATCH --mem=80G
#SBATCH --time=00:20:00
#SBATCH --export=NONE
#SBATCH --cpu-freq=2000000-2000000:performance
set -euo pipefail
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
OUT="${REPO_ROOT}/stage2-single-timestep/results/measured"
module load intel/2023.2.1 intelmpi/2021.16.0 2>/dev/null || module load intel/2025.2.0 intelmpi/2021.16.0
source "${REPO_ROOT}/shared/scripts/measured_common.sh"
export STREAM_PER_ITER=1
measured_benchmark_prepare
TSV="${OUT}/stage2-measured-1.tsv"
FRAG="${OUT}/tsv_fragments/job_${SLURM_JOB_ID}.tsv"
tmp="${OUT}/spr-fill-104-1.out"
srun --cpu-freq=2000000-2000000:performance \
    --cpu-bind=map_cpu:$(seq -s, 0 103) -n 104 \
    ./mpi_stream_bench_comm 1073741824 20 > "${tmp}" 2>&1
read -r wall med mn mx nrep rmed < <(measured_parse_iter_max "${tmp}")
chk=$(grep '^wall_seconds=' "${tmp}" | tail -1 | sed -n 's/.*check=\([^ ]*\).*/\1/p')
read -r bw gflops < <(python3 -c "n=1073741824; w=float('${wall}'); print(f'{4*8*n/w/1e9:.3f} {2*n/w/1e9:.6f}')")
TSV_HEADER=$'config\tN_total\tntimes\tnprocs\twall_seconds\tbw_gb_s\tgflops\tcheck\twall_min\twall_max\tn_repeats\twall_rank_median\twall_step_max_median'
echo -e "spr-fill-104-1\t1073741824\t1\t104\t${wall}\t${bw}\t${gflops}\t${chk}\t${mn}\t${mx}\t${nrep}\t${rmed}\t${med}" > "${FRAG}"
measured_tsv_append "${TSV}" "${FRAG}"
