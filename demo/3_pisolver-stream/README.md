# Pi solver + STREAM demo

Validates DisCostiC against a measured two-kernel MPI run on Fritz Ice Lake-SP, `-O3` / AVX-512: a Pi solver (`DIVIDE`), then STREAM Triad, then a one-way ring (tag 1, 200000 doubles). The DisCostiC kernel is `test/PITRIADLBL.hpp`.

Suite overview: [`../README.md`](../README.md).

**Measured bench:** `shared/pisolver-triad-bench/` (`bin/plain-mpi`). Job configs for the benchmark are under `shared/pisolver-triad-bench/configs/`.
**Simulation:** hand ECM in `nodelevel/configs/DIVIDE.cfg` and `STREAM.cfg`. Do not edit those files. Demo DisCostiC configs are under each stage’s `configs/`.

Defaults: `Nsteps = 3600000000`, `N = 1360000000`, scalar `0.41`, `penalty = 0`, `part1 = DIVIDE`, `part2 = STREAM`. Weak stage 5 scales `Nsteps` and `N` with the node count.

## Stages

| Stage | What it checks | Platforms |
|------:|----------------|-----------|
| 1 | ECM model and measured wall | ICX socket · ICX tpn=1 |
| 2 | One timestep, 10 untimed warm-up steps plus 20 scored steps (slowest-rank mean) | ICX socket · ICX tpn=1 · node fill |
| 3 | Cost versus iteration count | 100 / 1 000 / 10 000 iterations, socket and tpn=1 |
| 4 | Idle-wave delay | ICX, 1 node × 72 ranks (trace in Intel Trace Analyzer) |
| 5 | Strong and weak scaling | 1 / 2 / 4 / 8 / 16 / 32 nodes |

Stage 2 also fills one ICX node at 1, 2, 4, 6, 8, 10, 12, 14, 16, 18, 36, 54 and 72 cores, with the socket problem size held fixed. Figures: `stage2-single-timestep/figures/stage2-nodefill-icx-{wall,gflops,gb}.png` and `stage2-nodefill-icx.csv`.

## Layout

```
3_pisolver-stream/
├── shared/
│   ├── pisolver-triad-bench/    # measured MPI binary and configs
│   └── scripts/                 # build, measured helpers, DisCostiC, traces
├── stage1-ecm-modeling/
├── stage2-single-timestep/
├── stage3-multi-timestep/
├── stage4-idlewave/
├── stage5-scaling/
├── setup_output_dirs.sh
├── run_job_chain.py
└── generate_figures.py
```

## Simulator requirements

Two behaviors in the DisCostiC tree are required for this kernel to finish:

1. **10 000 timesteps.** `PITRIADLBL` issues two compute operations per timestep. On `SEND`, the simulator must set `computingProcessesCount` back to the remaining compute-rank count, and the per-rank buffer must be at least `max(2000, COMPCount + 1)`. Otherwise the 10 000-step jobs stop after about 2000 steps (`src/DisCosTiC.cpp`).
2. **tpn=1.** The ring sends in one direction. A receive with `task_per_node = 1` needs the reverse internode edge (`include/AST.hpp`, `src/DisCosTiC.cpp`). Rebuild with `make -C build discostic` after either change.

## Run

```bash
cd demo/3_pisolver-stream/
bash setup_output_dirs.sh
module load intel/2023.2.1 intelmpi/2021.16.0 python git cmake likwid
bash shared/scripts/build_benchmark.sh

python3 run_job_chain.py --dry-run --stages 1,2,3,4,5
python3 run_job_chain.py --stages 1,2,3,4,5
python3 run_job_chain.py --slurm-deps --stages 1,2,3,4,5
python3 generate_figures.py --stages 1,2,3,4,5
```

Submit SLURM jobs from inside `demo/3_pisolver-stream/`. The chain skips steps whose artifacts already verify. Use `--force` to re-run them. `--slurm-deps` submits that same order with Slurm `afterok` dependencies and exits. It does not re-check artifacts after each job. Job ids are written to `chain-logs/last-submission.txt`.

Optional full-node test, not part of the chain:

```bash
# sbatch stage2-single-timestep/jobs/measured/icx-onenode.sh
# sbatch stage2-single-timestep/jobs/simulated/icx-onenode-1.sh
```

## Stage 4 idle wave

Stage 4 compares one injected delay in the measured Pi+STREAM run and in the DisCostiC simulation. It does not score wall time, GFlop/s, or GB/s. The scoring measurement is not traced. The measured trace is a separate job.

The delayed grid rank is 36, at step 10, on 72 ranks and 110 steps. After the normal Pi solve, that rank keeps doing extra Pi solves until the injected time is at least 25 times its own median Pi-solve time over steps 0–9. `PI_IDLEWAVE_MULT=25` keeps that meaning. The Pi solve is compute-bound, so 25 extra solves take 25 times the normal Pi-solve time. The job log records the target, the achieved `t_injected`, the extra-solve count, and the time for the first 25 extra solves.

The simulation sets `idlewave=1`, `which_rank=36`, `at_timestep=10`, and `number_of_processes=72`. The MPI world is 73, with the coordinator overcommitted. DisCostiC adds 25 times the first compute operation, which is the Pi solve.

`t_comp` is the Pi solve plus the STREAM triad. `t_injected` is the extra Pi time. `t_wait` is the rest of the step. A rank is on the wave when `t_wait` exceeds 20% of that run's injected delay. The wave travels toward decreasing rank.

Figures in `stage4-idlewave/figures/`: `stage4-wait-heatmap.png`, `stage4-wavefront.png`, `stage4-decay.png`, `stage4-decay-normalised.png`, `stage4-timeline.png`, and `stage4-idlewave-comparison.png`. The comparison figure draws the measured and simulated rank-time maps (compute blue, injected delay amber, idle white) and the largest post-injection wait against downstream distance. `stage4_wave.csv` adds `front_ranks_per_s_{meas,sim}_lower` and `front_steps_per_rank_{meas,sim}_lower` for that fit. The wave travels downstream, towards lower ranks (distance at least 2, wait above 25% of that side's delay; the slope is divided by the median compute time of steps 0–9). The higher-rank columns are empty on this one-way ring.

The timeline covers steps 0–29. Every rank leaves an `MPI_Barrier` immediately before step 0, so the timeline starts every rank at time 0. `MPI_WTIME_IS_GLOBAL` is 1 on this Intel MPI; start times are not compared across ranks. `stage4_wave.csv` holds the comparison numbers, including wait at the farthest-reached rank divided by the injected delay and the distance where peak wait first drops below 50% of the injected delay.

Main result, from `stage4_wave.csv` of the traced run. With the same injected delay, wave speed, reach, and decay agree between measurement and simulation. The traced wave travels at 1 rank/step, reaches 32 ranks, and falls below the threshold on step 41 (simulation: 32 ranks, step 42; the untraced run reached 33 ranks and fell below the threshold on step 42). The farthest traced wait is 0.521 s, 0.248 of the 2.098 s delay (untraced 0.450 s, 0.214 of 2.098 s). It first drops below 50% of the delay at distance 18 (simulation distance 21; untraced distance 20). Extra runtime is indicative: 0.228 s traced, 10.9% of the delay, and 0.197 s untraced, 9.4% of the delay, against 0.135 s simulated, 6.5% of the 2.079 s delay. The Pi solve is compute-bound. This traced run has no spontaneous stall.

The measured benchmark runs STREAM and then the Pi solve. The simulator kernel runs the Pi solve first. The delay is injected after the Pi solve in both.

```bash
module load intel-itac/2022.4.0
traceanalyzer stage4-idlewave/results/simulated/icx/pitriadlbl-idlewave.single.stf
traceanalyzer stage4-idlewave/results/measured-trace/icx/pitriadlbl-idlewave-measured.single.stf
```

## How results are read

Scoring uses wall time. Simulated wall is the max-rank `runtime [s]` under `FULL APPLICATION PERFORMANCE (for all ranks):` in `slurm-discostic-pass2.out`. Measured wall is `wall_seconds` in the stage TSV. If a config appears more than once, the last row wins.

```
wall_err = (sim − meas) / meas
```

Rates in [`../metrics.py`](../metrics.py) use that same wall. GFlop/s adds both kernels' flop counts. GB/s is the STREAM traffic of the whole run.

| Metric | Formula |
|--------|---------|
| GFlop/s | `(2 × N + Nsteps) × ntimes / wall / 1e9` |
| GB/s | `4 × 8 × N × ntimes / wall / 1e9` (two loads, one store, one write-allocate) |
| Strong efficiency | `T(1) / (n · T(n))` from the combined wall |
| Weak efficiency | `T(1) / T(n)` from the combined wall |
| Rate error | `(sim − meas) / meas`. GFlop/s and GB/s share it, because both use the combined wall |

Recorded wall error on ICX, `-O3` (optional onenode included):

| Stage | Wall error |
|------:|------------|
| 2 | tpn=1 about +2.8%; socket about +1.9%; optional onenode about −0.6% |
| 3 | tpn=1 about +2.7% to +3.2%; socket about +1.7% to +1.9% |
| 4 | about −5.5% |
| 5 | 1–8 nodes about ±4%; strong 16/32 about −29% / −76%; weak 16/32 about −1.2% |

## Large simulator files

A simulation writes a Chrome trace (`.dms`) and can convert the `.avt` event log into an ITAC `.single.stf`. Stage 4 keeps all three: the idle-wave figures read the `.dms`, and the `.stf` files are what ITAC opens. Every other stage deletes that job's `.dms` after a successful run, once the pass-2 log is present, and skips the STF conversion. A failed job deletes nothing. Files left by earlier runs are not removed.

`python3 run_job_chain.py --keep-dms` keeps the `.dms` for every simulation that run submits. `--keep-stf` converts and keeps the `.avt` and `.stf` as well. Stage 4 keeps them either way.

One job by hand, from this directory:

```bash
sbatch --export=NONE,DISCOSTIC_KEEP_DMS=1,DISCOSTIC_KEEP_STF=1 stage2-single-timestep/jobs/simulated/icx-socket-1.sh
```

## Figures

`generate_figures.py` reads the files below. Each metric is its own PNG. Stage 2 draws one panel per platform. Stage 3 draws wall or rate lines with `|% error|` on a second axis. Stage 5 annotates that error on the lines; the y-axis starts at 0 except for efficiency, and node ticks are powers of two. Stage 4 writes the idle-wave figures; the STF files open in Intel Trace Analyzer.

Stage 1 ECM terms are read from `nodelevel/configs/DIVIDE.cfg` and `nodelevel/configs/STREAM.cfg`. If either file is missing, the script uses `stage2-single-timestep/results/simulated/icx-socket-1/DIVIDE_ecm.cfg` or `STREAM_ecm.cfg`. With the current tree those copies match the `nodelevel` files. `T_ECM = max(T_comp, data path)`.

| Output | Measured | Simulated |
|--------|----------|-----------|
| `stage1-ecm-modeling/figures/stage1-ecm-breakdown.png`, `stage1-measured-*.png`, `stage1_ecm_data.csv` | `results/measured/stage1-measured.tsv` | `nodelevel/configs/DIVIDE.cfg` and `STREAM.cfg` |
| `stage2-single-timestep/figures/stage2-{wall,gflops,gb}.png`, `stage2_data.csv` | `results/measured/stage2-measured-1.tsv` | pass-2 `runtime [s]` |
| `stage3-multi-timestep/figures/stage3-{wall,gflops,gb}.png`, `stage3_data.csv` | `results/measured/stage3-measured.tsv` | pass-2 `runtime [s]` |
| `stage4-idlewave/figures/stage4-{wait-heatmap,wavefront,decay,decay-normalised,timeline,idlewave-comparison}.png`, `stage4_wave.csv` | `results/measured-trace/icx/step_timing.csv` | `results/simulated/icx/step_timing.csv` from the `.dms` |
| Stage 4 traces | `results/measured-trace/icx/pitriadlbl-idlewave-measured.single.stf` | `results/simulated/icx/pitriadlbl-idlewave.single.stf` |
| `stage5-scaling/figures/stage5-{wall,gflops,gb,efficiency}.png`, `stage5-{strong,weak}-{wall,gflops,gb,efficiency}.png`, `stage5_scaling_wall.csv` | `results/measured/stage5-measured.tsv` | pass-2 `runtime [s]` |

Stage 5 also writes one PNG per series (`stage5-{strong,weak}-<metric>.png`). CSV columns include `wall_err_pct` and `rate_err_pct`. GFlop/s and GB/s share `rate_err_pct`. Paths above are relative to the stage directory unless they start with `nodelevel/`.
