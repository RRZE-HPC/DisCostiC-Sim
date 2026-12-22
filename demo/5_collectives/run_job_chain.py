#!/usr/bin/env python3
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Submit collectives-demo SLURM jobs sequentially; advance on COMPLETED and halt on failure.
#          --slurm-deps submits the same order at once with afterok dependencies, then exits.
#          Do not invoke this chain until the user asks to run jobs.

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
import time
from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

TC = Path(__file__).resolve().parent
ROOT = Path(os.environ.get("DISCOSTIC_ROOT") or os.environ.get("DISCOSTIC_EXTENSION_ROOT") or str(TC.parent.parent))  # DisCostiC-Sim/
if str(TC.parent) not in sys.path:
    sys.path.insert(0, str(TC.parent))
import job_chain_slurm  # noqa: E402

ACTIVE_STATES = frozenset(
    {
        "PENDING",
        "RUNNING",
        "CONFIGURING",
        "COMPLETING",
        "SUSPENDED",
        "REQUEUED",
        "PREEMPTED",
        "SPECIAL_EXIT",
    }
)
SUCCESS_STATES = frozenset({"COMPLETED"})


@dataclass(frozen=True)
class Step:
    label: str
    script: Path | None = None
    command: str | None = None
    nodes: int = 0
    ntasks: int = 0
    mem_gb: int = 0
    time_h: float = 0.0


ALGOS = ("bcast-binomial", "bcast-ring", "reduce-binomial", "allreduce-recdbl")


def _steps() -> list[Step]:
    steps: list[Step] = []
    for algo in ALGOS:
        for repeat in range(1, 6):
            steps.append(
                Step(
                    f"S1 measured {algo} run{repeat}",
                    TC / f"stage1-collective-cost/jobs/measured/{algo}-run{repeat}.sh",
                    nodes=1,
                    ntasks=72,
                    mem_gb=130,
                    time_h=0.17,
                )
            )
        steps.append(
            Step(
                f"S1 sim {algo}-tpn36",
                TC / f"stage1-collective-cost/jobs/simulated/{algo}-tpn36.sh",
                nodes=2,
                ntasks=73,
                mem_gb=130,
                time_h=0.17,
            )
        )
        steps.append(
            Step(
                f"S1 sim {algo}-tpn72",
                TC / f"stage1-collective-cost/jobs/simulated/{algo}-tpn72.sh",
                nodes=1,
                ntasks=72,
                mem_gb=130,
                time_h=0.17,
            )
        )
    return steps


STEPS: list[Step] = _steps()


def _pass2_ok(sim_dir: Path) -> bool:
    pass2 = sim_dir / "slurm-discostic-pass2.out"
    if not pass2.is_file() or pass2.stat().st_size < 50:
        return False
    text = pass2.read_text(errors="replace")
    if "Traceback" in text or "Exiting from Simulation" in text:
        return False
    return "Collective Performance Analysis (Multiple Sizes):" in text


def _imb_run_ok(algo: str, repeat: int) -> bool:
    out = TC / f"stage1-collective-cost/results/measured/{algo}/imb-run{repeat}.out"
    log = TC / f"stage1-collective-cost/results/measured/{algo}/slurm-run{repeat}.out"
    if not out.is_file() or out.stat().st_size < 50:
        return False
    text = out.read_text(errors="replace")
    if "#bytes" not in text and "t_min" not in text:
        return False
    log_text = ""
    if log.is_file():
        log_text = log.read_text(errors="replace")
    combined = text + "\n" + log_text
    if "I_MPI_DEBUG" not in combined and "MPI startup" not in combined:
        return False
    return True


def _sim_ok(case: str) -> bool:
    return _pass2_ok(TC / f"stage1-collective-cost/results/simulated/{case}")


def _verify_map() -> dict[str, Callable[[], bool]]:
    checks: dict[str, Callable[[], bool]] = {}
    for algo in ALGOS:
        for repeat in range(1, 6):
            checks[f"S1 measured {algo} run{repeat}"] = (
                lambda a=algo, r=repeat: _imb_run_ok(a, r)
            )
        checks[f"S1 sim {algo}-tpn36"] = lambda c=f"{algo}-tpn36": _sim_ok(c)
        checks[f"S1 sim {algo}-tpn72"] = lambda c=f"{algo}-tpn72": _sim_ok(c)
    return checks


VERIFY: dict[str, Callable[[], bool]] = _verify_map()


def step_verified(step: Step) -> bool:
    check = VERIFY.get(step.label)
    return check() if check else False


CHECKSUM_FILE = TC / "chain-logs" / "discostic.sha256"


def discostic_checksum() -> str:
    binary = ROOT / "discostic"
    if not binary.is_file():
        raise RuntimeError(
            f"{binary} is missing. Build it before running this demo:\n"
            "  module load intel/2023.2.1 intelmpi/2021.16.0 cmake\n"
            "  ln -sfn STREAM_COLLECTIVE.hpp test/P2P.hpp\n"
            "  cmake -S . -B build\n"
            "  make -C build discostic\n"
            "The build must compile test/STREAM_COLLECTIVE.hpp. "
            "This demo does not rebuild an existing ./discostic."
        )
    proc = subprocess.run(
        ["sha256sum", str(binary)],
        text=True,
        capture_output=True,
        check=False,
    )
    if proc.returncode != 0 or not proc.stdout.strip():
        raise RuntimeError(f"sha256sum failed for {binary}: {proc.stderr.strip()}")
    return proc.stdout.split()[0]


def record_discostic_checksum(*, dry_run: bool) -> None:
    digest = discostic_checksum()
    if dry_run:
        log(f"would record sha256 {digest}  ./discostic  in {CHECKSUM_FILE}")
        return
    CHECKSUM_FILE.parent.mkdir(parents=True, exist_ok=True)
    CHECKSUM_FILE.write_text(f"{digest}  discostic\n")
    log(f"recorded sha256 {digest}  ./discostic  in {CHECKSUM_FILE}")


def bash_n_scripts(steps: list[Step]) -> None:
    failed: list[str] = []
    seen: set[Path] = set()
    for step in steps:
        script = step.script
        if script is None or script in seen:
            continue
        seen.add(script)
        if not script.is_file():
            failed.append(f"{script}: missing")
            continue
        proc = subprocess.run(
            ["bash", "-n", str(script)],
            text=True,
            capture_output=True,
            check=False,
        )
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout).strip() or f"exit {proc.returncode}"
            failed.append(f"{script}: {detail}")
    if failed:
        raise RuntimeError("bash -n failed:\n  " + "\n  ".join(failed))
    log(f"bash -n OK for {len(seen)} job scripts")


def log(msg: str) -> None:
    ts = datetime.now(timezone.utc).astimezone().strftime("%Y-%m-%d %H:%M:%S %Z")
    print(f"[{ts}] {msg}", flush=True)


def run(cmd: list[str], *, cwd: Path = ROOT) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, cwd=cwd, text=True, capture_output=True, check=False)


def submit_batch(script: Path, extra: list[str] | None = None) -> int:
    if not script.is_file():
        raise FileNotFoundError(f"Job script not found: {script}")
    proc = run(["sbatch", *(extra or []), str(script)], cwd=TC)
    if proc.returncode != 0:
        raise RuntimeError(
            f"sbatch failed ({proc.returncode}): {proc.stderr.strip() or proc.stdout.strip()}"
        )
    match = re.search(r"Submitted batch job (\d+)", proc.stdout)
    if not match:
        raise RuntimeError(f"Could not parse job id from sbatch output: {proc.stdout.strip()!r}")
    return int(match.group(1))


def run_local(command: str) -> None:
    if command.endswith(".py"):
        proc = run(["python3", command], cwd=TC)
    else:
        proc = run(["bash", command])
    if proc.returncode != 0:
        raise RuntimeError(
            f"Command failed ({proc.returncode}): {command}\n"
            f"{proc.stderr.strip() or proc.stdout.strip()}"
        )


def in_squeue(job_id: int) -> bool:
    proc = run(["squeue", "-j", str(job_id), "-h"])
    return proc.returncode == 0 and bool(proc.stdout.strip())


def sacct_main(job_id: int) -> tuple[str, str]:
    proc = run(
        [
            "sacct",
            "-j",
            str(job_id),
            "--format=JobID,State,ExitCode",
            "-P",
            "-n",
            "--noheader",
        ]
    )
    if proc.returncode != 0:
        return "UNKNOWN", "?"
    for line in proc.stdout.splitlines():
        parts = line.split("|")
        if len(parts) >= 3 and parts[0] == str(job_id):
            state = parts[1].split()[0]
            return state, parts[2]
    return "UNKNOWN", "?"


def parse_scontrol_job(text: str) -> tuple[str, str]:
    state, exit_code = "UNKNOWN", "?"
    for token in text.split():
        if token.startswith("JobState="):
            state = token.split("=", 1)[1]
        elif token.startswith("ExitCode="):
            exit_code = token.split("=", 1)[1]
    return state, exit_code


def scontrol_main(job_id: int) -> tuple[str, str]:
    proc = run(["scontrol", "show", "job", str(job_id)])
    if proc.returncode != 0 or not proc.stdout.strip():
        return "UNKNOWN", "?"
    return parse_scontrol_job(proc.stdout)


def job_state(job_id: int) -> tuple[str, str]:
    # sacct reads slurmdbd. On Fritz that database can refuse connections while
    # slurmctld still has the job, so scontrol is the fallback.
    state, exit_code = sacct_main(job_id)
    if state != "UNKNOWN":
        return state, exit_code
    return scontrol_main(job_id)


def wait_for_job(job_id: int, label: str, poll_interval: int, heartbeat: int) -> None:
    log(f"Waiting for job {job_id} ({label})")
    started = time.monotonic()
    last_heartbeat = started
    unknown_since: float | None = None
    while True:
        if in_squeue(job_id):
            unknown_since = None
            now = time.monotonic()
            if now - last_heartbeat >= heartbeat:
                state, exit_code = job_state(job_id)
                elapsed = int(now - started)
                log(f"  still active after {elapsed}s (state={state}, exit={exit_code})")
                last_heartbeat = now
            time.sleep(poll_interval)
            continue
        state, exit_code = job_state(job_id)
        if state in ACTIVE_STATES:
            unknown_since = None
            time.sleep(poll_interval)
            continue
        if state in SUCCESS_STATES:
            log(f"Job {job_id} COMPLETED (exit={exit_code})")
            return
        # Left the queue with no terminal state yet: slurmdbd lag, or sacct
        # cannot reach the accounting database and scontrol has not caught up.
        if state == "UNKNOWN":
            now = time.monotonic()
            if unknown_since is None:
                unknown_since = now
                log(
                    f"  job {job_id} left the queue but Slurm has no terminal state yet; "
                    "retrying"
                )
            if now - unknown_since < 120:
                time.sleep(poll_interval)
                continue
        raise RuntimeError(
            f"Job {job_id} ({label}) ended with state={state!r}, exit={exit_code}. "
            f"Chain halted."
        )


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Run collectives-demo SLURM jobs sequentially (one at a time)."
    )
    parser.add_argument("--start", type=int, default=0, metavar="N", help="Start at step index N.")
    parser.add_argument("--poll-interval", type=int, default=30, help="Seconds between status checks.")
    parser.add_argument("--heartbeat", type=int, default=300, help="Seconds between heartbeat logs.")
    parser.add_argument("--force", action="store_true", help="Re-run steps even when artifacts verify.")
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print steps without submitting or waiting (does not shell out).",
    )
    parser.add_argument(
        "--stages",
        type=str,
        default=None,
        metavar="N[,N...]",
        help="Comma-separated stage numbers (only stage 1 remains).",
    )
    parser.add_argument(
        "--slurm-deps",
        action="store_true",
        help=(
            "Submit every selected step immediately, each with "
            "--dependency=afterok on the previous job, then exit. "
            "Slurm keeps the order. The default still waits for each job in this terminal."
        ),
    )
    parser.add_argument(
        "--keep-dms",
        action="store_true",
        help="Keep each submitted simulation's .dms. Stage 4 keeps it anyway.",
    )
    parser.add_argument(
        "--keep-stf",
        action="store_true",
        help="Convert and keep each submitted simulation's .avt and .stf. Stage 4 does this anyway.",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    active_steps: list[Step] = STEPS
    if args.stages:
        stage_nums = {int(s.strip()) for s in args.stages.split(",")}
        active_steps = [
            s for s in STEPS if any(re.match(rf"^S{n}\b", s.label) for n in stage_nums)
        ]
        log(f"Filtering to stages {sorted(stage_nums)}: {len(active_steps)} steps selected")

    if args.start < 0 or args.start >= len(active_steps):
        print(f"Invalid --start {args.start}; must be 0..{len(active_steps) - 1}", file=sys.stderr)
        return 2

    log(f"Job chain: {len(active_steps)} steps, starting at index {args.start}")

    record_discostic_checksum(dry_run=args.dry_run)

    if args.dry_run:
        bash_n_scripts(STEPS)

    if args.slurm_deps:
        pending = []
        for idx, step in enumerate(active_steps[args.start :], start=args.start):
            log(f"Step {idx + 1}/{len(active_steps)}: {step.label}")
            if not args.force and step_verified(step):
                log("  already verified — skipping")
                continue
            pending.append(step)
        job_chain_slurm.run_dependency_chain(
            pending,
            demo_dir=TC,
            dry_run=args.dry_run,
            log=log,
            keep_dms=args.keep_dms,
            keep_stf=args.keep_stf,
        )
        return 0

    for idx, step in enumerate(active_steps[args.start :], start=args.start):
        log(f"Step {idx + 1}/{len(active_steps)}: {step.label}")
        if not args.force and step_verified(step):
            log("  already verified — skipping")
            continue
        if args.dry_run:
            if step.command:
                runner = "python3" if step.command.endswith(".py") else "bash"
                log(f"  would run: {runner} {step.command}")
            else:
                extra = job_chain_slurm.export_argv(keep_dms=args.keep_dms, keep_stf=args.keep_stf)
                detail = ""
                if step.nodes:
                    detail = f" [{step.nodes}n/{step.ntasks}t/{step.mem_gb}G/{step.time_h}h]"
                log("  would sbatch" + detail + ": " + " ".join(["sbatch", *extra, str(step.script)]))
                note = job_chain_slurm.event_file_decision(
                    step.script, keep_dms=args.keep_dms, keep_stf=args.keep_stf
                )
                if note:
                    log("  event files: " + note)
            continue
        if step.command:
            run_local(step.command)
            if not args.force and not step_verified(step):
                raise RuntimeError(f"Step failed verification after run: {step.label}")
            log("  local command finished OK")
            continue
        job_id = submit_batch(
            step.script,
            job_chain_slurm.export_argv(keep_dms=args.keep_dms, keep_stf=args.keep_stf),
        )
        log(f"  submitted job {job_id}")
        wait_for_job(job_id, step.label, args.poll_interval, args.heartbeat)
        if not args.force and not step_verified(step):
            # Compute-node NFS can lag a few seconds after squeue drops the job.
            for attempt in range(8):
                time.sleep(5)
                if step_verified(step):
                    break
            else:
                raise RuntimeError(
                    f"Job {job_id} ({step.label}) completed but output verification failed."
                )
    log("All steps completed successfully.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (RuntimeError, FileNotFoundError) as exc:
        log(f"ERROR: {exc}")
        raise SystemExit(1)
