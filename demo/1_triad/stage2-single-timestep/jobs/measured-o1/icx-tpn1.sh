#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: SLURM job: Stage 2 O1 case-study measured STREAM Triad on ICX (tpn=1).

#SBATCH --job-name=TC_sO1_2_icx_tpn1
#SBATCH --output=stage2-single-timestep/results/measured-o1/icx-tpn1-slurm.out
#SBATCH --error=stage2-single-timestep/results/measured-o1/icx-tpn1-slurm.err
#SBATCH --partition=multinode
#SBATCH --nodes=36
#SBATCH --ntasks=36
#SBATCH --time=00:10:00
#SBATCH --mem=10G
#SBATCH --export=NONE
#SBATCH --cpu-freq=2400000-2400000:performance
set -euo pipefail
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
ROOT="${DISCOSTIC_ROOT:-${DISCOSTIC_EXTENSION_ROOT:-$(cd "${REPO_ROOT}/../.." && pwd)}}"
OUT="${REPO_ROOT}/stage2-single-timestep/results/measured-o1"
module load intel/2023.2.1 intelmpi/2021.16.0 2>/dev/null || module load intel/2025.2.0 intelmpi/2021.16.0
source "${REPO_ROOT}/shared/scripts/measured_common.sh"
export MEASURED_CPU_FREQ=2400000-2400000:performance
export MEASURED_BENCH_OPT=O1
measured_benchmark_prepare
export STREAM_PER_ITER=1
TSV="${OUT}/stage2-measured-1.tsv"
FRAG="${OUT}/tsv_fragments/job_${SLURM_JOB_ID}.tsv"
# One rank per node on core 0 (socket 0) so each rank sees single-core STREAM
# bandwidth, matching the single-core ECM used for tpn=1.
srun --cpu-freq=2400000-2400000:performance -N 36 -n 36 --ntasks-per-node=1 \
    --cpu-bind=map_cpu:0 \
    ./mpi_stream_bench_comm_O1 1000000000 20 | tee "${OUT}/icx-tpn1-1.out"
read -r wall med mn mx nrep rmed < <(measured_parse_iter_max "${OUT}/icx-tpn1-1.out")
chk=$(grep '^wall_seconds=' "${OUT}/icx-tpn1-1.out" | tail -1 | sed -n 's/.*check=\([^ ]*\).*/\1/p')
read -r bw gflops < <(python3 -c "n=1000000000; w=float('${wall}'); print(f'{4*8*n/w/1e9:.3f} {2*n/w/1e9:.6f}')")
TSV_HEADER=$'config\tN_total\tntimes\tnprocs\twall_seconds\tbw_gb_s\tgflops\tcheck\twall_min\twall_max\tn_repeats\twall_rank_median\twall_step_max_median'
echo -e "icx-tpn1-1\t1000000000\t1\t36\t${wall}\t${bw}\t${gflops}\t${chk}\t${mn}\t${mx}\t${nrep}\t${rmed}\t${med}" > "${FRAG}"
measured_tsv_append "${TSV}" "${FRAG}"
