#!/usr/bin/env python3
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Collectives demo figures and CSVs: IMB vs simulated min/max duration,
#          tpn36 (2 nodes × 36 ranks, inter-node LogGP) and tpn72 (1 node × 72 ranks, inter-chip LogGP).

from __future__ import annotations

import argparse
import csv
import math
import statistics
import sys
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt

SCRIPT = Path(__file__).resolve()
TC_ROOT = SCRIPT.parent
DEMO_ROOT = TC_ROOT.parent
if str(DEMO_ROOT) not in sys.path:
    sys.path.insert(0, str(DEMO_ROOT))
import metrics as dmetrics  # noqa: E402

C_SIM = "#3070b0"
C_SIM72 = "#6aa0d8"
C_MEAS = "#d04040"
C_DIFF = "#2ca02c"
C_ROOT = "#d04040"
C_INNER = "#3070b0"
C_LEAF = "#2ca02c"

SCORE_SIZES_KB = dmetrics.COLLECTIVE_SCORE_SIZES_KB
FULL_SIZES_KB = (1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 10240)
# eagerLimit = 65535 B: 32 KB is eager, 64 KB = 65536 B is already rendezvous.
# Plots use a log x-axis, so the marker sits at the geometric midpoint of 32 and 64 KB.
EAGER_SWITCH_KB = (32 * 64) ** 0.5
EAGER_SWITCH_LABEL = "eager/rendezvous between 32 and 64 KB"
NRANKS = 72
PER_RANK_BYTES = 65536

# Combined-figure panel order: Allreduce, Reduce, binomial Bcast, ring Bcast.
ALGOS = (
    ("allreduce-recdbl", "Allreduce recursive doubling", "a"),
    ("reduce-binomial", "Reduce binomial", "b"),
    ("bcast-binomial", "Bcast binomial", "c"),
    ("bcast-ring", "Bcast ring", "d"),
)


def apply_plot_style() -> None:
    plt.rcParams.update(
        {
            "font.family": "DejaVu Sans",
            "font.size": 10,
            "axes.labelsize": 11,
            "axes.titlesize": 11,
            "axes.linewidth": 1.0,
            "xtick.labelsize": 9,
            "ytick.labelsize": 9,
            "legend.fontsize": 8,
            "figure.facecolor": "white",
            "axes.facecolor": "white",
            "axes.grid": True,
            "grid.alpha": 0.35,
            "grid.linewidth": 0.6,
            "axes.axisbelow": True,
        }
    )


def save_figure(fig, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(path, dpi=160, bbox_inches="tight", facecolor="white")
    plt.close(fig)
    print(f"  wrote {path}")


def _stage() -> Path:
    return TC_ROOT / "stage1-collective-cost"


def parse_sim_table(path: Path) -> dict[int, dict[str, float]]:
    return dmetrics.parse_sim_collective_sizes(path)


def parse_sim_stages(path: Path) -> int | None:
    if not path.is_file():
        return None
    for line in path.read_text(errors="replace").splitlines():
        if line.strip().startswith("Stages:"):
            return int(line.split(":", 1)[1].strip())
    return None


def parse_per_rank(path: Path) -> list[dict[str, float]]:
    rows: list[dict[str, float]] = []
    if not path.is_file():
        return rows
    in_table = False
    for line in path.read_text(errors="replace").splitlines():
        if "COLLECTIVE OPERATION TIMING DETAILS" in line:
            in_table = True
            continue
        if not in_table:
            continue
        if line.strip().startswith("rank"):
            continue
        if set(line.strip()) <= set("-"):
            continue
        parts = line.split()
        if len(parts) < 5:
            if rows:
                break
            continue
        try:
            rank = int(parts[0])
            entry_ns = float(parts[1])
            duration_ns = float(parts[2])
            completion_ns = float(parts[3])
            stage = int(float(parts[4]))
        except ValueError:
            if rows:
                break
            continue
        rows.append(
            {
                "rank": rank,
                "entry_ns": entry_ns,
                "duration_ns": duration_ns,
                "completion_ns": completion_ns,
                "stage": stage,
                "duration_us": duration_ns / 1000.0,
            }
        )
        if len(rows) >= NRANKS:
            break
    return rows


def parse_imb_run(path: Path) -> dict[int, dict[str, float]]:
    return dmetrics.parse_imb_collective_sizes(path)


def mean_spread(values: list[float]) -> tuple[float, float]:
    if not values:
        return float("nan"), float("nan")
    mean = statistics.fmean(values)
    spread = statistics.pstdev(values) if len(values) > 1 else 0.0
    return mean, spread


def load_imb_repeats(algo: str) -> tuple[dict[int, dict[str, float]], dict[int, dict[str, list[float]]]]:
    case = _stage() / "results" / "measured" / algo
    per_size: dict[int, dict[str, list[float]]] = {}
    for i in range(1, 6):
        parsed = parse_imb_run(case / f"imb-run{i}.out")
        if not parsed:
            raise FileNotFoundError(f"missing or empty IMB repeat: {case / f'imb-run{i}.out'}")
        for size_kb, vals in parsed.items():
            bucket = per_size.setdefault(size_kb, {"min_us": [], "avg_us": [], "max_us": []})
            bucket["min_us"].append(vals["min_us"])
            bucket["avg_us"].append(vals["avg_us"])
            bucket["max_us"].append(vals["max_us"])
    official: dict[int, dict[str, float]] = {}
    for size_kb, bucket in per_size.items():
        official[size_kb] = {}
        for key in ("min_us", "avg_us", "max_us"):
            mean, spread = mean_spread(bucket[key])
            official[size_kb][key] = mean
            official[size_kb][f"{key}_spread"] = spread
    return official, per_size


def write_imb_summary(algo: str, official: dict[int, dict[str, float]]) -> Path:
    path = _stage() / "results" / "measured" / algo / "imb-summary.tsv"
    fields = [
        "size_kb",
        "n_repeats",
        "meas_min_us",
        "meas_min_spread_us",
        "meas_avg_us",
        "meas_avg_spread_us",
        "meas_max_us",
        "meas_max_spread_us",
    ]
    with path.open("w", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=fields, delimiter="\t")
        writer.writeheader()
        for size_kb in SCORE_SIZES_KB:
            row = official.get(size_kb)
            if not row:
                continue
            writer.writerow(
                {
                    "size_kb": size_kb,
                    "n_repeats": 5,
                    "meas_min_us": f"{row['min_us']:.6f}",
                    "meas_min_spread_us": f"{row['min_us_spread']:.6f}",
                    "meas_avg_us": f"{row['avg_us']:.6f}",
                    "meas_avg_spread_us": f"{row['avg_us_spread']:.6f}",
                    "meas_max_us": f"{row['max_us']:.6f}",
                    "meas_max_spread_us": f"{row['max_us_spread']:.6f}",
                }
            )
    print(f"  wrote {path}")
    return path


def signed_error(sim: float, meas: float) -> float:
    if meas == 0:
        return float("nan")
    return (sim - meas) / meas


def binomial_role(rank: int, root: int = 0, num_ranks: int = NRANKS) -> str:
    rel = (rank + num_ranks - root) % num_ranks
    if rel == 0:
        return "root"
    receive_stage = math.ceil(math.log2(rel + 1)) - 1
    total_stages = math.ceil(math.log2(num_ranks))
    last_send = receive_stage
    for stage in range(receive_stage + 1, total_stages):
        if rel + (1 << stage) < num_ranks:
            last_send = stage
    return "leaf" if last_send == receive_stage else "inner"


def _plot_minmax(
    ax,
    sizes,
    meas,
    sim36,
    sim72,
    which: str,
    title: str,
    *,
    show_xlabel: bool = True,
    show_legend: bool = False,
) -> None:
    label = "Min" if which == "min" else "Max"
    diff = [abs(s - m) for s, m in zip(sim36, meas)]
    ax.plot(sizes, meas, "o-", color=C_MEAS, label=f"IMB {label}")
    ax.plot(sizes, sim36, "s--", color=C_SIM, label=f"Simulated {label} tpn36")
    ax.plot(sizes, sim72, "d-.", color=C_SIM72, label=f"Simulated {label} tpn72")
    ax.plot(sizes, diff, "^:", color=C_DIFF, label="|tpn36 − IMB| (µs)")
    ax.axvline(EAGER_SWITCH_KB, color="#666666", linestyle=":", linewidth=1.0, label=EAGER_SWITCH_LABEL)
    ax.set_xscale("log", base=2)
    ax.set_xticks(list(SCORE_SIZES_KB))
    ax.set_xticklabels([str(int(s)) for s in SCORE_SIZES_KB])
    if show_xlabel:
        ax.set_xlabel("Message Size (KB)")
    else:
        ax.set_xlabel("")
        ax.tick_params(axis="x", labelbottom=False)
    ax.set_ylabel("Time (µs)")
    ax.set_title(title)
    if show_legend:
        ax.legend(frameon=True, loc="upper left")


def _shared_legend(fig, ax, *, ncol: int = 3) -> None:
    handles, labels = ax.get_legend_handles_labels()
    generic = []
    for label in labels:
        if label.startswith("IMB "):
            generic.append("IMB")
        elif label.startswith("Simulated ") and label.endswith(" tpn36"):
            generic.append("Simulated tpn36")
        elif label.startswith("Simulated ") and label.endswith(" tpn72"):
            generic.append("Simulated tpn72")
        else:
            generic.append(label)
    fig.legend(
        handles,
        generic,
        loc="lower center",
        ncol=ncol,
        frameon=True,
        bbox_to_anchor=(0.5, -0.02),
    )


def _plot_loglog_minmax(ax, sizes, meas, sim36, sim72, which: str, title: str) -> None:
    label = "Min" if which == "min" else "Max"
    ax.plot(sizes, meas, "o-", color=C_MEAS, label=f"IMB {label}")
    ax.plot(sizes, sim36, "s--", color=C_SIM, label=f"Simulated {label} tpn36")
    ax.plot(sizes, sim72, "d-.", color=C_SIM72, label=f"Simulated {label} tpn72")
    ax.axvline(EAGER_SWITCH_KB, color="#666666", linestyle=":", linewidth=1.0, label=EAGER_SWITCH_LABEL)
    ax.set_xscale("log", base=2)
    ax.set_yscale("log")
    ax.set_xticks(list(SCORE_SIZES_KB))
    ax.set_xticklabels([str(int(s)) for s in SCORE_SIZES_KB])
    ax.set_xlabel("Message Size (KB)")
    ax.set_ylabel("Time (µs)")
    ax.set_title(title)
    ax.legend(frameon=True, loc="upper left")


def _plot_rel_err(ax, sizes, meas, sim36, sim72, which: str, title: str) -> None:
    label = "Min" if which == "min" else "Max"
    err36 = [100.0 * signed_error(s, m) for s, m in zip(sim36, meas)]
    err72 = [100.0 * signed_error(s, m) for s, m in zip(sim72, meas)]
    ax.plot(sizes, err36, "s--", color=C_SIM, label=f"tpn36 {label}")
    ax.plot(sizes, err72, "d-.", color=C_SIM72, label=f"tpn72 {label}")
    ax.axhline(0.0, color="#666666", linewidth=0.8)
    ax.axvline(EAGER_SWITCH_KB, color="#666666", linestyle=":", linewidth=1.0, label=EAGER_SWITCH_LABEL)
    ax.set_xscale("log", base=2)
    ax.set_xticks(list(SCORE_SIZES_KB))
    ax.set_xticklabels([str(int(s)) for s in SCORE_SIZES_KB])
    ax.set_xlabel("Message Size (KB)")
    ax.set_ylabel("Relative error (sim − IMB) / IMB (%)")
    ax.set_title(title)
    ax.legend(frameon=True, loc="best")


def write_algo_csv(algo: str, rows: list[dict[str, float]], path: Path) -> None:
    fields = [
        "size_kb",
        "meas_min_us",
        "meas_min_spread_us",
        "meas_avg_us",
        "meas_avg_spread_us",
        "meas_max_us",
        "meas_max_spread_us",
        "sim_tpn36_min_us",
        "sim_tpn36_avg_us",
        "sim_tpn36_max_us",
        "sim_tpn72_min_us",
        "sim_tpn72_avg_us",
        "sim_tpn72_max_us",
        "min_err_tpn36",
        "max_err_tpn36",
        "min_err_tpn72",
        "max_err_tpn72",
        "min_rel_err_tpn36_pct",
        "max_rel_err_tpn36_pct",
        "min_rel_err_tpn72_pct",
        "max_rel_err_tpn72_pct",
        "min_abs_diff_tpn36_us",
        "max_abs_diff_tpn36_us",
        "min_abs_diff_tpn72_us",
        "max_abs_diff_tpn72_us",
    ]
    with path.open("w", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=fields)
        writer.writeheader()
        for row in rows:
            writer.writerow({k: row[k] for k in fields})
    print(f"  wrote {path}")


def write_full_sim_csv(algo: str, tpn: int, table: dict[int, dict[str, float]], stages: int | None, path: Path) -> None:
    fields = ["size_kb", "sim_min_us", "sim_avg_us", "sim_max_us", "stages", "tpn", "loggp"]
    loggp = "inter-node" if tpn == 36 else "inter-chip"
    with path.open("w", newline="") as fh:
        writer = csv.DictWriter(fh, fieldnames=fields)
        writer.writeheader()
        for size_kb in FULL_SIZES_KB:
            vals = table.get(size_kb)
            if not vals:
                continue
            writer.writerow(
                {
                    "size_kb": size_kb,
                    "sim_min_us": vals["min_us"],
                    "sim_avg_us": vals["avg_us"],
                    "sim_max_us": vals["max_us"],
                    "stages": stages if stages is not None else "",
                    "tpn": tpn,
                    "loggp": loggp,
                }
            )
    print(f"  wrote {path}")


def make_per_rank_figure(fig_dir: Path, imb: dict[int, dict[str, float]]) -> None:
    pass2 = _stage() / "results" / "simulated" / "bcast-binomial-tpn36" / "slurm-discostic-pass2.out"
    ranks = parse_per_rank(pass2)
    if len(ranks) != NRANKS:
        raise RuntimeError(f"expected {NRANKS} per-rank rows in {pass2}, got {len(ranks)}")
    meas = imb.get(64)
    fig, ax = plt.subplots(figsize=(10.5, 4.6))
    colors = {"root": C_ROOT, "inner": C_INNER, "leaf": C_LEAF}
    for role in ("root", "inner", "leaf"):
        xs = [r["rank"] for r in ranks if binomial_role(int(r["rank"])) == role]
        ys = [r["duration_us"] for r in ranks if binomial_role(int(r["rank"])) == role]
        ax.scatter(xs, ys, c=colors[role], label=role, s=28, zorder=3)
    if meas:
        ax.axhline(meas["min_us"], color=C_MEAS, linestyle="-", linewidth=1.0, label="IMB min")
        ax.axhline(meas["avg_us"], color=C_MEAS, linestyle="--", linewidth=1.0, label="IMB avg")
        ax.axhline(meas["max_us"], color=C_MEAS, linestyle=":", linewidth=1.2, label="IMB max")
    ax.set_xlabel("Rank")
    ax.set_ylabel("Simulated duration (µs)")
    ax.set_title("Binomial Bcast per-rank simulated duration, tpn36, 64 KB")
    ax.set_xlim(-1, 72)
    ax.legend(frameon=True, loc="best", ncol=2)
    fig.text(
        0.5,
        -0.02,
        "Per-rank values exist only for collective_bytes = 65536 (64 KB). "
        "IMB min/avg/max are the mean over 5 repeats at 64 KB. "
        "Intel MPI does not expose its propagation order, so ranks cannot be matched.",
        ha="center",
        va="top",
        fontsize=8,
    )
    save_figure(fig, fig_dir / "stage1-bcast-binomial-per-rank.png")

    csv_path = fig_dir / "stage1-bcast-binomial-per-rank.csv"
    with csv_path.open("w", newline="") as fh:
        writer = csv.DictWriter(
            fh,
            fieldnames=["rank", "role", "duration_ns", "duration_us", "entry_ns", "completion_ns", "stage"],
        )
        writer.writeheader()
        for row in ranks:
            writer.writerow(
                {
                    "rank": int(row["rank"]),
                    "role": binomial_role(int(row["rank"])),
                    "duration_ns": row["duration_ns"],
                    "duration_us": row["duration_us"],
                    "entry_ns": row["entry_ns"],
                    "completion_ns": row["completion_ns"],
                    "stage": int(row["stage"]),
                }
            )
    print(f"  wrote {csv_path}")


def make_stage1() -> None:
    fig_dir = _stage() / "figures"
    fig_dir.mkdir(parents=True, exist_ok=True)
    apply_plot_style()
    fig_all, axes_all = plt.subplots(4, 2, figsize=(11.0, 14.0), sharex=True)

    for row_i, (algo, title, panel) in enumerate(ALGOS):
        official, _repeats = load_imb_repeats(algo)
        write_imb_summary(algo, official)
        sim36 = parse_sim_table(
            _stage() / "results" / "simulated" / f"{algo}-tpn36" / "slurm-discostic-pass2.out"
        )
        sim72 = parse_sim_table(
            _stage() / "results" / "simulated" / f"{algo}-tpn72" / "slurm-discostic-pass2.out"
        )
        stages36 = parse_sim_stages(
            _stage() / "results" / "simulated" / f"{algo}-tpn36" / "slurm-discostic-pass2.out"
        )
        stages72 = parse_sim_stages(
            _stage() / "results" / "simulated" / f"{algo}-tpn72" / "slurm-discostic-pass2.out"
        )
        write_full_sim_csv(algo, 36, sim36, stages36, fig_dir / f"stage1-{algo}-tpn36-sim-full.csv")
        write_full_sim_csv(algo, 72, sim72, stages72, fig_dir / f"stage1-{algo}-tpn72-sim-full.csv")

        rows: list[dict[str, float]] = []
        sizes: list[float] = []
        meas_min: list[float] = []
        meas_max: list[float] = []
        sim36_min: list[float] = []
        sim36_max: list[float] = []
        sim72_min: list[float] = []
        sim72_max: list[float] = []
        for size_kb in SCORE_SIZES_KB:
            m = official.get(size_kb)
            s36 = sim36.get(size_kb)
            s72 = sim72.get(size_kb)
            if not m or not s36 or not s72:
                raise RuntimeError(f"{algo}: missing size {size_kb} KB in IMB or simulation tables")
            rec = {
                "size_kb": size_kb,
                "meas_min_us": m["min_us"],
                "meas_min_spread_us": m["min_us_spread"],
                "meas_avg_us": m["avg_us"],
                "meas_avg_spread_us": m["avg_us_spread"],
                "meas_max_us": m["max_us"],
                "meas_max_spread_us": m["max_us_spread"],
                "sim_tpn36_min_us": s36["min_us"],
                "sim_tpn36_avg_us": s36["avg_us"],
                "sim_tpn36_max_us": s36["max_us"],
                "sim_tpn72_min_us": s72["min_us"],
                "sim_tpn72_avg_us": s72["avg_us"],
                "sim_tpn72_max_us": s72["max_us"],
                "min_err_tpn36": signed_error(s36["min_us"], m["min_us"]),
                "max_err_tpn36": signed_error(s36["max_us"], m["max_us"]),
                "min_err_tpn72": signed_error(s72["min_us"], m["min_us"]),
                "max_err_tpn72": signed_error(s72["max_us"], m["max_us"]),
                "min_rel_err_tpn36_pct": 100.0 * signed_error(s36["min_us"], m["min_us"]),
                "max_rel_err_tpn36_pct": 100.0 * signed_error(s36["max_us"], m["max_us"]),
                "min_rel_err_tpn72_pct": 100.0 * signed_error(s72["min_us"], m["min_us"]),
                "max_rel_err_tpn72_pct": 100.0 * signed_error(s72["max_us"], m["max_us"]),
                "min_abs_diff_tpn36_us": abs(s36["min_us"] - m["min_us"]),
                "max_abs_diff_tpn36_us": abs(s36["max_us"] - m["max_us"]),
                "min_abs_diff_tpn72_us": abs(s72["min_us"] - m["min_us"]),
                "max_abs_diff_tpn72_us": abs(s72["max_us"] - m["max_us"]),
            }
            rows.append(rec)
            sizes.append(float(size_kb))
            meas_min.append(m["min_us"])
            meas_max.append(m["max_us"])
            sim36_min.append(s36["min_us"])
            sim36_max.append(s36["max_us"])
            sim72_min.append(s72["min_us"])
            sim72_max.append(s72["max_us"])

        write_algo_csv(algo, rows, fig_dir / f"stage1-{algo}.csv")
        fig, axes = plt.subplots(1, 2, figsize=(10.5, 4.8), sharex=True)
        _plot_minmax(axes[0], sizes, meas_min, sim36_min, sim72_min, "min", f"({panel}) {title} — min")
        _plot_minmax(axes[1], sizes, meas_max, sim36_max, sim72_max, "max", f"({panel}) {title} — max")
        fig.suptitle("Min/max collective duration: IMB vs simulated tpn36 and tpn72", y=1.02)
        fig.tight_layout(rect=(0, 0.10, 1, 1))
        _shared_legend(fig, axes[0], ncol=3)
        save_figure(fig, fig_dir / f"stage1-{algo}.png")

        fig2, axes2 = plt.subplots(2, 2, figsize=(10.5, 8.0), sharex=True)
        _plot_loglog_minmax(axes2[0][0], sizes, meas_min, sim36_min, sim72_min, "min", f"{title} — min, log–log")
        _plot_loglog_minmax(axes2[0][1], sizes, meas_max, sim36_max, sim72_max, "max", f"{title} — max, log–log")
        _plot_rel_err(axes2[1][0], sizes, meas_min, sim36_min, sim72_min, "min", f"{title} — min relative error")
        _plot_rel_err(axes2[1][1], sizes, meas_max, sim36_max, sim72_max, "max", f"{title} — max relative error")
        fig2.suptitle("Log–log duration and relative error versus IMB", y=1.01)
        save_figure(fig2, fig_dir / f"stage1-{algo}-loglog.png")

        bottom = row_i == len(ALGOS) - 1
        _plot_minmax(
            axes_all[row_i][0],
            sizes,
            meas_min,
            sim36_min,
            sim72_min,
            "min",
            f"({panel}) {title} — min",
            show_xlabel=bottom,
        )
        _plot_minmax(
            axes_all[row_i][1],
            sizes,
            meas_max,
            sim36_max,
            sim72_max,
            "max",
            f"({panel}) {title} — max",
            show_xlabel=bottom,
        )

        if algo == "bcast-binomial":
            make_per_rank_figure(fig_dir, official)

    fig_all.suptitle(
        "Simulated vs IMB collective duration (ICX, IMB 1 node × 72 ranks)",
        y=0.995,
    )
    fig_all.tight_layout(rect=(0, 0.05, 1, 0.98))
    _shared_legend(fig_all, axes_all[0][0], ncol=3)
    save_figure(fig_all, fig_dir / "stage1-all-algorithms.png")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Collectives demo figures (sim vs IMB).")
    parser.add_argument("--stages", type=str, default="1", help="Comma-separated stages (only stage 1).")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    stages = {int(s.strip()) for s in args.stages.split(",") if s.strip()}
    if 1 in stages:
        make_stage1()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
