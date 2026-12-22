#!/bin/bash
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: DisCostiC sim workflow for PITRIADLBL (LBL DIVIDE + LBL STREAM).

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
PART1=$(awk -F= '/^part1/ {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)
PART2=$(awk -F= '/^part2/ {gsub(/#.*/,"",$2); gsub(/ /,"",$2); print $2; exit}' config.cfg)

if [ -n "${DISCOSTIC_ECM_SUBDIR:-}" ]; then
    mkdir -p "${ROOT}/nodelevel/configs/${DISCOSTIC_ECM_SUBDIR}"
    PART1_STEM="${DISCOSTIC_ECM_SUBDIR}/${PART1}"
    PART2_STEM="${DISCOSTIC_ECM_SUBDIR}/${PART2}"
    sed -i "s|^part1 *=.*|part1 = ${PART1_STEM}|" config.cfg
    sed -i "s|^part2 *=.*|part2 = ${PART2_STEM}|" config.cfg
    PART1="${PART1_STEM}"
    PART2="${PART2_STEM}"
fi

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
    fi
}
_restore_discostic_repo() {
    local rc=$?
    trap - EXIT INT TERM
    git -C "${ROOT}" checkout -- config.cfg test/P2P.hpp 2>/dev/null || true
    _discostic_cleanup_ecm
    exit "${rc}"
}
trap _restore_discostic_repo EXIT INT TERM

# KERNEL<digits>.cfg only. STREAM*.cfg also matched STREAM.cfg and STREAM_FILE.cfg.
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
for stem in "${PART1}" "${PART2}"; do
    base="$(basename "${stem}")"
    dir="$(dirname "${stem}")"
    if [ "${dir}" = "." ]; then
        _rm_numbered_ecm "${ROOT}/nodelevel/configs" "${base}"
    else
        _rm_numbered_ecm "${ROOT}/nodelevel/configs/${dir}" "${base}"
    fi
done

ln -sfn "${FILENAME}.hpp" "${ROOT}/test/P2P.hpp"
touch "${ROOT}/include/Grid.hpp"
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

_install_lbl_ecm() {
    local stem=$1 src_name=$2
    local src dst cfg_dir cfg_base num
    src="${ROOT}/nodelevel/configs/${src_name}.cfg"
    if [ ! -f "${src}" ]; then
        echo "[ECM pre-gen] ERROR: missing hand ECM ${src}" >&2
        return 1
    fi
    cfg_dir="$(dirname "${stem}")"
    cfg_base="$(basename "${stem}")"
    if [ "${cfg_dir}" = "." ]; then
        dst="${ROOT}/nodelevel/configs/${cfg_base}.cfg"
    else
        mkdir -p "${ROOT}/nodelevel/configs/${cfg_dir}"
        dst="${ROOT}/nodelevel/configs/${cfg_dir}/${cfg_base}.cfg"
    fi
    cp "${src}" "${dst}"
    for num in $(seq 0 "${TC_PROCNUMBERS}"); do
        if [ "${cfg_dir}" = "." ]; then
            cp "${dst}" "${ROOT}/nodelevel/configs/${cfg_base}${num}.cfg"
        else
            cp "${dst}" "${ROOT}/nodelevel/configs/${cfg_dir}/${cfg_base}${num}.cfg"
        fi
    done
    echo "[ECM pre-gen] Installed LBL ${src_name} -> ${dst}"
    cat "${dst}" || true
}

# part1 = DIVIDE (Pi), part2 = STREAM — both LBL hand ECM (PITRIADLBL)
_install_lbl_ecm "${PART1}" "DIVIDE"
_install_lbl_ecm "${PART2}" "STREAM"

source "${TC_ROOT}/shared/scripts/discostic_mpi_env.sh"
discostic_srun | tee "${TC_SIM_OUT}/slurm-discostic-pass1.out"

if [ "$(basename "${PART2}")" != "0" ] && [ "${PART2}" != "0" ]; then
    for stem in "${PART1}" "${PART2}"; do
        cfg_dir="$(dirname "${stem}")"
        cfg_base="$(basename "${stem}")"
        if [ "${cfg_dir}" = "." ]; then
            base_cfg="${ROOT}/nodelevel/configs/${cfg_base}.cfg"
            [ -f "${base_cfg}" ] || continue
            for num in $(seq 0 "${TC_PROCNUMBERS}"); do
                cp "${base_cfg}" "${ROOT}/nodelevel/configs/${cfg_base}${num}.cfg"
            done
        else
            base_cfg="${ROOT}/nodelevel/configs/${cfg_dir}/${cfg_base}.cfg"
            [ -f "${base_cfg}" ] || continue
            for num in $(seq 0 "${TC_PROCNUMBERS}"); do
                cp "${base_cfg}" "${ROOT}/nodelevel/configs/${cfg_dir}/${cfg_base}${num}.cfg"
            done
        fi
    done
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

cfg_dir="$(dirname "${PART1}")"; cfg_base="$(basename "${PART1}")"
if [ "${cfg_dir}" = "." ]; then
    [ -f "${ROOT}/nodelevel/configs/${cfg_base}.cfg" ] && cp "${ROOT}/nodelevel/configs/${cfg_base}.cfg" "${TC_SIM_OUT}/DIVIDE_ecm.cfg" || true
else
    [ -f "${ROOT}/nodelevel/configs/${cfg_dir}/${cfg_base}.cfg" ] && cp "${ROOT}/nodelevel/configs/${cfg_dir}/${cfg_base}.cfg" "${TC_SIM_OUT}/DIVIDE_ecm.cfg" || true
fi
cfg_dir="$(dirname "${PART2}")"; cfg_base="$(basename "${PART2}")"
if [ "${cfg_dir}" = "." ]; then
    [ -f "${ROOT}/nodelevel/configs/${cfg_base}.cfg" ] && cp "${ROOT}/nodelevel/configs/${cfg_base}.cfg" "${TC_SIM_OUT}/STREAM_ecm.cfg" || true
else
    [ -f "${ROOT}/nodelevel/configs/${cfg_dir}/${cfg_base}.cfg" ] && cp "${ROOT}/nodelevel/configs/${cfg_dir}/${cfg_base}.cfg" "${TC_SIM_OUT}/STREAM_ecm.cfg" || true
fi
