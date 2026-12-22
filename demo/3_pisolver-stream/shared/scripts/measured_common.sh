#!/bin/bash
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Helpers for measured runs of pisolver-triad-bench.

set -euo pipefail

: "${OUT:?OUT must be set}"

_MEASURED_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_MEASURED_REPO_ROOT="$(cd "${_MEASURED_SCRIPT_DIR}/../.." && pwd)"
BENCH_DIR="${_MEASURED_REPO_ROOT}/shared/pisolver-triad-bench"
TSV_LOCK="${OUT}/.tsv.lock"
mkdir -p "${OUT}/tsv_fragments"
TSV_HEADER=$'config\tpiSize\tarraySize\tntimes\tnprocs\twall_seconds\tmedian_step_s\tcheck'

measured_benchmark_prepare() {
    "${_MEASURED_REPO_ROOT}/shared/scripts/build_benchmark.sh"
    local bin="${BENCH_DIR}/bin/plain-mpi"
    if [ ! -x "${bin}" ]; then
        echo "ERROR: benchmark binary missing: ${bin}" >&2
        return 1
    fi
    export MEASURED_BENCH_BIN="${bin}"
    export MEASURED_BENCH_DIR="${BENCH_DIR}"
}

# Parse triad-bench CSV stdout:
#   Rank,NITER,TimePerReps,Performance                  (legacy)
#   Rank,NITER,TriadTime,PiTime,TimePerReps,Performance (kernel split)
# Wall matches DisCostiC max rank completion: max over ranks of sum(TimePerReps).
# Do not sum per-step maxima — that stacks MPI waits from different ranks that
# overlap in wall clock when there is no barrier between timesteps.
measured_parse_wall_seconds() {
    local logfile=$1
    python3 - "$logfile" <<'PY'
import re, sys, statistics
from collections import defaultdict
path = sys.argv[1]
by_rank = defaultdict(list)
with open(path, errors="replace") as f:
    for line in f:
        s = line.strip()
        m6 = re.match(r"^(\d+),(\d+),([0-9.eE+-]+),([0-9.eE+-]+),([0-9.eE+-]+),", s)
        m4 = re.match(r"^(\d+),(\d+),([0-9.eE+-]+),", s)
        if m6:
            by_rank[int(m6.group(1))].append((int(m6.group(2)), float(m6.group(5))))
        elif m4:
            by_rank[int(m4.group(1))].append((int(m4.group(2)), float(m4.group(3))))
if not by_rank:
    sys.stderr.write("ERROR: no timing rows in %s\n" % path)
    sys.exit(1)
rank_sums = {r: sum(w for _, w in recs) for r, recs in by_rank.items()}
slow = max(rank_sums, key=rank_sums.get)
steps = [w for _, w in sorted(by_rank[slow])]
print("%.6f %.6f %d" % (rank_sums[slow], statistics.median(steps), len(steps)))
PY
}

# Args: ntasks config_file outfile
# Runs binary with config copied beside it (bench reads ./config.cfg)
measured_srun_to_file() {
    local ntasks=$1 cfg=$2 out=$3
    local bin="${MEASURED_BENCH_BIN}"
    local work
    work="$(mktemp -d "${OUT}/run.XXXXXX")"
    cp "${cfg}" "${work}/config.cfg"
    cp "${bin}" "${work}/plain-mpi"
    mkdir -p "$(dirname "${out}")"
    set +o pipefail
    (
        cd "${work}"
        # shellcheck disable=SC2086
        srun \
            ${MEASURED_CPU_FREQ:+--cpu-freq="${MEASURED_CPU_FREQ}"} \
            ${MEASURED_CPU_BIND:+--cpu-bind="${MEASURED_CPU_BIND}"} \
            ${MEASURED_SRUN_EXTRA:-} \
            -n "${ntasks}" \
            ./plain-mpi
    ) 2>&1 | tee "${out}"
    local rc=${PIPESTATUS[0]}
    set -o pipefail
    rm -rf "${work}"
    if [ "${rc}" -ne 0 ]; then
        echo "ERROR: srun failed (exit ${rc})" >&2
        return "${rc}"
    fi
    if ! grep -qE '^[0-9]+,[0-9]+,' "${out}"; then
        echo "ERROR: missing timing CSV rows in ${out}" >&2
        return 1
    fi
}

# Per-timestep CSV. Warm-up is untimed and is not in the CSV.
# No per-step barrier: wall is the slowest rank's mean step.
# Prints: slowest_rank_mean  median_of_max  min  max  n  median_of_per_step_median
measured_parse_steady_steps() {
    local logfile=$1
    python3 - "$logfile" <<'PY'
import re, sys, statistics
from collections import defaultdict
path = sys.argv[1]
by_step = defaultdict(list)
by_rank = defaultdict(list)
with open(path, errors="replace") as f:
    for line in f:
        s = line.strip()
        m6 = re.match(r"^(\d+),(\d+),([0-9.eE+-]+),([0-9.eE+-]+),([0-9.eE+-]+),", s)
        m4 = re.match(r"^(\d+),(\d+),([0-9.eE+-]+),", s)
        if m6:
            rank, step, t = int(m6.group(1)), int(m6.group(2)), float(m6.group(5))
        elif m4:
            rank, step, t = int(m4.group(1)), int(m4.group(2)), float(m4.group(3))
        else:
            continue
        by_step[step].append(t)
        by_rank[rank].append((step, t))
if not by_step:
    sys.stderr.write("ERROR: no timesteps in %s\n" % path)
    sys.exit(1)
steps = sorted(by_step)
scored = [max(by_step[i]) for i in steps]
rank_med = [statistics.median(by_step[i]) for i in steps]
# Slowest rank's mean: max over ranks of (sum of that rank's scored steps) / n.
# The step timer includes that step's compute and MPI; only the printf sits between steps.
rank_mean = []
for recs in by_rank.values():
    got = {s: t for s, t in recs if s in by_step}
    if len(got) != len(steps):
        continue
    rank_mean.append(sum(got[s] for s in steps) / len(steps))
if not rank_mean:
    sys.stderr.write("ERROR: no complete rank in %s\n" % path)
    sys.exit(1)
print("%.6f %.6f %.6f %.6f %d %.6f" % (
    max(rank_mean), statistics.median(scored),
    min(scored), max(scored), len(scored), statistics.median(rank_med)))
PY
}

measured_tsv_append() {
    local tsv=$1 frag=$2
    exec 9>"${TSV_LOCK}"
    flock -x 9
    if [ ! -f "${tsv}" ]; then
        echo -e "${TSV_HEADER}" > "${tsv}"
    fi
    cat "${frag}" >> "${tsv}"
}

measured_load_itac() {
    module load intel-itac/2022.4.0 2>/dev/null \
        || module load intel-itac 2>/dev/null \
        || module load itac 2>/dev/null \
        || true
}

measured_find_libvt() {
    local cand
    for cand in \
        "${VT_ROOT:+${VT_ROOT}/slib/libVT.so}" \
        "${VT_ROOT:+${VT_ROOT}/lib/libVT.so}" \
        "${VT_ROOT:+${VT_ROOT}/lib/intel64/libVT.so}" \
        "${VT_LIB:+${VT_LIB}/libVT.so}"; do
        if [ -n "${cand}" ] && [ -f "${cand}" ]; then
            echo "${cand}"
            return 0
        fi
    done
    return 1
}

_measured_harvest_stf() {
    local prefix=$1 stf_stem=$2
    local bin_stem=$3
    shift 3
    local dir stf dest
    dest="${prefix}/${stf_stem}.single.stf"
    local newest="" newest_m=0 m
    for dir in "${prefix}" "$@"; do
        [ -n "${dir}" ] && [ -d "${dir}" ] || continue
        for stf in \
            "${dir}/${stf_stem}" \
            "${dir}/${stf_stem}.stf" \
            "${dir}/${stf_stem}.single.stf" \
            "${dir}/${bin_stem}" \
            "${dir}/${bin_stem}.stf" \
            "${dir}/${bin_stem}.single.stf"; do
            if [ -f "${stf}" ] && [ "$(wc -c < "${stf}" | tr -d ' ')" -ge 50 ]; then
                m=$(stat -c '%Y' "${stf}")
                if [ -z "${newest}" ] || [ "${m}" -gt "${newest_m}" ]; then
                    newest="${stf}"
                    newest_m="${m}"
                fi
            fi
        done
    done
    if [ -n "${newest}" ]; then
        if [ "${newest}" != "${dest}" ]; then
            cp -f "${newest}" "${dest}"
        fi
        echo "STF ready: ${dest}"
        return 0
    fi
    return 1
}

# Args: ntasks config_file outfile stf_stem
# Writes Intel Trace Collector STF next to logfile. Does NOT append the scoring TSV.
measured_srun_traced() {
    local ntasks=$1 cfg=$2 out=$3 stf_stem=$4
    local bin="${MEASURED_BENCH_BIN}"
    local prefix libvt work
    mkdir -p "$(dirname "${out}")"
    prefix="$(cd "$(dirname "${out}")" && pwd)"
    measured_load_itac
    export VT_LOGFILE_PREFIX="${prefix}"
    export VT_LOGFILE_NAME="${stf_stem}"
    export VT_LOGFILE_FORMAT=SINGLESTF
    export VT_FLUSH_PREFIX="${prefix}"
    echo "ITAC: VT_LOGFILE_PREFIX=${prefix} VT_LOGFILE_NAME=${stf_stem} VT_ROOT=${VT_ROOT:-unset}"
    work="$(mktemp -d "${OUT}/run.XXXXXX")"
    cp "${cfg}" "${work}/config.cfg"
    cp "${bin}" "${work}/plain-mpi"
    set +o pipefail
    libvt="$(measured_find_libvt || true)"
    if [ -n "${libvt}" ]; then
        echo "ITAC: LD_PRELOAD=${libvt}"
        (
            cd "${work}"
            # shellcheck disable=SC2086
            LD_PRELOAD="${libvt}${LD_PRELOAD:+:${LD_PRELOAD}}" srun \
                ${MEASURED_CPU_FREQ:+--cpu-freq="${MEASURED_CPU_FREQ}"} \
                ${MEASURED_CPU_BIND:+--cpu-bind="${MEASURED_CPU_BIND}"} \
                ${MEASURED_SRUN_EXTRA:-} \
                -n "${ntasks}" \
                ./plain-mpi
        ) 2>&1 | tee "${out}"
    elif command -v mpirun >/dev/null 2>&1; then
        echo "ITAC: mpirun -trace (libVT.so not found under VT_ROOT)"
        (
            cd "${work}"
            mpirun -trace -n "${ntasks}" ./plain-mpi
        ) 2>&1 | tee "${out}"
    else
        echo "ERROR: Intel Trace Collector not found (module load intel-itac / itac)" >&2
        set -o pipefail
        rm -rf "${work}"
        return 1
    fi
    local rc=${PIPESTATUS[0]}
    set -o pipefail
    if [ "${rc}" -ne 0 ]; then
        echo "ERROR: traced run failed (exit ${rc})" >&2
        rm -rf "${work}"
        return "${rc}"
    fi
    if _measured_harvest_stf "${prefix}" "${stf_stem}" "plain-mpi" "${work}" "${MEASURED_BENCH_DIR:-}"; then
        rm -rf "${work}"
        return 0
    fi
    echo "ERROR: ITAC did not write an STF under ${prefix} (stem=${stf_stem})" >&2
    ls -la "${prefix}" >&2 || true
    ls -la "${work}" >&2 || true
    rm -rf "${work}"
    return 1
}
