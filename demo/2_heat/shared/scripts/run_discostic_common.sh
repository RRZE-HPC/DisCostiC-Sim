#!/bin/bash
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Shared DisCostiC simulation job workflow for HEAT_FILE (Kerncraft heat.c).

set -euo pipefail
: "${TC_STAGE_DIR:?TC_STAGE_DIR must be set}"
: "${TC_PROCNUMBERS:?TC_PROCNUMBERS must be set}"
: "${TC_CONFIG_FILE:?TC_CONFIG_FILE must be set}"
: "${TC_SIM_OUT:?TC_SIM_OUT must be set}"

_COMMON_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TC_ROOT="$(cd "${_COMMON_SCRIPT_DIR}/../.." && pwd)"
ROOT="${DISCOSTIC_ROOT:-${DISCOSTIC_EXTENSION_ROOT:-$(cd "${TC_ROOT}/../.." && pwd)}}"
# One lock for the shared DisCostiC tree. A per-demo lock lets two demos
# rewrite config.cfg and the binary at the same time.
LOCKFILE="${ROOT}/.discostic_workspace.lock"
JOB_ID="${SLURM_JOB_ID:-local}"
JOB_CFG="${TC_ROOT}/job_configs/job_${JOB_ID}.cfg"

module load python git cmake likwid intel/2023.2.1 intelmpi/2021.16.0 2>/dev/null \
    || module load python git cmake likwid intel/2025.2.0 intelmpi/2021.16.0
VENV="${ROOT}/.venv-discostic"
# Fritz has no python3-devel, so a venv built from /usr/bin/python3 cannot
# compile pycachesim (Kerncraft dependency: Python.h is missing). The loaded
# python module is miniforge and ships headers. The Intel module sets CC=icx,
# which is the compiler that failed that extension build; use gcc for it.
_venv_has_headers() {
    [ -x "$1" ] && "$1" -c 'import os, sysconfig; p=sysconfig.get_path("include"); raise SystemExit(0 if os.path.isfile(os.path.join(p, "Python.h")) else 1)'
}
if ! _venv_has_headers "${VENV}/bin/python"; then
    if [ -d "$VENV" ]; then
        echo "Recreating ${VENV}: current interpreter has no Python.h"
        rm -rf "$VENV"
    fi
    python3 -c 'import os, sysconfig; p=sysconfig.get_path("include"); raise SystemExit(0 if os.path.isfile(os.path.join(p, "Python.h")) else 1)' \
        || { echo "ERROR: python3 ($(command -v python3)) has no Python.h. Load the python module (miniforge)." >&2; exit 1; }
    python3 -m venv "$VENV"
fi
# shellcheck disable=SC1091
source "$VENV/bin/activate"
python -c "import kerncraft" 2>/dev/null || CC=gcc CXX=g++ python -m pip install --quiet setuptools kerncraft numpy osaca

cd "${ROOT}"
mkdir -p "${TC_ROOT}/job_configs" "${TC_SIM_OUT}"
exec 200>"${LOCKFILE}"
flock -x 200
cp "${TC_CONFIG_FILE}" "${JOB_CFG}"
cp "${JOB_CFG}" config.cfg

FILENAME=$(awk -F= '/^benchmark_kernel/ {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)
_ECM_STEM_FILE="${FILENAME}"
_ECM_STEM_P1=$(awk -F= '/^part1/ {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)
_ECM_STEM_P2=$(awk -F= '/^part2/ {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)
PART2=$(awk -F= '/^part2/ {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)

if [ -n "${DISCOSTIC_ECM_SUBDIR:-}" ]; then
    mkdir -p "${ROOT}/nodelevel/configs/${DISCOSTIC_ECM_SUBDIR}"
    sed -i "s/^benchmark_kernel = .*/benchmark_kernel = ${DISCOSTIC_ECM_SUBDIR}\/${FILENAME}/" config.cfg
    export DISCOSTIC_KERNCRAFT_SCRATCH="${ROOT}/nodelevel/kernels/kerncraft-scratch/${DISCOSTIC_ECM_SUBDIR}"
    mkdir -p "${DISCOSTIC_KERNCRAFT_SCRATCH}"
fi

KERN_DEFAULT="${ROOT}/nodelevel/kernels/.heat.c_kerncraft"
_restore_kerncraft_scratch() {
    if [ -n "${DISCOSTIC_KERNCRAFT_SCRATCH:-}" ] && [ -L "${KERN_DEFAULT}" ]; then
        rm -f "${KERN_DEFAULT}"
        if [ -d "${KERN_DEFAULT}.preserved-shared" ]; then
            mv "${KERN_DEFAULT}.preserved-shared" "${KERN_DEFAULT}"
        fi
    fi
}
_discostic_cleanup_ecm() {
    local stem dir f base
    for stem in "${_ECM_STEM_FILE:-}" "${_ECM_STEM_P1:-}" "${_ECM_STEM_P2:-}"; do
        [ -n "${stem}" ] || continue
        [ "${stem}" = "0" ] && continue
        stem="$(basename "${stem}")"
        for dir in "${ROOT}/nodelevel/configs" ${DISCOSTIC_ECM_SUBDIR:+"${ROOT}/nodelevel/configs/${DISCOSTIC_ECM_SUBDIR}"}; do
            [ -d "${dir}" ] || continue
            shopt -s nullglob
            for f in "${dir}/${stem}"[0-9]*.cfg; do
                base="$(basename "${f}")"
                if [[ "${base}" =~ ^${stem}[0-9]+\.cfg$ ]]; then
                    rm -f "${f}"
                fi
            done
            shopt -u nullglob
        done
    done
    if [ -n "${DISCOSTIC_ECM_SUBDIR:-}" ]; then
        rm -rf "${ROOT}/nodelevel/configs/${DISCOSTIC_ECM_SUBDIR}" 2>/dev/null || true
        rm -rf "${ROOT}/nodelevel/kernels/kerncraft-scratch/${DISCOSTIC_ECM_SUBDIR}" 2>/dev/null || true
    fi
}
_restore_discostic_repo() {
    git -C "${ROOT}" checkout -- config.cfg test/P2P.hpp 2>/dev/null || true
    git -C "${ROOT}" checkout -- nodelevel/configs/HEAT_FILE.cfg 2>/dev/null || true
    _discostic_cleanup_ecm
}
_on_exit() {
    local rc=$?
    trap - EXIT INT TERM
    _restore_kerncraft_scratch
    _restore_discostic_repo
    exit "${rc}"
}
_install_kerncraft_scratch() {
    if [ -z "${DISCOSTIC_KERNCRAFT_SCRATCH:-}" ]; then
        return 0
    fi
    mkdir -p "${DISCOSTIC_KERNCRAFT_SCRATCH}"
    if [ -d "${KERN_DEFAULT}" ] && [ ! -L "${KERN_DEFAULT}" ]; then
        if [ ! -d "${KERN_DEFAULT}.preserved-shared" ]; then
            mv "${KERN_DEFAULT}" "${KERN_DEFAULT}.preserved-shared"
        fi
    fi
    rm -f "${KERN_DEFAULT}"
    ln -sfn "${DISCOSTIC_KERNCRAFT_SCRATCH}" "${KERN_DEFAULT}"
}
trap _on_exit EXIT INT TERM
_install_kerncraft_scratch

# KERNEL<digits>.cfg only. A stem glob also matched the hand KERNEL.cfg.
_rm_numbered_ecm() {
    local dir="$1" stem="$2" f base
    [ -n "${stem}" ] || return 0
    [ -d "${dir}" ] || return 0
    shopt -s nullglob
    for f in "${dir}/${stem}"[0-9]*.cfg; do
        base="$(basename "${f}")"
        if [[ "${base}" =~ ^${stem}[0-9]+\.cfg$ ]]; then
            rm -f "${f}"
        fi
    done
    shopt -u nullglob
}
_rm_numbered_ecm "${ROOT}/nodelevel/configs" "${FILENAME}"
if [ -n "${DISCOSTIC_ECM_SUBDIR:-}" ]; then
    _rm_numbered_ecm "${ROOT}/nodelevel/configs/${DISCOSTIC_ECM_SUBDIR}" "${FILENAME}"
fi
BASE_ECM_CFG="${ROOT}/nodelevel/configs/${FILENAME}.cfg"
if [ -n "${DISCOSTIC_ECM_SUBDIR:-}" ]; then
    BASE_ECM_CFG="${ROOT}/nodelevel/configs/${DISCOSTIC_ECM_SUBDIR}/${FILENAME}.cfg"
fi

ln -sfn "${FILENAME}.hpp" "${ROOT}/test/P2P.hpp"
touch "${ROOT}/include/Grid.hpp"
# Always rebuild after linking HEAT_FILE.hpp. Reusing a STREAM-built binary
# yields zero COMP / wrong sends.
[ ! -d "${ROOT}/build" ] && cmake -S "${ROOT}" -B "${ROOT}/build"
make -C "${ROOT}/build" discostic
if [ ! -x "${ROOT}/discostic" ] && [ -x "${ROOT}/build/discostic" ]; then
    cp "${ROOT}/build/discostic" "${ROOT}/discostic"
fi
if [ ! -x "${ROOT}/discostic" ]; then
    echo "ERROR: discostic binary missing after build" >&2
    exit 1
fi
P2P_LINK=$(readlink "${ROOT}/test/P2P.hpp" || true)
echo "discostic kernel: test/P2P.hpp -> ${P2P_LINK} (expected ${FILENAME}.hpp)"
if [ "${P2P_LINK}" != "${FILENAME}.hpp" ]; then
    echo "ERROR: discostic was not built with ${FILENAME}.hpp" >&2
    exit 1
fi

_pre_generate_ecm_cfg() {
    local arch pmodel cpred compiler_flags_raw
    local nproc_cfg tpn dim_x_cfg dim_y_cfg dim_y_local ECM_core cores_per_socket socket_scale

    arch=$(awk -F= '/^micro_architecture/ {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)
    pmodel=$(awk -F= '/^pmodel/ {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)
    cpred=$(awk -F= '/^cache_predictor/ {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)
    compiler_flags_raw=$(awk '/^compiler_flags/ {sub(/^compiler_flags *=[ \t]*/,""); gsub(/#.*/,""); gsub(/[[:space:]]+$/,""); print; exit}' config.cfg)
    nproc_cfg=$(awk -F= '/^number_of_processes/ {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)
    tpn=$(awk -F= '/^task_per_node/ {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)
    dim_x_cfg=$(awk -F= '/^dim_x / {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)
    dim_y_cfg=$(awk -F= '/^dim_y / {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)

    cores_per_socket=$(grep -m1 "^cores per socket" "${ROOT}/nodelevel/machine-files/${arch}.yml" 2>/dev/null | awk '{print $NF}')
    [ -z "${cores_per_socket}" ] && cores_per_socket="${tpn}"

    # Match test/HEAT_FILE.hpp: dim_y_local = dim_y / primary_processes, then
    # if tpn != 1 multiply by min(tpn, cores_per_socket).
    dim_y_local=$(( dim_y_cfg / nproc_cfg ))
    ECM_core=1
    if [ "${tpn}" -ne 1 ]; then
        if [ "${tpn}" -lt "${cores_per_socket}" ]; then
            socket_scale="${tpn}"
        else
            socket_scale="${cores_per_socket}"
        fi
        dim_y_local=$(( dim_y_local * socket_scale ))
        ECM_core="${socket_scale}"
    fi

    if [ -n "${DISCOSTIC_KERNCRAFT_SCRATCH:-}" ] && [ -d "${KERN_DEFAULT}.preserved-shared" ]; then
        cp -rp "${KERN_DEFAULT}.preserved-shared/." "${DISCOSTIC_KERNCRAFT_SCRATCH}/"
        find "${DISCOSTIC_KERNCRAFT_SCRATCH}" -maxdepth 5 -name "OSACA" -type d -exec rm -rf {} + 2>/dev/null || true
        echo "[ECM pre-gen] Seeded Kerncraft scratch from shared cache (kernel-marked.s kept; OSACA pickle regenerated fresh)"
    fi

    echo "[ECM pre-gen] arch=${arch} ECM_core=${ECM_core} dim_x=${dim_x_cfg} dim_y=${dim_y_local} -> ${BASE_ECM_CFG}"
    python3 ./kerncraftintegration/diskern.py \
        -m"./nodelevel/machine-files/${arch}.yml" \
        -c"${ECM_core}" \
        -o"${BASE_ECM_CFG}" \
        -extras"${ECM_core}+0" \
        -systemNo0 \
        -p"${pmodel}" \
        -P"${cpred}" \
        --compiler-flags="${compiler_flags_raw}" \
        -D dim_x "${dim_x_cfg}" \
        -D dim_y "${dim_y_local}" \
        -D s 1 \
        nodelevel/kernels/heat.c 2>&1 || true

    if [ ! -f "${BASE_ECM_CFG}" ]; then
        echo "[ECM pre-gen] ERROR: diskern.py did not write ${BASE_ECM_CFG}" >&2
        return 1
    fi

    local max_rank="${TC_PROCNUMBERS}"
    for num in $(seq 0 "${max_rank}"); do
        cp "${BASE_ECM_CFG}" "${ROOT}/nodelevel/configs/${DISCOSTIC_ECM_SUBDIR:-}${DISCOSTIC_ECM_SUBDIR:+/}${FILENAME}${num}.cfg"
    done
    echo "[ECM pre-gen] Wrote $(( max_rank + 1 )) per-rank cfg files"
    echo "[ECM pre-gen] Base cfg content:"
    cat "${BASE_ECM_CFG}" || true
}
_pre_generate_ecm_cfg

source "${TC_ROOT}/shared/scripts/discostic_mpi_env.sh"
discostic_srun | tee "${TC_SIM_OUT}/slurm-discostic-pass1.out"
echo "[POST-PASS1] Rank 0 cfg content:"
cat "${ROOT}/nodelevel/configs/${DISCOSTIC_ECM_SUBDIR:-}${DISCOSTIC_ECM_SUBDIR:+/}${FILENAME}0.cfg" 2>/dev/null \
    || echo "[POST-PASS1] Rank 0 cfg missing"

if [ "${PART2}" != "0" ]; then
    _rm_numbered_ecm "${ROOT}/nodelevel/configs" "${FILENAME}"
    if [ -n "${DISCOSTIC_ECM_SUBDIR:-}" ]; then
        _rm_numbered_ecm "${ROOT}/nodelevel/configs/${DISCOSTIC_ECM_SUBDIR}" "${FILENAME}"
    fi
    if [ -f "${BASE_ECM_CFG}" ]; then
        for num in $(seq 0 "${TC_PROCNUMBERS}"); do
            cp "${BASE_ECM_CFG}" "${ROOT}/nodelevel/configs/${DISCOSTIC_ECM_SUBDIR:-}${DISCOSTIC_ECM_SUBDIR:+/}${FILENAME}${num}.cfg"
        done
    fi
    discostic_srun | tee "${TC_SIM_OUT}/slurm-discostic-pass2.out"
fi

CSV=$(awk -F= '/^filename/ {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)
DMS=$(awk -F= '/^chromevizfilename/ {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)
[ -n "${CSV}" ] && [ -f "${ROOT}/${CSV}" ] && mv "${ROOT}/${CSV}" "${TC_SIM_OUT}/"
produced_dms=0
produced_avt=0
if [ -n "${DMS}" ] && [ -f "${ROOT}/${DMS}.dms" ]; then
    mv "${ROOT}/${DMS}.dms" "${TC_SIM_OUT}/"
    produced_dms=1
fi
if [ -n "${DMS}" ] && [ -f "${ROOT}/${DMS}.avt" ]; then
    mv "${ROOT}/${DMS}.avt" "${TC_SIM_OUT}/"
    produced_avt=1
fi

# Stage 4 keeps the event files. Other stages drop only the files this run
# just produced, after the pass-2 log is present. DISCOSTIC_KEEP_DMS and
# DISCOSTIC_KEEP_STF come from sbatch --export. A failed run deletes nothing.
keep_dms=0
keep_stf=0
case "${TC_STAGE_DIR}" in
    *stage4-idlewave) keep_dms=1; keep_stf=1 ;;
esac
[ "${DISCOSTIC_KEEP_DMS:-0}" = 1 ] && keep_dms=1
[ "${DISCOSTIC_KEEP_STF:-0}" = 1 ] && keep_stf=1

sim_ok=1
if [ "${PART2}" != "0" ]; then
    if [ ! -s "${TC_SIM_OUT}/slurm-discostic-pass2.out" ]; then
        echo "Event files: pass-2 log missing; deleting nothing" >&2
        sim_ok=0
    fi
fi

stf_failed=0
if [ "${sim_ok}" = 1 ] && [ "${keep_stf}" = 1 ] && [ -n "${DMS}" ]; then
    if [ ! -f "${TC_SIM_OUT}/${DMS}.avt" ]; then
        echo "ERROR: missing ${TC_SIM_OUT}/${DMS}.avt (chromevizfilename=${DMS})" >&2
        stf_failed=1
    else
        echo "===== ITAC STF conversion (${DMS}.avt → ${DMS}.single.stf) ====="
        _stf_cmd=(bash "${ROOT}/visualization/convert_itac_stf.sh"
            "${TC_SIM_OUT}/${DMS}.avt"
            "${TC_SIM_OUT}/${DMS}.single.stf")
        case "${TC_STAGE_DIR}" in
            *stage5-scaling*) _stf_cmd=(timeout 180 "${_stf_cmd[@]}") ;;
        esac
        if "${_stf_cmd[@]}" && [ -f "${TC_SIM_OUT}/${DMS}.single.stf" ]; then
            echo "STF ready: ${TC_SIM_OUT}/${DMS}.single.stf"
        else
            case "${TC_STAGE_DIR}" in
                *stage5-scaling*)
                    echo "WARNING: STF conversion failed; keeping ${DMS}.avt (sim results are valid)" >&2
                    ;;
                *)
                    echo "ERROR: STF conversion finished but ${DMS}.single.stf missing" >&2
                    stf_failed=1
                    ;;
            esac
        fi
    fi
fi

if [ "${sim_ok}" = 0 ] || [ "${stf_failed}" = 1 ]; then
    echo "Event files: run did not finish cleanly; deleting nothing" >&2
    [ "${stf_failed}" = 1 ] && exit 1
elif [ "${keep_dms}" = 1 ] && [ "${keep_stf}" = 1 ]; then
    echo "Event files: keep ${DMS}.dms, ${DMS}.avt and ${DMS}.single.stf"
else
    if [ "${keep_dms}" = 0 ] && [ "${produced_dms}" = 1 ]; then
        rm -f "${TC_SIM_OUT}/${DMS}.dms"
        echo "Event files: deleted ${TC_SIM_OUT}/${DMS}.dms"
    fi
    if [ "${keep_stf}" = 0 ] && [ "${produced_avt}" = 1 ]; then
        rm -f "${TC_SIM_OUT}/${DMS}.avt"
        echo "Event files: deleted ${TC_SIM_OUT}/${DMS}.avt; STF conversion skipped"
    fi
fi

[ -f "${BASE_ECM_CFG}" ] && cp "${BASE_ECM_CFG}" "${TC_SIM_OUT}/HEAT_FILE_ecm.cfg" || true
