#!/usr/bin/env python3
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Submit an ordered job chain with Slurm afterok dependencies, then return.
#          Local steps (benchmark builds, penalty calibration) are one-task jobs
#          in that same chain. Callers keep the interactive wait loop as the default.

from __future__ import annotations

import re
import shlex
import subprocess
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Protocol

_JOB_ID = re.compile(r"Submitted batch job (\d+)")
_JOB_NAME = re.compile(r"[^A-Za-z0-9_.-]+")


class ChainStep(Protocol):
    label: str
    script: Path | None
    command: str | None


@dataclass(frozen=True)
class SubmittedJob:
    label: str
    job_id: int
    dependency: int | None
    detail: str


def job_name(label: str) -> str:
    cleaned = _JOB_NAME.sub("_", label).strip("_")
    return (cleaned or "chain-local")[:64]


def wrap_command(command: str) -> str:
    """Shell steps need a login shell so `module` works. Python steps do not."""
    if command.endswith(".py"):
        return "python3 " + shlex.quote(command)
    inner = "bash " + shlex.quote(command)
    return "bash -lc " + shlex.quote(inner)


def sbatch_argv(
    *,
    label: str,
    script: Path | None,
    command: str | None,
    dependency: int | str | None,
    demo_dir: Path,
) -> list[str]:
    """Build an sbatch argv. `dependency` is a job id, or the dry-run token `<previous>`."""
    argv = ["sbatch"]
    if dependency is not None:
        argv.append(f"--dependency=afterok:{dependency}")

    if command:
        argv.extend(
            [
                f"--job-name={job_name(label)}",
                "--partition=singlenode",
                "--nodes=1",
                "--ntasks=1",
                "--mem=8G",
                "--time=00:30:00",
                "--output=chain-logs/%x-%j.out",
                "--error=chain-logs/%x-%j.err",
            ]
        )
        if command.endswith(".py"):
            argv.extend(["--chdir", str(demo_dir)])
        argv.extend(["--wrap", wrap_command(command)])
        return argv

    if script is None:
        raise RuntimeError(f"Step {label!r} has neither a job script nor a local command")
    argv.append(str(script))
    return argv


def parse_submitted_job_id(stdout: str) -> int:
    match = _JOB_ID.search(stdout)
    if not match:
        raise RuntimeError(f"Could not parse job id from sbatch output: {stdout.strip()!r}")
    return int(match.group(1))


def write_manifest(path: Path, jobs: Sequence[SubmittedJob], *, incomplete: bool = False) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    ts = datetime.now(timezone.utc).astimezone().strftime("%Y-%m-%d %H:%M:%S %Z")
    lines = [f"# {ts}"]
    if incomplete:
        lines.append("# incomplete: sbatch failed before the rest of the chain was submitted")
    lines.append("# label\tjob_id\tdependency\tsubmission")
    for job in jobs:
        dep = "-" if job.dependency is None else f"afterok:{job.dependency}"
        lines.append(f"{job.label}\t{job.job_id}\t{dep}\t{job.detail}")
    path.write_text("\n".join(lines) + "\n")


def _submit(argv: list[str], *, cwd: Path) -> int:
    proc = subprocess.run(argv, cwd=cwd, text=True, capture_output=True, check=False)
    if proc.returncode != 0:
        raise RuntimeError(
            f"sbatch failed ({proc.returncode}): {proc.stderr.strip() or proc.stdout.strip()}"
        )
    return parse_submitted_job_id(proc.stdout)


def _require_step_file(step: ChainStep) -> None:
    path = Path(step.command) if step.command else step.script
    if path is None or not path.is_file():
        raise FileNotFoundError(f"Job script not found: {path}")


def run_dependency_chain(
    steps: Sequence[ChainStep],
    *,
    demo_dir: Path,
    dry_run: bool,
    log: Callable[[str], None],
) -> list[SubmittedJob]:
    """Submit `steps` in order. Each job after the first depends on the previous one.

    Does not wait. A non-zero exit from any job leaves the rest unsatisfied (`afterok`).
    """
    if not steps:
        log("No steps to submit.")
        return []

    submitted: list[SubmittedJob] = []
    prev: int | None = None
    have_previous = False
    manifest = demo_dir / "chain-logs" / "last-submission.txt"
    try:
        for step in steps:
            if not have_previous:
                dependency: int | str | None = None
            elif dry_run:
                dependency = "<previous>"
            else:
                dependency = prev
            argv = sbatch_argv(
                label=step.label,
                script=step.script,
                command=step.command,
                dependency=dependency,
                demo_dir=demo_dir,
            )
            if dry_run:
                log("  would " + shlex.join(argv))
                have_previous = True
                continue

            _require_step_file(step)
            job_id = _submit(argv, cwd=demo_dir)
            dep_note = "" if dependency is None else f", afterok:{dependency}"
            log(f"  submitted job {job_id} ({step.label}{dep_note})")
            detail = step.command if step.command else str(step.script)
            submitted.append(
                SubmittedJob(
                    label=step.label,
                    job_id=job_id,
                    dependency=prev,
                    detail=detail or "",
                )
            )
            prev = job_id
            have_previous = True
    except Exception:
        if submitted:
            write_manifest(manifest, submitted, incomplete=True)
            log(
                f"Submitted {len(submitted)} jobs before the failure. "
                f"Job ids: {manifest}"
            )
        raise

    if dry_run:
        log(f"Dry run: {len(steps)} jobs would be submitted with Slurm dependencies.")
        return []

    write_manifest(manifest, submitted)
    log(
        f"Submitted {len(submitted)} jobs. Slurm will run them in order. "
        f"Job ids: {manifest}"
    )
    return submitted
