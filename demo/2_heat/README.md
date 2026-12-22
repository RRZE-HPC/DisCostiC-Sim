# HEAT Jacobi 2D demo

Validates DisCostiC against a measured MPI Jacobi 2D stencil (vertical 1D decomposition, top and bottom halo exchange) on Fritz Ice Lake-SP, `-O3` / AVX-512, MPI only.

Suite overview: [`../README.md`](../README.md).

**Kernel:** `test/HEAT_FILE.hpp` (Kerncraft kernel `nodelevel/kernels/heat.c`).
**Measured bench:** `shared/benchmarks/heat.c` — `heat <global_dim_y> <global_dim_x> <iterations>`.

## Stages

| Stage | What it checks | Platforms |
|------:|----------------|-----------|
| 1 | ECM model and measured wall | ICX socket · ICX tpn=1 |
| 2 | One timestep, 10 untimed warm-up steps plus 20 scored steps (slowest-rank mean) | ICX socket · ICX tpn=1 · node fill |
| 3 | Cost versus iteration count | 100 / 1 000 / 10 000 iterations, socket and tpn=1 |
| 4 | Idle-wave delay | ICX, 1 node × 72 ranks (trace in Intel Trace Analyzer) |
| 5 | Strong and weak scaling | 1 / 2 / 4 / 8 / 16 / 32 nodes × 72 ranks |

Stage 2 also fills one ICX node at 1, 2, 4, 6, 8, 10, 12, 14, 16, 18, 36, 54 and 72 cores, with the socket grid held fixed. Figures: `stage2-single-timestep/figures/stage2-nodefill-icx-{wall,gf,gb}.png` and `stage2-nodefill-icx.csv`.

### Grid

| Quantity | Value | Role |
|----------|-------|------|
| `dim_x` | 16384 | One halo row is 128 KiB |
| `dim_y` | 92160 | Divisible by 36 and 72 |
| Two grids | about 24.2 GB | `2 * dim_x * dim_y * 8` bytes |
| Stage 5 strong | same `(dim_x, dim_y)` | More ranks, fewer local rows |
| Stage 5 weak | `dim_y` grows with nodes | Local rows stay constant; `dim_x` stays fixed |

Stage 2 sets `number_of_processes` to the measured rank count. The simulation launches one extra coordinator rank on that allocation. Stages 3–5 still set `number_of_processes = measured ranks − 1` (socket 35, full node 71, and 575 / 1151 / 2303 at 8 / 16 / 32 nodes).

## Layout

```
2_heat/
├── shared/benchmarks/heat.c
├── shared/scripts/                  # build, measured helpers, DisCostiC, traces
├── stageN-*/configs/                # O3, penalty = 0
├── stageN-*/configs-penalty/        # cases with |wall error| > 5%; simulation only
├── stageN-*/jobs/measured/
├── stageN-*/jobs/measured-trace/    # stage 4 trace only; does not write the TSV
├── stageN-*/jobs/simulated/
├── stageN-*/jobs/simulated-penalty/
├── stageN-*/results/measured/       # shared by base and penalty figures
├── stageN-*/results/measured-trace/
├── stageN-*/results/simulated/
├── stageN-*/results/simulated-penalty/
├── stageN-*/figures/                # measured vs base simulation
├── stageN-*/figures-penalty/        # measured vs base vs penalty, where calibrated
├── calibrate_penalties.py
├── generate_figures.py
├── setup_output_dirs.sh
└── run_job_chain.py
```

Penalty is simulator-only: `HEAT_FILE.hpp` adds `penalty` nanoseconds to each timestep. Measured jobs are not duplicated. Stage 4 has no penalty simulation. The stage-4 trace job writes `.stf` only and is not the source of `wall_seconds`.

## Stage 4 idle wave

Stage 4 compares one injected delay in the measured Heat run and in the DisCostiC simulation. It does not score wall time, MLUP/s, GF/s, or GB/s.

The delayed rank is 36, at step 10, on 72 ranks and 80 steps. Before that step's halo exchange, the rank keeps doing extra relaxes until the injected time is at least 25 times its own median relax time over steps 0–9. `HEAT_IDLEWAVE_MULT=25` keeps that meaning. The job log records the target, the achieved `t_injected`, the extra-relax count, and how long the first 25 extra relaxes took. Heat is memory-bound, so those 25 relaxes take less than 25 times the normal relax time.

The simulation sets `idlewave=1`, `which_rank=36`, `at_timestep=10`, and `number_of_processes=72`. The MPI world is 73, with the coordinator overcommitted. DisCostiC adds 25 times the first compute operation.

`t_comp` is the relax time. `t_injected` is the extra relax time. `t_wait` is the time from the end of one relax to the start of the next, excluding the next step's injected relaxes. A rank is on the wave when `t_wait` exceeds 20% of that run's injected delay.

The measured wait appears one step earlier than the simulated wait. The measured benchmark exchanges the halo and then relaxes, so the delayed rank stalls its neighbours on the exchange of the injection step, and that stall is recorded on the previous step. The data are not shifted.

Main result, from `stage4_wave.csv` of the traced run. With the same injected delay, wave speed, reach, and decay agree between measurement and simulation. Extra total runtime does not. The traced extra runtime is 0.062 s, 2.9% of the 2.125 s delay, and the untraced run was 0.036 s, 1.7% of 2.123 s. The simulated extra runtime is 0.461 s, 22.3% of the 2.064 s delay. Speed, reach and decay are the comparison; the extra-runtime share is indicative. Ranks recovering from the wait get more memory bandwidth. The model does not include that.

The injected wave reaches 71 ranks and travels at 1 rank/step. It falls below the threshold on step 45 traced and step 46 simulated. The farthest traced waits are 1.279 s at rank 0 and 1.319 s at rank 71, 0.602 and 0.621 of the delay. The farthest simulated waits are 1.212 s and 1.271 s, 0.587 and 0.616 of the delay. The front-passing wait never drops below 50% of the delay. This run has no spontaneous wave.

Figures in `stage4-idlewave/figures/`: `stage4-wait-heatmap.png`, `stage4-wavefront.png`, `stage4-decay.png`, `stage4-decay-normalised.png`, `stage4-timeline.png`, and `stage4-idlewave-comparison.png`. The comparison figure draws the measured and simulated rank-time maps (compute blue, injected delay amber, idle white) and the largest post-injection wait against distance. Higher ranks are circles and lower ranks are squares. `stage4_wave.csv` adds `front_ranks_per_s_{meas,sim}_{higher,lower}` and `front_steps_per_rank_{meas,sim}_{higher,lower}`: the inverse slope of wait-onset time versus distance, for distances of at least 2 where the wait exceeds 25% of that side's delay, and that slope divided by the median compute time of steps 0–9.

When the timing log is on, every rank leaves an `MPI_Barrier` immediately before step 0, so the timeline starts every rank at time 0. `MPI_WTIME_IS_GLOBAL` is 1 on this Intel MPI. Logged start times are kept only for debugging and are not compared across ranks.

The measured kernel and `HEAT_FILE` use the same open chain. The order differs: the measurement exchanges and then relaxes; the simulator kernel computes and then exchanges.

```bash
module load intel-itac/2022.4.0
traceanalyzer stage4-idlewave/results/simulated/icx/heat-idlewave.single.stf
traceanalyzer stage4-idlewave/results/measured-trace/icx/heat-idlewave-measured.single.stf
```

## Run

```bash
cd demo/2_heat/
bash setup_output_dirs.sh
module load intel/2023.2.1 intelmpi/2021.16.0 python git cmake likwid
# fallback: intel/2025.2.0 intelmpi/2021.16.0

python3 run_job_chain.py --dry-run --stages 1,2,3,4,5
python3 run_job_chain.py --stages 1,2,3,4,5
python3 run_job_chain.py --slurm-deps --stages 1,2,3,4,5
python3 generate_figures.py --stages 1,2,3,4,5
```

Submit SLURM jobs from inside `demo/2_heat/`. The chain runs the base campaign (`penalty = 0`), then `calibrate_penalties.py`, then penalty simulations for pairs listed in `penalty_active.tsv`. Use `--force` to re-run a step that already verifies. `--slurm-deps` submits that same order with Slurm `afterok` dependencies and exits, including penalty calibration as a one-task job between the base campaign and the penalty simulations. It does not re-check artifacts after each job. Job ids are written to `chain-logs/last-submission.txt`.

Job time limits use a 10-minute floor. When a previous run of the same job took more than 5 minutes, `--time` is twice that elapsed time.

## How results are read

Scoring uses wall time. Simulated wall is the max-rank `runtime [s]` under `FULL APPLICATION PERFORMANCE (for all ranks):` in `slurm-discostic-pass2.out`. Measured wall is `wall_seconds` in the stage TSV. If a config appears more than once, the last row wins.

```
wall_err = (sim − meas) / meas
```

Rates in [`../metrics.py`](../metrics.py) use that same wall (not LIKWID counters):

| Metric | Formula |
|--------|---------|
| MLUP/s | `dim_x × dim_y × ntimes / wall / 1e6` |
| GF/s | `5 × updates / wall / 1e9` |
| GB/s | `32 × updates / wall / 1e9` |
| Strong efficiency | `T(1) / (n · T(n))` |
| Weak efficiency | `T(1) / T(n)` |
| Rate error | `−wall_err / (1 + wall_err)` |

### Penalty

[`calibrate_penalties.py`](calibrate_penalties.py) writes [`penalty_active.tsv`](penalty_active.tsv) and the matching `configs-penalty/*.cfg` files:

```
if |(sim − meas) / meas| > 0.05:
    penalty_ns = (meas − sim) / ntimes × 1e9
```

A negative penalty means the base simulation was slower than the measurement. Chain steps whose `(stage, config)` pair is absent from `penalty_active.tsv` are skipped. Socket stages 2 and 3 stay inside 5% and have no penalty jobs. The active pairs, base error, and penalty are listed in that TSV. The penalty re-simulation is what `figures-penalty/` plots. A uniform per-timestep add matches wall time; it does not by itself explain a change in parallel efficiency.

## Large simulator files

A simulation writes a Chrome trace (`.dms`) and can convert the `.avt` event log into an ITAC `.single.stf`. Stage 4 keeps all three: the idle-wave figures read the `.dms`, and the `.stf` files are what ITAC opens. Every other stage deletes that job's `.dms` after a successful run, once the pass-2 log is present, and skips the STF conversion. A failed job deletes nothing. Files left by earlier runs are not removed.

`python3 run_job_chain.py --keep-dms` keeps the `.dms` for every simulation that run submits. `--keep-stf` converts and keeps the `.avt` and `.stf` as well. Stage 4 keeps them either way.

One job by hand, from this directory:

```bash
sbatch --export=NONE,DISCOSTIC_KEEP_DMS=1,DISCOSTIC_KEEP_STF=1 stage2-single-timestep/jobs/simulated/icx-socket-1.sh
```

## Figures

`generate_figures.py` reads the files below. Each metric is its own PNG.

Stage 1 ECM terms come from `stage2-single-timestep/results/simulated/icx-socket-1/HEAT_FILE_ecm.cfg`, then the stage-3 copy of that file, then `nodelevel/configs/HEAT_FILE.cfg`. A built-in fallback is used only if none of those files exist. `T_ECM = max(T_comp, data path)`.

`figures/` is measured versus the base simulation. `figures-penalty/` adds the penalty simulation on calibrated cases and omits it otherwise. Stage 2 draws one panel per platform (simulation, measurement, and an error box). Stage 3 draws wall or rate lines with `|% error|` on a second axis. Stage 5 annotates that error on the lines. Y-axes start at 0 except efficiency. Stage 4 writes the idle-wave figures; the STF files open in Intel Trace Analyzer.

| Output | Measured | Simulated |
|--------|----------|-----------|
| `stage1-ecm-modeling/figures/stage1-ecm-breakdown.png`, `stage1-measured-wall.png`, `stage1_ecm_data.csv` | `results/measured/stage1-measured.tsv` | ECM file order above |
| `stage2-single-timestep/figures/stage2-{wall,mlup,gf,gb}.png`, `stage2_data.csv` | `results/measured/stage2-measured-1.tsv` | `results/simulated/<cfg>/slurm-discostic-pass2.out` |
| `stage2-single-timestep/figures-penalty/stage2-{wall,mlup,gf,gb}.png`, `stage2_data.csv` | same TSV | base pass-2, plus `results/simulated-penalty/<cfg>/` when present |
| `stage3-multi-timestep/figures/stage3-{wall,mlup,gf,gb}.png`, `stage3_data.csv` | `results/measured/stage3-measured.tsv` | `results/simulated/<cfg>/` |
| `stage3-multi-timestep/figures-penalty/stage3-{wall,mlup,gf,gb}.png`, `stage3_data.csv` | same TSV | base pass-2 plus `results/simulated-penalty/` |
| `stage4-idlewave/figures/stage4-{wait-heatmap,wavefront,decay,decay-normalised,timeline,idlewave-comparison}.png`, `stage4_wave.csv` | `results/measured-trace/icx/step_timing.csv` | `results/simulated/icx/step_timing.csv` from the `.dms` |
| Stage 4 traces | `results/measured-trace/icx/heat-idlewave-measured.single.stf` | `results/simulated/icx/heat-idlewave.single.stf` |
| `stage5-scaling/figures/stage5-{wall,mlup,gf,gb,efficiency}.png`, `stage5-{strong,weak}-{wall,mlup,gf,gb,efficiency}.png`, `stage5_scaling_wall.csv` | `results/measured/stage5-measured.tsv` | `results/simulated/<name>/` |
| `stage5-scaling/figures-penalty/stage5-{wall,mlup,gf,gb,efficiency}.png`, `stage5-{strong,weak}-{wall,mlup,gf,gb,efficiency}.png`, `stage5_scaling_wall.csv` | same TSV | base plus `results/simulated-penalty/` |

Stage 5 also writes one PNG per series (`stage5-{strong,weak}-<metric>.png`), in `figures/` and in `figures-penalty/`. CSV columns include `wall_err_pct` and `rate_err_pct`. Paths above are relative to the stage directory.
