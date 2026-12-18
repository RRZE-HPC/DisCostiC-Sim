#!/bin/bash -l
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Stage 2 measured pisolver-triad-bench ICX tpn=1.

#SBATCH --job-name=PS_s2_meas_tpn1
#SBATCH --output=stage2-single-timestep/results/measured/slurm-icx-tpn1.out
#SBATCH --error=stage2-single-timestep/results/measured/slurm-icx-tpn1.err
#SBATCH --partition=multinode
#SBATCH --nodes=36
#SBATCH --ntasks=36
#SBATCH --ntasks-per-node=1
#SBATCH --time=00:10:00
#SBATCH --mem=10G
#SBATCH --export=NONE
#SBATCH --cpu-freq=2400000-2400000:performance
set -euo pipefail
unset SLURM_EXPORT_ENV
REPO_ROOT="${SLURM_SUBMIT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
OUT="${REPO_ROOT}/stage2-single-timestep/results/measured"
CFG="${REPO_ROOT}/shared/pisolver-triad-bench/configs/icx-tpn1-100.cfg"
module load intel/2023.2.1 intelmpi/2021.16.0 2>/dev/null || module load intel/2025.2.0 intelmpi/2021.16.0
source "${REPO_ROOT}/shared/scripts/measured_common.sh"
export MEASURED_CPU_FREQ=2400000-2400000:performance
export MEASURED_CPU_BIND="map_cpu:0"
export MEASURED_SRUN_EXTRA="-N 36 --ntasks-per-node=1"
measured_benchmark_prepare
TSV="${OUT}/stage2-measured-1.tsv"
FRAG="${OUT}/tsv_fragments/job_${SLURM_JOB_ID}.tsv"
tmp="${OUT}/icx-tpn1-1.out"
work_cfg="$(mktemp)"
awk '/^numTimeStep/ { print "numTimeStep = 19"; next } /^warmup_steps/ { print "warmup_steps = 9"; next } { print }' "${CFG}" > "${work_cfg}"
measured_srun_to_file 36 "${work_cfg}" "${tmp}"
read -r wall med mn mx nrep rmed < <(measured_parse_steady_steps "${tmp}")
pi=$(awk '/^piSize/{print $3}' "${CFG}")
arr=$(awk '/^arraySize/{print $3}' "${CFG}")
rm -f "${work_cfg}"
TSV_HEADER=$'config\tpiSize\tarraySize\tntimes\tnprocs\twall_seconds\tmedian_step_s\tcheck\twall_min\twall_max\tn_repeats\twall_rank_median\twall_step_max_median'
echo -e "icx-tpn1-1\t${pi}\t${arr}\t1\t36\t${wall}\t${wall}\tok\t${mn}\t${mx}\t${nrep}\t${rmed}\t${med}" > "${FRAG}"
measured_tsv_append "${TSV}" "${FRAG}"
echo "ICX tpn1 Stage 2 measured done wall=${med}s repeats=${nrep}"
