# STREAM Triad demo

Validates DisCostiC against a measured MPI STREAM Triad with a closed-ring exchange on Fritz Ice Lake-SP and Sapphire Rapids, `-O3` / AVX-512, MPI only. Stages 2 and 3 also compare `-O1`.

Suite overview: [`../README.md`](../README.md).

**Kernel:** `test/STREAM_FILE.hpp`.
**Measured bench:** `shared/benchmarks/mpi_stream_bench_comm.c` — `mpi_stream_bench_comm <N_total> <ntimes>`.

## Stages

| Stage | What it checks | Platforms |
|------:|----------------|-----------|
| 1 | ECM model and measured wall | ICX socket · ICX tpn=1 · SPR socket |
| 2 | One timestep, 10 untimed warm-up steps plus 20 scored steps (slowest-rank mean) | ICX socket · ICX tpn=1 · SPR socket · node fill |
| 3 | Cost versus iteration count | 100 / 1 000 / 10 000 iterations, same platforms |
| 4 | Idle-wave delay | ICX 1 node × 72 ranks · SPR 1 node × 104 ranks |
| 5 | Strong and weak scaling | ICX 1–32 nodes · SPR 1–8 nodes (`spr1tb` allows at most 8) |

Stage 2 also fills one ICX node (1, 2, 4, 6, 8, 10, 12, 14, 16, 18, 36, 54, 72 cores) and one SPR node (1, 2, 4, 6, 8, 10, 12, 13, 26, 39, 52, 65, 78, 91, 104 cores). The problem size stays at the socket size. Figures: `stage2-single-timestep/figures/stage2-nodefill-{icx,spr}-{wall,gflops,gb}.png` and `stage2-nodefill-{icx,spr}.csv`.

Build flags for the measured bench:

```
-O3 -fno-alias -xCORE-AVX512 -qopt-zmm-usage=high
```

The `-O1` binaries use the same flags with `-O1`.

## Layout

```
1_triad/
├── shared/benchmarks/mpi_stream_bench_comm.c
├── shared/scripts/                  # build, measured helpers, DisCostiC, traces, figures
├── stageN-*/configs/                # -O3
├── stageN-*/configs-o1/             # stages 2–3
├── stageN-*/jobs/measured/
├── stageN-*/jobs/measured-o1/       # stages 2–3
├── stageN-*/jobs/measured-trace/    # stage 4 trace only; does not write the scoring TSV
├── stageN-*/jobs/simulated/
├── stageN-*/jobs/simulated-o1/
├── stageN-*/results/measured/
├── stageN-*/results/measured-o1/
├── stageN-*/results/measured-trace/
├── stageN-*/results/simulated/
├── stageN-*/results/simulated-o1/
├── stageN-*/figures/                # -O3 measurement vs -O3 simulation
├── stageN-*/figures-o1/             # stages 2–3, including -O1
├── setup_output_dirs.sh
└── run_job_chain.py
```

## Run

```bash
cd demo/1_triad/
bash setup_output_dirs.sh
module load intel/2023.2.1 intelmpi/2021.16.0 python git cmake likwid
# fallback: intel/2025.2.0 intelmpi/2021.16.0

python3 run_job_chain.py --dry-run --stages 1,2,3,4,5
python3 run_job_chain.py --stages 1,2,3,4,5
python3 run_job_chain.py --slurm-deps --stages 1,2,3,4,5
python3 shared/scripts/generate_figures.py --stages 1,2,3,4,5
```

Submit SLURM jobs from inside `demo/1_triad/`. The chain runs `-O3`, then `-O1` for stages 2–3, then stages 4 and 5. Use `--force` to re-run a step that already verifies. `--slurm-deps` submits that same order with Slurm `afterok` dependencies and exits. It does not re-check artifacts after each job. Job ids are written to `chain-logs/last-submission.txt`.

Job time limits use a 10-minute floor. When a previous run of the same job took more than 5 minutes, `--time` is twice that elapsed time. The stage-4 measured trace job is 20 minutes. Stage 5 trace conversion is capped at 180 seconds so it does not exhaust the scoring job.

## How results are read

Scoring uses wall time. Simulated wall is the max-rank `runtime [s]` under `FULL APPLICATION PERFORMANCE (for all ranks):` in `slurm-discostic-pass2.out`. The figure script uses pass-2 when that file exists. Measured wall is `wall_seconds` in the stage TSV. If a config appears more than once, the last row wins.

```
wall_err = (sim − meas) / meas
```

Rates in [`../metrics.py`](../metrics.py) use that same wall (not LIKWID counters):

| Metric | Formula |
|--------|---------|
| GFlop/s | `2 × N × ntimes / wall / 1e9` |
| GB/s | `4 × 8 × N × ntimes / wall / 1e9` (two loads, one store, one write-allocate) |
| Strong efficiency | `T(1) / (n · T(n))` |
| Weak efficiency | `T(1) / T(n)` |
| Rate error | `−wall_err / (1 + wall_err)` |

`-O1` has its own measured and simulated jobs. `figures-o1/` scores those walls the same way and records `wall_err_o1_pct` and `rate_err_o1_pct` beside the `-O3` columns.

## Stage 4 idle wave

Stage 4 compares one injected delay in the measured STREAM run and in the DisCostiC simulation. It does not score wall time, GFlop/s, or GB/s.

The delayed rank is 36 on ICX (72 ranks, 80 steps) and 52 on SPR (104 ranks, 90 steps). The delay is injected at step 10, after that step's STREAM triad and before the halo. The delayed rank keeps doing extra STREAM triads until the injected time is at least 25 times its own median STREAM time over steps 0–9. `STREAM_IDLEWAVE_MULT=25` keeps that meaning. The job log records the target, the achieved `t_injected`, the number of extra triads, and how long the first 25 extra triads took. On this memory-bound kernel those 25 triads take less than 25 times the normal STREAM time, because the other ranks are waiting and the delayed rank has the memory bus to itself.

The simulation sets `idlewave=1`, `which_rank`, and `at_timestep=10`. DisCostiC adds a delay of 25 times the first compute operation. `number_of_processes` is 72 or 104; the MPI world is one larger and the coordinator is overcommitted.

Per rank and step, `t_comp` is the STREAM time, `t_injected` is the extra STREAM time on the delayed rank at step 10, and `t_wait` is the halo time. A rank is on the wave when `t_wait` exceeds 20% of that run's injected delay. `stage4_wave.csv` records the injected delay, wave speed, ranks reached, the step where the front falls below the threshold, extra runtime, the wait at the farthest-reached rank in each direction divided by the injected delay, and the distance at which peak wait first drops below 50% of the injected delay.

Figures, under `stage4-idlewave/figures/icx/` and `figures/spr/`:

- `stage4-wait-heatmap.png`: waiting time by rank and step, measured beside simulated.
- `stage4-wavefront.png`: front distance from the delayed rank versus step.
- `stage4-decay.png`: peak wait versus distance from the delayed rank, with the 50% lines.
- `stage4-decay-normalised.png`: the same waits divided by that side's injected delay.
- `stage4-timeline.png`: compute, injected work, and waiting. Each rank starts at time 0 because every rank leaves an `MPI_Barrier` immediately before step 0. `MPI_WTIME_IS_GLOBAL` is 1 on this Intel MPI, but logged `MPI_Wtime` start times are not used: they are not compared across ranks. The ICX timeline runs through step 42 so the spontaneous wave is visible.
- `stage4-idlewave-comparison.png` in `figures/` (ICX and SPR together): measured and simulated rank-time maps, and the largest post-injection wait against distance. Compute is blue, the injected delay is amber, and idle time is white. Higher ranks are circles and lower ranks are squares.

`stage4_wave.csv` adds the front speed in each direction. `front_ranks_per_s_{meas,sim}_{higher,lower}` is the inverse slope of wait-onset time versus distance, fitted where the distance is at least 2 and the wait exceeds 25% of that side's delay. `front_steps_per_rank_{meas,sim}_{higher,lower}` is that slope divided by the median compute time of steps 0–9.

Main result, from `stage4_wave.csv` of the traced run. With the same injected delay, wave speed and reach agree between measurement and simulation. Extra total runtime does not. On ICX the traced extra runtime is 0.102 s, 2.6% of the 3.905 s delay (the untraced run was 0.488 s, 12.5% of 3.918 s). The simulated extra runtime is 0.814 s, 22.3% of the 3.646 s delay. On SPR the traced extra runtime is 0.027 s, 1.0% of the 2.792 s delay (untraced 0.058 s, 2.1% of 2.786 s). The simulated extra runtime is 1.263 s, 44.9% of the 2.812 s delay. Ranks recovering from the wait get more memory bandwidth. The model does not include that.

Wave metrics use only the front connected to the delayed rank at step 10. On the traced ICX rerun that front reaches 71 ranks at 1 rank/step and falls below the threshold on step 46, the same step as the simulation. The farthest traced wait is 2.446 s, 0.626 of the delay (the previous traced run, with a stall on the front, was 3.949 s, 1.001 of the delay; the untraced farthest wait was 2.422 s, 0.618). SPR has no spontaneous stall: farthest waits are 0.622 s and 0.600 s, 0.223 and 0.215 of the delay, and the front-passing wait drops below 50% at distance 27. Speed, reach and decay are the comparison; the extra-runtime share is indicative (traced ICX 2.6% and SPR 1.0%, untraced ICX 12.5% and SPR 2.1%). Spontaneous 1.6–2.0 s stalls were seen on ranks 19/20 on two different nodes (f0378, f0563).

The measured kernel and `STREAM_FILE` both use a periodic two-way halo.

```bash
module load intel-itac/2022.4.0
traceanalyzer stage4-idlewave/results/simulated/icx/stream-triad-idlewave.single.stf
traceanalyzer stage4-idlewave/results/measured-trace/icx/stream-triad-idlewave-measured.single.stf
traceanalyzer stage4-idlewave/results/simulated/spr/stream-triad-idlewave-spr.single.stf
traceanalyzer stage4-idlewave/results/measured-trace/spr/stream-triad-idlewave-spr-measured.single.stf
```

Stage 5 measured SPR jobs that hold the large triad (1-node strong, and every weak size) request 200 GB.

## Large simulator files

A simulation writes a Chrome trace (`.dms`) and can convert the `.avt` event log into an ITAC `.single.stf`. Stage 4 keeps all three: the idle-wave figures read the `.dms`, and the `.stf` files are what ITAC opens. Every other stage deletes that job's `.dms` after a successful run, once the pass-2 log is present, and skips the STF conversion. A failed job deletes nothing. Files left by earlier runs are not removed.

`python3 run_job_chain.py --keep-dms` keeps the `.dms` for every simulation that run submits. `--keep-stf` converts and keeps the `.avt` and `.stf` as well. Stage 4 keeps them either way.

One job by hand, from this directory:

```bash
sbatch --export=NONE,DISCOSTIC_KEEP_DMS=1,DISCOSTIC_KEEP_STF=1 stage2-single-timestep/jobs/simulated/icx-socket-1.sh
```

## Figures

`shared/scripts/generate_figures.py` reads the files below. Each metric is its own PNG. Stage 5 writes separate ICX and SPR figures so the 32-node ICX axis is not mixed with the 8-node SPR axis.

Stage 1 ECM terms come from the live `STREAM_FILE_ecm.cfg` next to the stage-2 simulation:

- `-O3` ICX: `stage2-single-timestep/results/simulated/icx-socket-1/STREAM_FILE_ecm.cfg`
- `-O3` SPR: `stage2-single-timestep/results/simulated/spr-socket-1/STREAM_FILE_ecm.cfg`
- `-O1` ICX and SPR: the same names under `results/simulated-o1/`

Built-in ECM tables are used only if those files are missing. `T_ECM = max(T_comp, data path)`.

| Stage | Layout | Measured TSV | Simulated wall |
|------:|--------|--------------|----------------|
| 1 | ICX tpn=1 is 36 nodes; ICX and SPR socket are 1 node | `stage1-ecm-modeling/results/measured/stage1-measured.tsv` | ECM files above |
| 2 | `icx-tpn1-1`, `icx-socket-1`, `spr-socket-1` | `stage2-single-timestep/results/measured/stage2-measured-1.tsv` and `measured-o1/` | `results/simulated{,-o1}/<cfg>/slurm-discostic-pass2.out` |
| 3 | same layouts × 100 / 1 000 / 10 000 iterations | `stage3-multi-timestep/results/measured/stage3-measured.tsv` and `measured-o1/` | `results/simulated{,-o1}/<platform>-<ntimes>/slurm-discostic-pass2.out` |
| 4 | ICX 1×72 · SPR 1×104 | `stage4-idlewave/results/measured/stage4-measured.tsv` | `results/simulated/{icx,spr}/slurm-discostic-pass2.out` |
| 5 ICX | 1, 2, 4, 8, 16, 32 nodes | `stage5-scaling/results/measured/stage5-measured.tsv` | `results/simulated/{strong,weak}-icx-<N>node/slurm-discostic-pass2.out` |
| 5 SPR | 1, 2, 4, 8 nodes | same TSV (`strong-spr-*`, `weak-spr-*`) | `results/simulated/{strong,weak}-spr-<N>node/slurm-discostic-pass2.out` |

| Output | Measured | Simulated |
|--------|----------|-----------|
| `stage1-ecm-modeling/figures/stage1-ecm-*.png`, `stage1-measured-wall.png`, `stage1_ecm_data.csv` | `stage1-measured.tsv` | the four `STREAM_FILE_ecm.cfg` files above |
| `stage2-single-timestep/figures/stage2-{wall,gflops,gb}.png`, `stage2_data.csv` | `stage2-measured-1.tsv` | `simulated/<cfg>/slurm-discostic-pass2.out` |
| `stage2-single-timestep/figures-o1/stage2-{wall,gflops,gb}.png`, `stage2_data.csv` | `-O3` TSV and `measured-o1/stage2-measured-1.tsv` | `simulated/` and `simulated-o1/` pass-2 |
| `stage3-multi-timestep/figures/stage3-{wall,gflops,gb}.png`, `stage3_data.csv` | `stage3-measured.tsv` | `simulated/<cfg>/slurm-discostic-pass2.out` |
| `stage3-multi-timestep/figures-o1/stage3-{wall,gflops,gb}.png`, `stage3_data.csv` | `-O3` TSV and `measured-o1/stage3-measured.tsv` | `simulated/` and `simulated-o1/` pass-2 |
| `stage4-idlewave/figures/stage4-idlewave-comparison.png`, `figures/{icx,spr}/stage4-{wait-heatmap,wavefront,decay,decay-normalised,timeline}.png`, `stage4_wave.csv` | `results/measured-trace/{icx,spr}/step_timing.csv` | `results/simulated/{icx,spr}/step_timing.csv` from the `.dms` |
| Stage 4 traces | `measured-trace/{icx,spr}/*-measured.single.stf` | `simulated/{icx,spr}/*.single.stf` |
| `stage5-scaling/figures/stage5-{icx,spr}-{wall,gflops,gb,efficiency}.png`, `stage5_scaling_wall.csv` | `stage5-measured.tsv` | `simulated/{strong,weak}-{icx,spr}-<N>node/slurm-discostic-pass2.out` |

Stage 5 also writes one PNG per series (`stage5-{strong,weak}-{icx,spr}-<metric>.png`). Stage 2 and 3 likewise write per-platform PNGs. CSV columns include `wall_err_pct` and `rate_err_pct`. Stage 4 writes the idle-wave figures above; the STF files open in Intel Trace Analyzer.
