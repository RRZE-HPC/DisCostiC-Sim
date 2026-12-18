#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Stage 2 measured pisolver-triad-bench on ICX socket.

#SBATCH --job-name=PS_s2_meas_icx
#SBATCH --output=stage2-single-timestep/results/measured/slurm-icx.out
#SBATCH --error=stage2-single-timestep/results/measured/slurm-icx.err
#SBATCH --partition=singlenode
#SBATCH --nodes=1
#SBATCH --ntasks=36
#SBATCH --exclusive
#SBATCH --time=00:10:00
#SBATCH --mem=60G
#SBATCH --export=NONE
#SBATCH --cpu-freq=2400000-2400000:performance
set -euo pipefail
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
OUT="${REPO_ROOT}/stage2-single-timestep/results/measured"
CFG="${REPO_ROOT}/shared/pisolver-triad-bench/configs/icx-socket-100.cfg"
module load intel/2023.2.1 intelmpi/2021.16.0 2>/dev/null || module load intel/2025.2.0 intelmpi/2021.16.0
source "${REPO_ROOT}/shared/scripts/measured_common.sh"
export MEASURED_CPU_FREQ=2400000-2400000:performance
export MEASURED_CPU_BIND="map_cpu:$(seq -s, 0 35)"
measured_benchmark_prepare
TSV="${OUT}/stage2-measured-1.tsv"
FRAG="${OUT}/tsv_fragments/job_${SLURM_JOB_ID}.tsv"
tmp="${OUT}/icx-socket-1.out"
# warmup_steps <= 9 is 10 untimed steps. timeStep <= 19 is 20 scored steps.
work_cfg="$(mktemp)"
awk '/^numTimeStep/ { print "numTimeStep = 19"; next } /^warmup_steps/ { print "warmup_steps = 9"; next } { print }' "${CFG}" > "${work_cfg}"
measured_srun_to_file 36 "${work_cfg}" "${tmp}"
read -r wall med mn mx nrep rmed < <(measured_parse_steady_steps "${tmp}")
pi=$(awk '/^piSize/{print $3}' "${CFG}")
arr=$(awk '/^arraySize/{print $3}' "${CFG}")
rm -f "${work_cfg}"
TSV_HEADER=$'config\tpiSize\tarraySize\tntimes\tnprocs\twall_seconds\tmedian_step_s\tcheck\twall_min\twall_max\tn_repeats\twall_rank_median\twall_step_max_median'
echo -e "icx-socket-1\t${pi}\t${arr}\t1\t36\t${wall}\t${wall}\tok\t${mn}\t${mx}\t${nrep}\t${rmed}\t${med}" > "${FRAG}"
measured_tsv_append "${TSV}" "${FRAG}"
echo "ICX socket Stage 2 measured done wall=${med}s repeats=${nrep}"
