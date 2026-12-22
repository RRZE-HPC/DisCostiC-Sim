#!/bin/bash
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Shared helpers for measured Intel MPI Benchmarks (IMB-MPI1) collective jobs.

set -euo pipefail

_IMB_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_IMB_REPO_ROOT="$(cd "${_IMB_SCRIPT_DIR}/../.." && pwd)"
SIZES_FILE="${_IMB_REPO_ROOT}/shared/sizes.txt"

find_imb_mpi1() {
    local cand
    for cand in \
        "${I_MPI_ROOT:+${I_MPI_ROOT}/bin/IMB-MPI1}" \
        "${I_MPI_ROOT:+${I_MPI_ROOT}/linux/bin/IMB-MPI1}" \
        "${I_MPI_ROOT:+${I_MPI_ROOT}/intel64/bin/IMB-MPI1}" \
        "${I_MPI_ROOT:+${I_MPI_ROOT}/bin/intel64/IMB-MPI1}"; do
        if [ -n "${cand}" ] && [ -x "${cand}" ]; then
            echo "${cand}"
            return 0
        fi
    done
    if command -v IMB-MPI1 >/dev/null 2>&1; then
        command -v IMB-MPI1
        return 0
    fi
    echo "ERROR: IMB-MPI1 not found (I_MPI_ROOT=${I_MPI_ROOT:-unset}). Load intelmpi/2021.10.0 and retry." >&2
    return 1
}

# Pinning and MPI environment for this demo, plus the algorithm ID for this case.
imb_demo_env() {
    export I_MPI_PIN_PROCESSOR_LIST=0-71
    export I_MPI_PIN=1
    export I_MPI_PIN_DOMAIN=core
    export I_MPI_DEBUG=5
    export I_MPI_PMI_LIBRARY=/usr/lib64/libpmi2.so
    export I_MPI_HYDRA_BOOTSTRAP=slurm
}

imb_clear_adjust() {
    unset I_MPI_ADJUST_BCAST I_MPI_ADJUST_REDUCE I_MPI_ADJUST_ALLREDUCE \
        I_MPI_ADJUST_GATHER I_MPI_ADJUST_SCATTER I_MPI_ADJUST_ALLGATHER \
        I_MPI_ADJUST_ALLTOALL I_MPI_ADJUST_BARRIER || true
}

imb_log_modules() {
    echo "===== module versions (measured) ====="
    echo "intel: intel/2023.2.1"
    echo "intelmpi: intelmpi/2021.10.0"
    echo "I_MPI_ROOT=${I_MPI_ROOT:-unset}"
    if command -v icx >/dev/null 2>&1; then
        icx --version | head -1
    fi
    if command -v mpivars >/dev/null 2>&1; then
        true
    fi
    strings "$(find_imb_mpi1)" 2>/dev/null | grep -m1 "Intel(R) MPI Benchmarks" || true
    echo "I_MPI_PIN=${I_MPI_PIN:-} I_MPI_PIN_DOMAIN=${I_MPI_PIN_DOMAIN:-} I_MPI_PIN_PROCESSOR_LIST=${I_MPI_PIN_PROCESSOR_LIST:-}"
    echo "I_MPI_DEBUG=${I_MPI_DEBUG:-} I_MPI_PMI_LIBRARY=${I_MPI_PMI_LIBRARY:-} I_MPI_HYDRA_BOOTSTRAP=${I_MPI_HYDRA_BOOTSTRAP:-}"
    echo "I_MPI_ADJUST_BCAST=${I_MPI_ADJUST_BCAST:-} I_MPI_ADJUST_REDUCE=${I_MPI_ADJUST_REDUCE:-} I_MPI_ADJUST_ALLREDUCE=${I_MPI_ADJUST_ALLREDUCE:-}"
    echo "IMB_ROOT_SHIFT=${IMB_ROOT_SHIFT:-on} IMB_REPEAT=${IMB_REPEAT:-}"
    module list 2>&1 || true
    echo "======================================"
}

# Args: ntasks imb_op logfile
# Env: I_MPI_ADJUST_<OP>=<id> must already be set.
imb_srun_to_file() {
    local ntasks=$1 imb_op=$2 out=$3
    local imb root_shift="${IMB_ROOT_SHIFT:-on}"
    imb="$(find_imb_mpi1)"
    mkdir -p "$(dirname "${out}")"
    if [ ! -f "${SIZES_FILE}" ]; then
        echo "ERROR: missing message-size list ${SIZES_FILE}" >&2
        return 1
    fi
    imb_demo_env
    imb_log_modules
    echo "IMB: binary=${imb} op=${imb_op} sizes=${SIZES_FILE} root_shift=${root_shift} repeat=${IMB_REPEAT:-}"
    echo "IMB: I_MPI_ADJUST_BCAST=${I_MPI_ADJUST_BCAST:-} I_MPI_ADJUST_REDUCE=${I_MPI_ADJUST_REDUCE:-} I_MPI_ADJUST_ALLREDUCE=${I_MPI_ADJUST_ALLREDUCE:-}"
    set +o pipefail
    # cpu-freq is passed to srun; #SBATCH --cpu-freq has no effect.
    # shellcheck disable=SC2086
    srun \
        ${MEASURED_CPU_FREQ:+--cpu-freq="${MEASURED_CPU_FREQ}"} \
        ${MEASURED_CPU_BIND:+--cpu-bind="${MEASURED_CPU_BIND}"} \
        ${MEASURED_SRUN_EXTRA:-} \
        -n "${ntasks}" \
        "${imb}" \
        -npmin "${ntasks}" \
        -iter 10000 \
        -iter_policy dynamic \
        -warm_up on \
        -msglen "${SIZES_FILE}" \
        -root_shift "${root_shift}" \
        "${imb_op}" 2>&1 | tee "${out}"
    local rc=${PIPESTATUS[0]}
    set -o pipefail
    if [ "${rc}" -ne 0 ]; then
        echo "ERROR: IMB srun failed (exit ${rc}) for ${imb_op}" >&2
        return "${rc}"
    fi
    if ! grep -Eq '#bytes|t_min' "${out}"; then
        echo "ERROR: IMB output missing t_min table in ${out}" >&2
        return 1
    fi
    if ! grep -Eq 'I_MPI_PIN|pinning|Pinning' "${out}"; then
        echo "WARNING: I_MPI_DEBUG pinning lines not found in ${out}" >&2
    fi
}
