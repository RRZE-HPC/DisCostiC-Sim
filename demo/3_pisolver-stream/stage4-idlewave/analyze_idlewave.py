#!/usr/bin/env python3
"""Stage 4 idle-wave analysis for all five cases."""
import csv
import re
import statistics
from collections import defaultdict
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import Patch
import numpy as np

DEMO = Path(__file__).resolve().parents[2]

CASES = [
    dict(name="triad-icx", demo="1_triad", case="icx", ranks=72, steps=80, delay=36,
         periodic=True, oneway=False, comps=["STREAM"], first="STREAM", heat_shift=False,
         meas_rank="rank"),
    dict(name="triad-spr", demo="1_triad", case="spr", ranks=104, steps=90, delay=52,
         periodic=True, oneway=False, comps=["STREAM"], first="STREAM", heat_shift=False,
         meas_rank="rank"),
    dict(name="heat-icx", demo="2_heat", case="icx", ranks=72, steps=80, delay=36,
         periodic=False, oneway=False, comps=["HEAT"], first="HEAT", heat_shift=True,
         meas_rank="rank"),
    dict(name="pi-icx", demo="3_pisolver-stream", case="icx", ranks=72, steps=110, delay=36,
         periodic=True, oneway=True, comps=["DIVIDE", "STREAM"], first="DIVIDE", heat_shift=False,
         meas_rank="gridrank"),
    dict(name="rtof-icx", demo="4_raytracing-opticalflow", case="icx", ranks=72, steps=110, delay=36,
         periodic=True, oneway=True, comps=["RT", "OF"], first="RT", heat_shift=False,
         meas_rank="rank"),
]


def load_dms(path):
    text = Path(path).read_text()
    ev = defaultdict(list)
    for m in re.finditer(
        r'\{\s*"cname":\s*"([^"]*)",\s*"dur":\s*"([^"]*)",\s*"name":\s*"([^"]*)",\s*"ph":\s*"X",\s*"pid":\s*(\d+),\s*"tid":\s*(\d+),\s*"ts":\s*([0-9.]+)',
        text,
    ):
        name = m.group(3).split("/")[-1]
        ev[(int(m.group(4)), name)].append((float(m.group(6)), float(m.group(2))))
    for key in ev:
        ev[key].sort()
    return ev


def sim_rows(case, ev):
    rows = []
    nrank, nstep = case["ranks"], case["steps"]
    first = case["first"]
    comps = case["comps"]
    for r in range(nrank):
        raw_first = ev[(r, first)]
        per = max(1, len(raw_first) // nstep)
        if len(raw_first) != nstep * per:
            raise RuntimeError(f"{case['name']} rank {r} has {len(raw_first)} {first} events, expected {nstep * per}")
        firsts = [raw_first[s * per] for s in range(nstep)]
        # group compute events into steps by first-compute index
        per_step_comp = [[] for _ in range(nstep)]
        for cname in comps:
            items = ev[(r, cname)]
            for ts, dur in items:
                s = 0
                while s + 1 < nstep and ts >= firsts[s + 1][0] - 1e-6:
                    s += 1
                per_step_comp[s].append((ts, dur))
        for s in range(nstep):
            t_comp = sum(dur for _, dur in per_step_comp[s]) * 1e-6
            ts0, dur0 = firsts[s]
            end0 = ts0 + dur0
            t_inj = 0.0
            if r == case["delay"] and s == case["delay_step"]:
                later = []
                for name, items in ev.items():
                    if name[0] != r:
                        continue
                    for ts2, _ in items:
                        if ts2 > end0 + 1e-6:
                            later.append(ts2)
                next_ts = min(later) if later else end0
                t_inj = max(0.0, (next_ts - end0) * 1e-6)
            if s + 1 < nstep:
                # Same definition as the measured log: everything in the step
                # except compute and the injected gap.
                step_dur = (firsts[s + 1][0] - firsts[s][0]) * 1e-6
                t_wait = max(0.0, step_dur - t_comp - t_inj)
            else:
                t_wait = 0.0
            rows.append(dict(rank=r, step=s, t_comp=t_comp, t_injected=t_inj, t_wait=t_wait,
                             t_first=dur0 * 1e-6, ts_first=ts0 * 1e-6))
    return rows


def read_meas(path, rank_key):
    rows = []
    with open(path) as f:
        for r in csv.DictReader(f):
            rows.append(dict(
                rank=int(r[rank_key]),
                step=int(r["step"]),
                t_comp=float(r["t_comp"]),
                t_injected=float(r["t_injected"]),
                t_wait=float(r["t_wait"]),
            ))
    return rows


def grid(rows, key, nrank, nstep):
    g = np.zeros((nrank, nstep))
    for r in rows:
        g[int(r["rank"]), int(r["step"])] = float(r[key])
    return g


def fronts(wait, thr, delay, periodic, oneway):
    nrank, nstep = wait.shape
    left = np.full(nstep, delay)
    right = np.full(nstep, delay)
    oneway_dist = 0
    for s in range(nstep):
        if oneway:
            # Follow the traveling pulse: look only a few ranks ahead of the
            # previous front, so an isolated wait on the other side of the
            # ring is not treated as the front.
            best = 0
            lo = 1 if oneway_dist == 0 else max(1, oneway_dist - 1)
            hi = 3 if oneway_dist == 0 else min(nrank - 1, oneway_dist + 3)
            for d in range(lo, hi + 1):
                rk = (delay - d) % nrank
                if wait[rk, s] > thr:
                    best = max(best, d)
            oneway_dist = best
            left[s] = (delay - oneway_dist) % nrank
            right[s] = delay
        elif periodic:
            for d in range(1, nrank // 2 + 1):
                if wait[(delay - d) % nrank, s] > thr:
                    left[s] = (delay - d) % nrank
                if wait[(delay + d) % nrank, s] > thr:
                    right[s] = (delay + d) % nrank
        else:
            for rk in range(delay, -1, -1):
                if wait[rk, s] > thr:
                    left[s] = rk
            for rk in range(delay, nrank):
                if wait[rk, s] > thr:
                    right[s] = rk
    return left, right


def dist_of(rank, delay, nrank, periodic, oneway):
    if oneway:
        return (delay - rank) % nrank
    if periodic:
        d = abs(rank - delay)
        return min(d, nrank - d)
    return abs(rank - delay)


def front_distance(left, right, delay, nrank, periodic, oneway):
    out = []
    for s in range(len(left)):
        if oneway:
            out.append((delay - int(left[s])) % nrank)
        elif periodic:
            dl = (delay - int(left[s])) % nrank
            dr = (int(right[s]) - delay) % nrank
            out.append(max(dl, dr))
        else:
            out.append(max(delay - int(left[s]), int(right[s]) - delay))
    return np.array(out)


def fit_speed(dist, s0, s1):
    steps = np.arange(s0, s1 + 1)
    y = dist[s0:s1 + 1].astype(float)
    if len(steps) < 2 or np.allclose(y, y[0]):
        return float("nan")
    return float(np.polyfit(steps, y, 1)[0])


def rising_window(dist, delay_step):
    s0 = None
    for s in range(max(0, delay_step - 2), len(dist)):
        if dist[s] > 0:
            s0 = s
            break
    if s0 is None:
        return delay_step, delay_step
    peak = int(np.max(dist))
    s1 = s0
    for s in range(s0, len(dist)):
        if dist[s] >= dist[s1]:
            s1 = s
        if dist[s] == peak and s > s0:
            return s0, s
    return s0, max(s1, s0 + 1)


def fall_below(dist, s0):
    started = False
    for s in range(s0, len(dist)):
        if dist[s] > 0:
            started = True
        elif started:
            return s
    return None


def totals(rows):
    by = defaultdict(float)
    for r in rows:
        by[int(r["rank"])] += float(r["t_comp"]) + float(r["t_injected"]) + float(r["t_wait"])
    return by


def parse_delay_log(path):
    text = Path(path).read_text(errors="replace")
    m = re.search(
        r"idlewave_delay rank=(\d+) step=(\d+) median_first_comp_s=([0-9.eE+-]+) target_s=([0-9.eE+-]+) achieved_s=([0-9.eE+-]+) extra_ops=(\d+) first25_s=([0-9.eE+-]+)",
        text,
    )
    if not m:
        return None
    return dict(rank=int(m.group(1)), step=int(m.group(2)), median=float(m.group(3)),
                target=float(m.group(4)), achieved=float(m.group(5)),
                extra_ops=int(m.group(6)), first25=float(m.group(7)))


def front_pass_wait(wait, left, right, delay):
    """t_wait of each rank at the first step where the tracked front is on that rank."""
    nrank, nstep = wait.shape
    passed = np.full(nrank, np.nan)
    for s in range(nstep):
        for rk in (int(left[s]), int(right[s])):
            if rk != delay and np.isnan(passed[rk]):
                passed[rk] = wait[rk, s]
    return passed


def decay_metrics(wait, injected, delay, nrank, periodic, oneway, thr, left, right):
    """Front-passing wait at the farthest front rank, and the distance where that wait first drops below 50% of the delay."""
    peak = front_pass_wait(wait, left, right, delay)

    def rank_at(direction, dist):
        if dist <= 0:
            return delay
        if periodic or oneway:
            return (delay + direction * dist) % nrank
        return delay + direction * dist

    def half_distance(direction, max_dist):
        for d in range(1, max_dist + 1):
            rk = rank_at(direction, d)
            if 0 <= rk < nrank and np.isfinite(peak[rk]) and peak[rk] < 0.5 * injected:
                return d
        return ""

    if oneway:
        dist_m = max((delay - int(rk)) % nrank for rk in left)
        rk_m = rank_at(-1, dist_m)
        return dict(rank_minus=rk_m if dist_m else "",
                    wait_minus=float(peak[rk_m]) if dist_m and np.isfinite(peak[rk_m]) else 0.0,
                    half_minus=half_distance(-1, dist_m if dist_m else nrank - 1),
                    rank_plus="", wait_plus=0.0, half_plus="")

    dist_m = max(dist_of(int(rk), delay, nrank, periodic, False) for rk in left)
    dist_p = max(dist_of(int(rk), delay, nrank, periodic, False) for rk in right)
    # left/right arrays store rank ids; recover direction distance from the front ranks
    dist_m = 0
    dist_p = 0
    for rk in left:
        rk = int(rk)
        if rk == delay:
            continue
        d = (delay - rk) % nrank if periodic else delay - rk
        if 0 < d < nrank:
            dist_m = max(dist_m, d)
    for rk in right:
        rk = int(rk)
        if rk == delay:
            continue
        d = (rk - delay) % nrank if periodic else rk - delay
        if 0 < d < nrank:
            dist_p = max(dist_p, d)
    rk_m = rank_at(-1, dist_m)
    rk_p = rank_at(+1, dist_p)
    return dict(
        rank_minus=rk_m if dist_m else "",
        wait_minus=float(peak[rk_m]) if dist_m and np.isfinite(peak[rk_m]) else 0.0,
        half_minus=half_distance(-1, dist_m if dist_m else (nrank // 2 if periodic else delay)),
        rank_plus=rk_p if dist_p else "",
        wait_plus=float(peak[rk_p]) if dist_p and np.isfinite(peak[rk_p]) else 0.0,
        half_plus=half_distance(+1, dist_p if dist_p else (nrank // 2 if periodic else nrank - 1 - delay)),
    )


DISPLAY = {
    "triad-icx": "Triad, ICX",
    "triad-spr": "Triad, SPR",
    "heat-icx": "Heat, ICX",
    "pi-icx": "Pi + STREAM, ICX",
    "rtof-icx": "RT + OF, ICX",
}


def signed_distance(rk, delay, nrank, periodic, oneway):
    if oneway:
        # Downstream distance 0..N-1. The upstream neighbour is drawn separately.
        return (delay - rk) % nrank
    if rk == delay:
        return 0
    if periodic:
        d_plus = (rk - delay) % nrank
        d_minus = (delay - rk) % nrank
        return d_plus if d_plus <= d_minus else -d_minus
    return rk - delay


def plot_decay(ax, wait, front, left, right, delay, nrank, periodic, oneway, label, marker, color, grey):
    peak = wait.max(axis=1)
    passed = front_pass_wait(wait, left, right, delay)
    front_rank = np.isfinite(passed)
    upstream = (delay + 1) % nrank if oneway else None
    xs, ys = [], []
    for rk in range(nrank):
        if oneway and rk == upstream:
            continue
        xs.append(signed_distance(rk, delay, nrank, periodic, oneway))
        ys.append(peak[rk])
    ax.plot(xs, ys, "o", ms=3, color=grey, alpha=0.85,
            label=f"{label} peak over whole run (incl. other waves)")
    hx = [signed_distance(rk, delay, nrank, periodic, oneway) for rk in range(nrank) if front_rank[rk]]
    hy = [passed[rk] for rk in range(nrank) if front_rank[rk]]
    ax.plot(hx, hy, marker, ms=4, label=f"{label} injected front", color=color, alpha=0.9)
    if oneway and label == "measured":
        ax.plot([-1], [peak[upstream]], "D", ms=5, color="C3", label="upstream back-pressure")
        ax.annotate("upstream back-pressure", (-1, peak[upstream]),
                    textcoords="offset points", xytext=(6, 4), fontsize=8)


def injected_mask(wait, thr, delay, delay_step, periodic):
    """Cells above threshold that are connected to the injected delay."""
    nrank, nstep = wait.shape
    hot = wait > thr
    seen = np.zeros_like(hot, dtype=bool)
    stack = []
    for s in range(max(0, delay_step - 1), min(nstep, delay_step + 2)):
        for rk in range(nrank):
            dist = abs(rk - delay)
            if periodic:
                dist = min(dist, nrank - dist)
            if hot[rk, s] and dist <= 2:
                seen[rk, s] = True
                stack.append((rk, s))
    while stack:
        rk, s = stack.pop()
        for dr in (-1, 0, 1):
            for ds in (-1, 0, 1):
                if dr == 0 and ds == 0:
                    continue
                rr = rk + dr
                ss = s + ds
                if periodic:
                    rr %= nrank
                if rr < 0 or rr >= nrank or ss < 0 or ss >= nstep:
                    continue
                if hot[rr, ss] and not seen[rr, ss]:
                    seen[rr, ss] = True
                    stack.append((rr, ss))
    return seen


def spontaneous_origins(comp, delay, delay_step):
    """Ranks whose compute time jumps far above their own settling median."""
    nrank, nstep = comp.shape
    found = []
    for rk in range(nrank):
        med = float(np.median(comp[rk, :10]))
        for s in range(nstep):
            if rk == delay and s == delay_step:
                continue
            if med > 0 and comp[rk, s] > max(3.0 * med, med + 0.2):
                found.append((rk, s, float(comp[rk, s])))
    return found


def timeline(ax, rows, nrank, steps, offsets=None):
    # reconstruct per-rank local time from durations, window steps
    colors = {"comp": "#4c78a8", "inj": "#f58518", "wait": "#e45756"}
    tmax = 0.0
    for rk in range(nrank):
        t = 0.0 if offsets is None else float(offsets[rk])
        rr = sorted([r for r in rows if int(r["rank"]) == rk and int(r["step"]) in steps],
                    key=lambda r: int(r["step"]))
        for r in rr:
            tc, ti, tw = float(r["t_comp"]), float(r["t_injected"]), float(r["t_wait"])
            if tc > 0:
                ax.broken_barh([(t, tc)], (rk - 0.4, 0.8), facecolors=colors["comp"])
            t += tc
            if ti > 0:
                ax.broken_barh([(t, ti)], (rk - 0.4, 0.8), facecolors=colors["inj"])
            t += ti
            if tw > 0:
                ax.broken_barh([(t, tw)], (rk - 0.4, 0.8), facecolors=colors["wait"])
            t += tw
        tmax = max(tmax, t)
    ax.set_ylim(-1, nrank)
    ax.set_xlim(0, tmax if tmax > 0 else 1)
    return tmax


def analyze(case):
    base = DEMO / case["demo"] / "stage4-idlewave"
    case["delay_step"] = 10
    figdir = base / "figures" / case["case"] if case["demo"] == "1_triad" else base / "figures"
    figdir.mkdir(exist_ok=True)
    dms = list((base / "results/simulated" / case["case"]).glob("*.dms"))
    dms = [p for p in dms if "penalty" not in p.name][0]
    ev = load_dms(dms)
    srows = sim_rows(case, ev)
    sim_csv = base / "results/simulated" / case["case"] / "step_timing.csv"
    with sim_csv.open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["rank", "step", "t_comp", "t_injected", "t_wait"])
        w.writeheader()
        for r in srows:
            w.writerow({k: (f"{r[k]:.9e}" if isinstance(r[k], float) else r[k])
                        for k in ["rank", "step", "t_comp", "t_injected", "t_wait"]})

    untraced = read_meas(base / "results/measured" / case["case"] / "step_timing.csv", case["meas_rank"])
    trace = read_meas(base / "results/measured-trace" / case["case"] / "step_timing.csv", case["meas_rank"])
    # Figures and CSV numbers are the traced run, the same run as the ITAC STF.
    meas = trace

    nrank, nstep, delay = case["ranks"], case["steps"], case["delay"]
    mw = grid(meas, "t_wait", nrank, nstep)
    sw = grid(srows, "t_wait", nrank, nstep)
    mi = float([r for r in meas if r["rank"] == delay and r["step"] == 10][0]["t_injected"])
    si = float([r for r in srows if r["rank"] == delay and r["step"] == 10][0]["t_injected"])
    thr_m, thr_s = 0.2 * mi, 0.2 * si
    mc = grid(meas, "t_comp", nrank, nstep)
    sc = grid(srows, "t_comp", nrank, nstep)
    m_inj = injected_mask(mw, thr_m, delay, 10, case["periodic"])
    s_inj = injected_mask(sw, thr_s, delay, 10, case["periodic"])
    mw_inj = np.where(m_inj, mw, 0.0)
    sw_inj = np.where(s_inj, sw, 0.0)
    lm, rm = fronts(mw_inj, thr_m, delay, case["periodic"], case["oneway"])
    ls, rs = fronts(sw_inj, thr_s, delay, case["periodic"], case["oneway"])
    md = front_distance(lm, rm, delay, nrank, case["periodic"], case["oneway"])
    sd = front_distance(ls, rs, delay, nrank, case["periodic"], case["oneway"])
    ms0, ms1 = rising_window(md, 10)
    ss0, ss1 = rising_window(sd, 10)
    mspeed = fit_speed(md, ms0, ms1)
    sspeed = fit_speed(sd, ss0, ss1)
    mreach = [rk for rk in range(nrank) if m_inj[rk].any()]
    sreach = [rk for rk in range(nrank) if s_inj[rk].any()]
    mfall = fall_below(md, 10)
    sfall = fall_below(sd, 10)
    m_spont = spontaneous_origins(mc, delay, 10)
    s_spont = spontaneous_origins(sc, delay, 10)
    mreach_all = [rk for rk in range(nrank) if mw[rk].max() > thr_m]
    sreach_all = [rk for rk in range(nrank) if sw[rk].max() > thr_s]
    mfall_all = fall_below(front_distance(*fronts(mw, thr_m, delay, case["periodic"], case["oneway"]), delay, nrank, case["periodic"], case["oneway"]), 10)
    sfall_all = fall_below(front_distance(*fronts(sw, thr_s, delay, case["periodic"], case["oneway"]), delay, nrank, case["periodic"], case["oneway"]), 10)
    mt, st = totals(meas), totals(srows)
    m_extra = max(mt.values()) - statistics.median(mt.values())
    s_extra = max(st.values()) - statistics.median(st.values())

    m_decay = decay_metrics(mw_inj, mi, delay, nrank, case["periodic"], case["oneway"], thr_m, lm, rm)
    s_decay = decay_metrics(sw_inj, si, delay, nrank, case["periodic"], case["oneway"], thr_s, ls, rs)

    um = {(r["rank"], r["step"]): r for r in untraced}
    tm = {(r["rank"], r["step"]): r for r in trace}
    diffs, rels = [], []
    for k in um:
        u = um[k]["t_comp"] + um[k]["t_injected"] + um[k]["t_wait"]
        t = tm[k]["t_comp"] + tm[k]["t_injected"] + tm[k]["t_wait"]
        diffs.append(t - u)
        if u > 0:
            rels.append((t - u) / u)

    # figures
    vmax = max(float(mw.max()), float(sw.max()), 1e-12)
    fig, axes = plt.subplots(1, 2, figsize=(11, 5.2), sharey=True)
    for ax, data, title in ((axes[0], mw, "Measured (untraced)"), (axes[1], sw, "Simulated")):
        im = ax.imshow(data, aspect="auto", origin="lower", interpolation="nearest",
                       cmap="magma", vmin=0.0, vmax=vmax)
        ax.axvline(10, color="cyan", lw=0.8)
        ax.axhline(delay, color="cyan", lw=0.8)
        ax.set_xlabel("timestep")
        ax.set_title(title)
    for rk, s, tc in m_spont:
        axes[0].scatter([s], [rk], s=36, facecolors="none", edgecolors="cyan", linewidths=1.2)
        axes[0].annotate(f"noise {tc:.3f}s", (s, rk), textcoords="offset points",
                         xytext=(4, 4), color="cyan", fontsize=7)
    for rk, s, tc in s_spont:
        axes[1].scatter([s], [rk], s=36, facecolors="none", edgecolors="cyan", linewidths=1.2)
    axes[0].set_ylabel("rank")
    fig.colorbar(im, ax=axes, label="t_wait (s)", fraction=0.03)
    fig.suptitle(f"{DISPLAY[case['name']]}: waiting time")
    fig.savefig(figdir / "stage4-wait-heatmap.png", dpi=140, bbox_inches="tight")
    plt.close(fig)

    fig, ax = plt.subplots(figsize=(8, 4.5))
    steps = np.arange(nstep)
    ax.plot(steps, md, label="measured", color="C0")
    ax.plot(steps, sd, label="simulated", color="C1")
    ax.axvline(10, color="gray", lw=0.8)
    ax.set_xlabel("timestep")
    ax.set_ylabel("front distance from delayed rank")
    ax.set_title(f"{DISPLAY[case['name']]}: wave-front distance")
    ax.legend()
    fig.savefig(figdir / "stage4-wavefront.png", dpi=140, bbox_inches="tight")
    plt.close(fig)

    fig, ax = plt.subplots(figsize=(8, 4.5))
    plot_decay(ax, mw, m_inj, lm, rm, delay, nrank, case["periodic"], case["oneway"], "measured", "o", "C0", "0.65")
    plot_decay(ax, sw, s_inj, ls, rs, delay, nrank, case["periodic"], case["oneway"], "simulated", "x", "C1", "0.82")
    if case["oneway"]:
        ax.set_xlabel("downstream distance from delayed rank")
    else:
        ax.set_xlabel("distance from delayed rank (negative = lower ranks)")
    ax.axhline(0.5 * mi, color="C0", ls="--", lw=0.8, label="measured 50% of injected")
    ax.axhline(0.5 * si, color="C1", ls="--", lw=0.8, label="simulated 50% of injected")
    ax.set_ylabel("peak t_wait (s)")
    ax.set_title(f"{DISPLAY[case['name']]}: peak waiting time vs distance")
    ax.legend(fontsize=8)
    fig.savefig(figdir / "stage4-decay.png", dpi=140, bbox_inches="tight")
    plt.close(fig)

    fig, ax = plt.subplots(figsize=(8, 4.5))
    plot_decay(ax, mw / mi, m_inj, lm, rm, delay, nrank, case["periodic"], case["oneway"], "measured", "o", "C0", "0.65")
    plot_decay(ax, sw / si, s_inj, ls, rs, delay, nrank, case["periodic"], case["oneway"], "simulated", "x", "C1", "0.82")
    ax.axhline(0.5, color="gray", ls="--", lw=0.8, label="50% of injected delay")
    ax.set_ylabel("t_wait / injected delay")
    if case["oneway"]:
        ax.set_xlabel("downstream distance from delayed rank")
    else:
        ax.set_xlabel("distance from delayed rank (negative = lower ranks)")
    ax.set_title(f"{DISPLAY[case['name']]}: waiting time / injected delay")
    ax.legend(fontsize=8)
    fig.savefig(figdir / "stage4-decay-normalised.png", dpi=140, bbox_inches="tight")
    plt.close(fig)

    win_end = min(nstep, 30)
    for _, s, _ in m_spont + s_spont:
        win_end = max(win_end, min(nstep, s + 3))
    win = list(range(0, win_end))
    fig, axes = plt.subplots(2, 1, figsize=(11, 7), sharex=False)
    tmax_m = timeline(axes[0], meas, nrank, set(win))
    tmax_s = timeline(axes[1], srows, nrank, set(win))
    if m_spont:
        note = ", ".join(f"rank {rk} step {s} ({tc:.3f} s)" for rk, s, tc in m_spont)
        axes[0].text(0.01, 0.02, "spontaneous: " + note, transform=axes[0].transAxes,
                     color="black", fontsize=8,
                     bbox=dict(facecolor="white", edgecolor="cyan", alpha=0.85))
    tmax = max(tmax_m, tmax_s)
    for ax, title in ((axes[0], "Measured (untraced)"), (axes[1], "Simulated")):
        ax.set_xlim(0, tmax)
        ax.set_ylabel("rank")
        ax.set_title(title)
    axes[1].set_xlabel("time from start of step 0 (s), reconstructed from per-step durations")
    axes[0].legend(handles=[
        Patch(facecolor="#4c78a8", label="compute"),
        Patch(facecolor="#f58518", label="injected"),
        Patch(facecolor="#e45756", label="waiting"),
    ], loc="upper right")
    fig.suptitle(f"{DISPLAY[case['name']]}: timeline, steps 0–{win[-1]}")
    fig.savefig(figdir / "stage4-timeline.png", dpi=140, bbox_inches="tight")
    plt.close(fig)

    m_speed = front_timing(meas, case, mi)
    s_speed = front_timing(srows, case, si)
    csv_path = figdir / "stage4_wave.csv"
    with csv_path.open("w", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow([
            "case", "injected_delay_meas_s", "injected_delay_sim_s", "injected_delay_diff_s",
            "wave_speed_meas_ranks_per_step", "wave_speed_sim_ranks_per_step", "wave_speed_diff",
            "ranks_reached_meas", "ranks_reached_sim", "ranks_reached_diff",
            "fall_below_step_meas", "fall_below_step_sim",
            "extra_runtime_meas_s", "extra_runtime_sim_s", "extra_runtime_diff_s",
            "far_rank_minus_meas", "far_wait_minus_meas_s", "far_wait_minus_over_inject_meas",
            "far_rank_plus_meas", "far_wait_plus_meas_s", "far_wait_plus_over_inject_meas",
            "far_rank_minus_sim", "far_wait_minus_sim_s", "far_wait_minus_over_inject_sim",
            "far_rank_plus_sim", "far_wait_plus_sim_s", "far_wait_plus_over_inject_sim",
            "half_decay_dist_minus_meas", "half_decay_dist_plus_meas",
            "half_decay_dist_minus_sim", "half_decay_dist_plus_sim",
            "extra_runtime_over_inject_meas", "extra_runtime_over_inject_sim",
            "threshold_meas_s", "threshold_sim_s",
            "front_ranks_per_s_meas_higher", "front_ranks_per_s_meas_lower",
            "front_ranks_per_s_sim_higher", "front_ranks_per_s_sim_lower",
            "front_steps_per_rank_meas_higher", "front_steps_per_rank_meas_lower",
            "front_steps_per_rank_sim_higher", "front_steps_per_rank_sim_lower",
        ])
        def _fmt(pair, key):
            if not pair:
                return ""
            value = pair[key]
            return "" if value != value else f"{value:.6f}"

        w.writerow([
            case["name"], f"{mi:.9e}", f"{si:.9e}", f"{mi-si:.9e}",
            f"{mspeed:.6f}", f"{sspeed:.6f}", f"{mspeed-sspeed:.6f}",
            len(mreach), len(sreach), len(mreach) - len(sreach),
            "" if mfall is None else mfall, "" if sfall is None else sfall,
            f"{m_extra:.9e}", f"{s_extra:.9e}", f"{m_extra-s_extra:.9e}",
            m_decay["rank_minus"], f"{m_decay['wait_minus']:.9e}", f"{m_decay['wait_minus']/mi:.6f}",
            m_decay["rank_plus"], f"{m_decay['wait_plus']:.9e}", f"{m_decay['wait_plus']/mi:.6f}",
            s_decay["rank_minus"], f"{s_decay['wait_minus']:.9e}", f"{s_decay['wait_minus']/si:.6f}",
            s_decay["rank_plus"], f"{s_decay['wait_plus']:.9e}", f"{s_decay['wait_plus']/si:.6f}",
            m_decay["half_minus"], m_decay["half_plus"],
            s_decay["half_minus"], s_decay["half_plus"],
            f"{m_extra/mi:.6f}", f"{s_extra/si:.6f}",
            f"{thr_m:.9e}", f"{thr_s:.9e}",
            _fmt(m_speed.get("higher"), "ranks_per_s"), _fmt(m_speed.get("lower"), "ranks_per_s"),
            _fmt(s_speed.get("higher"), "ranks_per_s"), _fmt(s_speed.get("lower"), "ranks_per_s"),
            _fmt(m_speed.get("higher"), "steps_per_rank"), _fmt(m_speed.get("lower"), "steps_per_rank"),
            _fmt(s_speed.get("higher"), "steps_per_rank"), _fmt(s_speed.get("lower"), "steps_per_rank"),
        ])

    log = parse_delay_log(base / "results/measured" / case["case"] / "slurm.out")
    tlog = parse_delay_log(base / "results/measured-trace" / case["case"] / "slurm.out")
    sim_first = float([r for r in srows if r["rank"] == delay and r["step"] == 10][0]["t_first"])
    return dict(
        case=case["name"], mi=mi, si=si, mspeed=mspeed, sspeed=sspeed,
        mreach=len(mreach), sreach=len(sreach), mfall=mfall, sfall=sfall,
        m_extra=m_extra, s_extra=s_extra, m_decay=m_decay, s_decay=s_decay,
        thr_m=thr_m, thr_s=thr_s,
        trace_med=statistics.median(diffs), trace_rel=statistics.median(rels),
        log=log, tlog=tlog, sim_first=sim_first, sim_ratio=(si / sim_first if sim_first else None),
        heat_shift=case["heat_shift"],
        figdir=str(figdir),
        m_spont=m_spont, s_spont=s_spont,
        mreach_all=len(mreach_all), sreach_all=len(sreach_all),
        mfall_all=mfall_all, sfall_all=sfall_all,
        meas=meas, sim=srows, m_front=m_speed, s_front=s_speed,
    )


# Time origin of the rank-time maps, and the fit window for the front speed.
COMPARE_XLIM = {
    "triad-icx": (-1.0, 9.0),
    "triad-spr": (-1.0, 7.0),
    "heat-icx": (-1.0, 5.0),
    "pi-icx": (-1.0, 8.0),
    "rtof-icx": (-1.0, 10.0),
}
_COMP_COLOR = "#2a6db0"
_INJ_COLOR = "#e8a317"
_WAIT_COLOR = "#ffffff"
_PLATFORM_COLOR = {"icx": "#1f77b4", "spr": "#d95f02"}
_LEGEND_GREY = "#333333"


def _by_rank(rows):
    by = defaultdict(list)
    for row in rows:
        by[int(row["rank"])].append(row)
    for rank in by:
        by[rank].sort(key=lambda row: int(row["step"]))
    return by


def injection_start(rows, delay):
    """Time when the delayed rank's extra compute begins. Every rank shares the step-0 barrier."""
    clock = 0.0
    for row in _by_rank(rows)[delay]:
        if int(row["step"]) == 10:
            return clock + float(row["t_comp"])
        clock += float(row["t_comp"]) + float(row["t_injected"]) + float(row["t_wait"])
    return clock


def normal_step(rows):
    """Median compute time over the settling steps, the normal step of the front fit."""
    samples = [float(row["t_comp"]) for row in rows if int(row["step"]) < 10 and float(row["t_comp"]) > 0]
    return float(statistics.median(samples)) if samples else float("nan")


def direction_of(case, rank):
    """(name, distance) from the delayed rank. One-way rings use downstream only."""
    delay, nrank = case["delay"], case["ranks"]
    if case["oneway"]:
        # Downstream on these rings is towards lower ranks: 36 -> 35 -> ...
        distance = (delay - rank) % nrank
        return None if distance == 0 else ("lower", distance)
    if case["periodic"]:
        higher = (rank - delay) % nrank
        lower = (delay - rank) % nrank
        if higher == 0:
            return None
        if higher <= lower:
            return ("higher", higher)
        return ("lower", lower)
    if rank > delay:
        return ("higher", rank - delay)
    if rank < delay:
        return ("lower", delay - rank)
    return None


def _front_window(distance, heat_measured=False):
    """Step window of the injected front at this distance, four steps either side."""
    base = 9 if heat_measured else 10
    return base + distance - 4, base + distance + 4


def _largest_wait(steps, distance=None, heat_measured=False):
    if distance is None:
        waits = [float(row["t_wait"]) for row in steps if int(row["step"]) >= 10]
    else:
        lo, hi = _front_window(distance, heat_measured)
        waits = [float(row["t_wait"]) for row in steps if lo <= int(row["step"]) <= hi]
    return max(waits) if waits else 0.0


def _upstream_rank(case):
    return (case["delay"] + 1) % case["ranks"]


def _upstream_wait(rows, case):
    """Largest wait of the upstream neighbour, the rank whose send the delayed rank blocks."""
    steps = _by_rank(rows)[_upstream_rank(case)]
    waits = [float(row["t_wait"]) for row in steps if int(row["step"]) >= 10]
    return max(waits) if waits else 0.0


def _onset(steps, delay_s, origin):
    """Start of the first post-injection wait that exceeds 25% of the delay, relative to the injection."""
    clock = 0.0
    for row in steps:
        comp = float(row["t_comp"])
        injected = float(row["t_injected"])
        wait = float(row["t_wait"])
        if int(row["step"]) >= 10 and wait > 0.25 * delay_s:
            return int(row["step"]), clock + comp + injected - origin
        clock += comp + injected + wait
    return None, None


def front_timing(rows, case, delay_s):
    """Fit wait-onset time against distance.

    Points need distance >= 2, a largest post-injection wait above 25% of the
    delay, and an onset step within four steps of one rank per step. That last
    cut drops a later spontaneous stall from the injected front.
    """
    if not delay_s or delay_s != delay_s:
        return {}
    grouped = _by_rank(rows)
    origin = injection_start(rows, case["delay"])
    step_s = normal_step(rows)
    points = {"higher": [], "lower": []}
    for rank, steps in grouped.items():
        placed = direction_of(case, rank)
        if placed is None:
            continue
        name, distance = placed
        if case["oneway"] and rank == _upstream_rank(case):
            continue
        if distance < 2 or _largest_wait(steps) <= 0.25 * delay_s:
            continue
        step, onset = _onset(steps, delay_s, origin)
        if step is None:
            continue
        if abs(step - (10 + distance - 1)) > 4:
            continue
        points[name].append((distance, onset))
    fitted = {}
    for name, pairs in points.items():
        if len(pairs) < 2:
            continue
        distance = np.array([pair[0] for pair in pairs], dtype=float)
        onset = np.array([pair[1] for pair in pairs], dtype=float)
        slope = float(np.polyfit(distance, onset, 1)[0])
        if slope <= 0:
            continue
        fitted[name] = {
            "ranks_per_s": 1.0 / slope,
            "steps_per_rank": slope / step_s if step_s else float("nan"),
        }
    return fitted


def _segments(steps):
    clock = 0.0
    pieces = []
    for row in steps:
        for key, kind in (("t_comp", "comp"), ("t_injected", "inj"), ("t_wait", "wait")):
            dur = float(row[key])
            if dur <= 0:
                clock += max(dur, 0.0)
                continue
            # Sub-millisecond waits are timer noise; draw them as compute.
            if kind == "wait" and dur < 0.001:
                kind = "comp"
            if pieces and pieces[-1][2] == kind and abs(pieces[-1][0] + pieces[-1][1] - clock) < 1e-12:
                start, prev, _ = pieces[-1]
                pieces[-1] = (start, prev + dur, kind)
            else:
                pieces.append((clock, dur, kind))
            clock += dur
    return pieces


def _draw_rank_map(ax, rows, case, xlim, title):
    colors = {"comp": _COMP_COLOR, "inj": _INJ_COLOR, "wait": _WAIT_COLOR}
    origin = injection_start(rows, case["delay"])
    nrank = case["ranks"]
    ax.set_facecolor("white")
    for rank, steps in _by_rank(rows).items():
        for start, dur, kind in _segments(steps):
            left = start - origin
            if left + dur < xlim[0] or left > xlim[1]:
                continue
            ax.barh(
                rank, dur, left=left, height=1.0, color=colors[kind],
                linewidth=0, edgecolor="none", align="center",
            )
    ax.set_xlim(*xlim)
    span = xlim[1] - xlim[0]
    step = 1.0 if span <= 6.0 else 2.0
    ticks = [xlim[0]]
    value = 0.0
    while value < xlim[1] - 1e-9:
        if value > xlim[0] + 1e-9:
            ticks.append(value)
        value += step
    if abs(ticks[-1] - xlim[1]) > 1e-9:
        ticks.append(xlim[1])
    ax.set_xticks(ticks)
    ax.set_ylim(nrank - 0.5, -0.5)
    tick = 20 if nrank > 72 else 10
    ax.set_yticks(list(range(0, nrank, tick)))
    ax.set_ylabel("MPI rank", fontsize=10)
    ax.set_xlabel("Time from start of injected delay [s]", fontsize=10)
    ax.set_title(title, fontsize=11)
    ax.tick_params(labelsize=9)
    ax.grid(False)


def _idle_series(rows, case, delay_s):
    series = {"higher": [], "lower": []}
    for rank, steps in _by_rank(rows).items():
        placed = direction_of(case, rank)
        if placed is None:
            continue
        name, distance = placed
        if distance == 0:
            continue
        if case["oneway"] and rank == _upstream_rank(case):
            continue
        series[name].append((distance, _largest_wait(steps, distance)))
    return series


def _panel_letter(ax, letter):
    ax.text(
        -0.14, 1.08, letter, transform=ax.transAxes,
        fontsize=12, fontweight="bold", va="bottom", ha="left", clip_on=False,
    )


def plot_comparison(bundles, out_path):
    """One row per platform: measured map, simulated map, idle period vs distance."""
    from matplotlib.lines import Line2D
    from matplotlib.patches import Patch

    nrows = len(bundles)
    figsize = (10.0, 7.0) if nrows > 1 else (10.0, 4.6)
    fig, axes = plt.subplots(nrows, 3, figsize=figsize, squeeze=False)
    letters = "abcdef"
    legend_handles = []
    for row, bundle in enumerate(bundles):
        case = bundle["case_meta"]
        xlim = COMPARE_XLIM[case["name"]]
        platform = "SPR" if case["case"] == "spr" else "ICX"
        nrank = case["ranks"]
        color = _PLATFORM_COLOR[case["case"]]
        _draw_rank_map(
            axes[row, 0], bundle["meas"], case, xlim,
            f"{platform}, {nrank} ranks: measured",
        )
        _draw_rank_map(
            axes[row, 1], bundle["sim"], case, xlim,
            f"{platform}, {nrank} ranks: simulated",
        )
        ax = axes[row, 2]
        measured = _idle_series(bundle["meas"], case, bundle["mi"])
        simulated = _idle_series(bundle["sim"], case, bundle["si"])
        if case["oneway"]:
            styles = (("lower", "o", "downstream"),)
        else:
            styles = (("higher", "o", "higher ranks"), ("lower", "s", "lower ranks"))
        for name, marker, direction in styles:
            if measured[name]:
                xs, ys = zip(*sorted(measured[name]))
                ax.plot(
                    xs, ys, linestyle="-", marker=marker, color=color,
                    markerfacecolor=color, markeredgecolor=color,
                    markersize=3.5, linewidth=1.2, markevery=4,
                )
            if simulated[name]:
                xs, ys = zip(*sorted(simulated[name]))
                ax.plot(
                    xs, ys, linestyle="--", marker=marker, color=color,
                    markerfacecolor="none", markeredgecolor=color,
                    markersize=3.5, linewidth=1.2, markevery=4,
                )
            if row == 0:
                legend_handles.append(Line2D(
                    [0], [0], color=_LEGEND_GREY, linestyle="-", marker=marker,
                    markerfacecolor=_LEGEND_GREY, markersize=3.5, linewidth=1.2,
                    label=f"Measured, {direction}",
                ))
                legend_handles.append(Line2D(
                    [0], [0], color=_LEGEND_GREY, linestyle="--", marker=marker,
                    markerfacecolor="none", markeredgecolor=_LEGEND_GREY,
                    markersize=3.5, linewidth=1.2,
                    label=f"Simulated, {direction}",
                ))
        idle_vals = [wait for series in (measured, simulated) for pairs in series.values() for _, wait in pairs]
        if case["oneway"]:
            m_up = _upstream_wait(bundle["meas"], case)
            s_up = _upstream_wait(bundle["sim"], case)
            ax.plot(
                [-1], [m_up], linestyle="none", marker="D", color=color,
                markerfacecolor=color, markeredgecolor=color, markersize=5,
            )
            ax.plot(
                [-1], [s_up], linestyle="none", marker="D", color=color,
                markerfacecolor="none", markeredgecolor=color, markersize=5,
            )
            idle_vals.extend([m_up, s_up])
            if row == 0:
                legend_handles.append(Line2D(
                    [0], [0], color=_LEGEND_GREY, linestyle="none", marker="D",
                    markerfacecolor=_LEGEND_GREY, markeredgecolor=_LEGEND_GREY,
                    markersize=5, label="Upstream neighbour (send back-pressure)",
                ))
            ax.set_xlabel("Downstream distance from delayed rank\n(towards lower ranks)", fontsize=10)
            ax.set_xlim(-2.5, case["ranks"] - 0.5)
        else:
            ax.set_xlabel("Distance from delayed rank", fontsize=10)
        ax.set_ylabel("Idle period [s]", fontsize=10)
        top = max(idle_vals) * 1.1 if idle_vals else 1.0
        ax.set_ylim(0, top)
        ax.set_title("Idle period shrinks as the wave travels", fontsize=11)
        ax.tick_params(labelsize=9)
        ax.grid(False)
    for index, ax in enumerate(axes.flat):
        _panel_letter(ax, letters[index])
    if legend_handles:
        # Place the legend in an empty corner of the first idle panel.
        # Triad ICX stays above ~2 s, so the lower left is empty. Heat stays
        # above ~1.2 s after the neighbour ranks, so the lower right is empty.
        # One-way legends carry a long upstream label, so they sit below the panel.
        if bundles[0]["case_meta"]["oneway"]:
            legend = axes[0, 2].legend(
                handles=legend_handles, fontsize=8, loc="upper center",
                bbox_to_anchor=(0.5, -0.32), ncol=1, frameon=True, framealpha=0.92,
            )
        else:
            legend_loc = {
                "triad-icx": "lower left",
                "heat-icx": "lower right",
            }[bundles[0]["case_meta"]["name"]]
            legend = axes[0, 2].legend(
                handles=legend_handles, fontsize=9, loc=legend_loc,
                frameon=True, framealpha=0.92,
            )
        for text in legend.get_texts():
            text.set_color(_LEGEND_GREY)
    fig.legend(
        handles=[
            Patch(facecolor=_COMP_COLOR, edgecolor="none", label="Compute"),
            Patch(facecolor=_INJ_COLOR, edgecolor="none", label="Injected delay"),
            Patch(facecolor=_WAIT_COLOR, edgecolor="#888888", label="Idle"),
        ],
        loc="upper center", ncol=3, frameon=False, fontsize=9,
        bbox_to_anchor=(0.5, 1.02),
    )
    fig.tight_layout(rect=(0.02, 0.0, 1.0, 0.94))
    if bundles[0]["case_meta"]["oneway"]:
        fig.subplots_adjust(bottom=0.28)
    fig.savefig(out_path, dpi=300, bbox_inches="tight")
    plt.close(fig)


def main():
    here = Path(__file__).resolve().parents[1].name
    done = []
    for case in CASES:
        if case["demo"] != here:
            continue
        r = analyze(case)
        r["case_meta"] = case
        done.append(r)
        print("CASE", r["case"])
        print("  inject meas/sim", r["mi"], r["si"], "sim/25first", r["sim_ratio"])
        print("  speed", r["mspeed"], r["sspeed"], "reach", r["mreach"], r["sreach"], "fall", r["mfall"], r["sfall"])
        print("  extra", r["m_extra"], r["s_extra"])
        print("  decay meas", r["m_decay"])
        print("  decay sim", r["s_decay"])
        print("  extra/inject", r["m_extra"]/r["mi"], r["s_extra"]/r["si"])
        print("  trace", r["trace_med"], r["trace_rel"])
        print("  delaylog", r["log"])
        print("  tracelog", r["tlog"])
        print("  spontaneous meas", r["m_spont"], "sim", r["s_spont"])
        print("  all-wait reach/fall", r["mreach_all"], r["sreach_all"], r["mfall_all"], r["sfall_all"])
        print("  front meas", r["m_front"])
        print("  front sim", r["s_front"])
    if not done:
        return
    if here == "1_triad":
        out = DEMO / "1_triad" / "stage4-idlewave" / "figures" / "stage4-idlewave-comparison.png"
    else:
        out = Path(done[0]["figdir"]) / "stage4-idlewave-comparison.png"
    plot_comparison(done, out)
    print("comparison", out)


if __name__ == "__main__":
    main()
