#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Optional Stage 2 test — measured STREAM Triad, 1 node × 72 ranks.
#          Not part of run_job_chain.py. Submit by hand if you want this case.

#SBATCH --job-name=TC_s2_meas_onenode
#SBATCH --output=stage2-single-timestep/results/measured/icx-onenode-1/slurm.out
#SBATCH --error=stage2-single-timestep/results/measured/icx-onenode-1/slurm.err
#SBATCH --partition=singlenode
#SBATCH --nodes=1
#SBATCH --ntasks=72
#SBATCH --ntasks-per-node=72
#SBATCH --exclusive
#SBATCH --time=00:10:00
#SBATCH --mem=60G
#SBATCH --export=NONE
#SBATCH --cpu-freq=2400000-2400000:performance
set -euo pipefail
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
OUT="${REPO_ROOT}/stage2-single-timestep/results/measured"
CASE_OUT="${OUT}/icx-onenode-1"
mkdir -p "${CASE_OUT}" "${OUT}/tsv_fragments"
module load intel/2023.2.1 intelmpi/2021.16.0 2>/dev/null || module load intel/2025.2.0 intelmpi/2021.16.0
source "${REPO_ROOT}/shared/scripts/measured_common.sh"
measured_benchmark_prepare
export STREAM_PER_ITER=1
TSV="${OUT}/stage2-measured-1.tsv"
FRAG="${OUT}/tsv_fragments/job_${SLURM_JOB_ID}.tsv"
tmp="${CASE_OUT}/icx-onenode-1.out"
cd "${MEASURED_BENCH_DIR:-${REPO_ROOT}/shared/benchmarks}"
# Full node: both sockets, CPUs 0-71
srun --cpu-freq=2400000-2400000:performance \
    --cpu-bind=map_cpu:$(seq -s, 0 71) -n 72 \
    ./mpi_stream_bench_comm 1073741824 20 > "${tmp}" 2>&1
cp "${tmp}" "${OUT}/icx-onenode-1.out"
read -r wall med mn mx nrep rmed < <(measured_parse_iter_max "${tmp}")
chk=$(grep '^wall_seconds=' "${tmp}" | tail -1 | sed -n 's/.*check=\([^ ]*\).*/\1/p')
read -r bw gflops < <(python3 -c "n=1073741824; w=float('${wall}'); print(f'{4*8*n/w/1e9:.3f} {2*n/w/1e9:.6f}')")
TSV_HEADER=$'config\tN_total\tntimes\tnprocs\twall_seconds\tbw_gb_s\tgflops\tcheck\twall_min\twall_max\tn_repeats\twall_rank_median\twall_step_max_median'
echo -e "icx-onenode-1\t1073741824\t1\t72\t${wall}\t${bw}\t${gflops}\t${chk}\t${mn}\t${mx}\t${nrep}\t${rmed}\t${med}" > "${FRAG}"
measured_tsv_append "${TSV}" "${FRAG}"
echo "ICX onenode Stage 2 measured done wall=${wall}s bw=${bw} gflops=${gflops} nprocs=72"
