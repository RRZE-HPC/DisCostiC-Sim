# Ray tracing + optical flow demo

Validates DisCostiC against a measured MPI ray-tracing and optical-flow (multigrid) solver on Fritz Ice Lake-SP, `-O3` / AVX-512. Simulations use `RTOF4` with two ECM parts, `part1 = RT` and `part2 = OF`.

Suite overview: [`../README.md`](../README.md).

**Measured bench:** `shared/rt-of-bench/` (`bin/ray-tracing-optical-flow-base`).
**Simulation ECM:** `nodelevel/configs/RT.cfg` and `nodelevel/configs/OF.cfg`.

| Item | Value |
|------|--------|
| Application | Ray tracing (compute-bound) and optical flow / multigrid (memory-bound) |
| DisCostiC kernel | `RTOF4` |
| Default workload | MG 9, supersampling 2, `sinPrefactor = 0`, `dt = 1e-5`, `mgIterations = 10`, inner `numTimeSteps = 4` |

## Stages

| Stage | What it checks | Platforms |
|------:|----------------|-----------|
| 1 | ECM model and measured wall | ICX socket · ICX tpn=1 |
| 2 | One timestep, 10 untimed warm-up steps plus 20 scored steps (slowest-rank mean) | ICX socket · ICX tpn=1 · ICX node fill |
| 3 | Cost versus repetition count | 100 / 1 000 / 10 000, socket and tpn=1 |
| 4 | Idle-wave delay | ICX, 1 node × 72 ranks (trace in Intel Trace Analyzer) |
| 5 | Strong and weak scaling | 1 / 2 / 4 / 8 nodes |

## Layout

```
4_raytracing-opticalflow/
├── shared/
│   ├── rt-of-bench/             # measured solver and Makefile
│   └── scripts/                 # build, measured helpers, DisCostiC, traces
├── stage1-ecm-modeling/
├── stage2-single-timestep/
├── stage3-multi-timestep/
├── stage4-idlewave/
├── stage5-scaling/
├── generate_figures.py
├── setup_output_dirs.sh
└── run_job_chain.py
```

## Run

```bash
cd demo/4_raytracing-opticalflow/
bash setup_output_dirs.sh
module load intel/2023.2.1 intelmpi/2021.16.0 python git cmake likwid
bash shared/scripts/build_benchmark.sh

python3 run_job_chain.py --dry-run --stages 1,2,3,4,5
python3 run_job_chain.py --stages 1,2,3,4,5
python3 run_job_chain.py --slurm-deps --stages 1,2,3,4,5
python3 generate_figures.py --stages 1,2,3,4,5
```

Submit SLURM jobs from inside `demo/4_raytracing-opticalflow/`. The chain skips steps whose artifacts already verify. Use `--force` to re-run them. `--slurm-deps` submits that same order with Slurm `afterok` dependencies and exits. It does not re-check artifacts after each job. Job ids are written to `chain-logs/last-submission.txt`.

### Measured command line

```text
ray-tracing-optical-flow-base \
  {NUM_MG_LEVELS} {SUPERSAMPLING} {NUM_MG} {TIMESTEP} \
  {NUM_TIMESTEP} {REPETITIONS} {PRINT_IMG} {OFFSET} {SIN_PREFACTOR}
```

Demo jobs use `9 2 10 0.00001 4 <REPS> 0 0.625 0.0`. Stage 5 uses 100 outer repetitions. Strong scaling keeps MG = 9. Weak scaling raises MG with node count (9, then 10, 11, 12) and stops at 8 nodes.

Stage 2 keeps the same method as the other demos: 10 untimed warm-up repetitions and 20 scored repetitions, and `wall_seconds` is the slowest rank's mean. A 300-repetition diagnostic (after those 10 untimed reps) showed this is not a pipeline that needs `n` repetitions to fill. The start-up slowdown lasts about 10 steps at 2, 8 and 36 cores. Settling is longer at 18 and 54 cores, where the Stage 2 value sits 14% and 10% above the settled tail (8 cores: 6%). The socket case, 36 cores, matches its settled slowest-rank mean (0.517 s vs 0.519 s). A slow upward creep appears only with many ranks (+6% within 300 reps at 36 cores, in the same direction as the +10% Stage 3 drift from 100 to 10 000 reps). At 72 cores, steps 232–274 jump to about 2 s. The last repetition is about 17% slower because the ring drains, which adds under 1% to a 20-step mean.

`shared/scripts/measured_common.sh` sets `I_MPI_ASYNC_PROGRESS=1` only for single-node jobs with at most 36 ranks per node. One-rank-per-node jobs and 72-rank jobs leave it unset.

### Simulation

- RT is compute-bound (`T_ECM` about 161.21 cycles per cache line). OF is memory-bound (`T_ECM = 6942`, `T_36ECM = 773.13`). `Scaling_cores = inf` turns off the multi-core bandwidth shrink for this full-grid-per-rank pattern.
- `N` is the optical-flow loop (`nxOF × nyOF`). `Nsteps` is the ray-tracing loop (`nxRT × nyRT`). Weak simulations use the same MG grids as the measurement; they do not scale the grid linearly with nodes.
- `RTOF4` scales only the ray-tracing factor with socket occupancy. Isend and Irecv both use `Nsteps × 8` bytes.
- The measured stage-4 trace is a separate job (`jobs/measured-trace/icx.sh`) and does not write the scoring TSV.

## Stage 4 idle wave

Stage 4 compares one injected delay in the measured RT+OF run and in the DisCostiC simulation. It does not score wall time or Mpix/s. The scoring measurement is not traced. The measured trace is a separate job.

The delayed rank is 36, at repetition 10, on 72 ranks and 110 repetitions. After the first ray-trace frame, that rank keeps doing extra ray traces until the injected time is at least 25 times its own median first-frame ray-trace time over repetitions 0–9. `RTOF_IDLEWAVE_MULT=25` keeps that meaning. `RTOF_IDLEWAVE_TARGET_S`, if set, replaces the target with a fixed time in seconds and is off by default. The job log records the target, the achieved `t_injected`, the extra-frame count, and the time for the first 25 extra ray traces. Ray tracing is compute-bound, so those 25 frames take about 25 times the normal first-frame time.

The simulation sets `idlewave=1`, `which_rank=36`, `at_timestep=10`, and `number_of_processes=72`. The MPI world is 73, with the coordinator overcommitted. DisCostiC adds 25 times the first RT operation.

`t_comp` is the ray-trace and optical-flow time in the repetition. `t_injected` is the extra ray-trace time. `t_wait` is the rest of the repetition. A rank is on the wave when `t_wait` exceeds 20% of that run's injected delay. The measured wave travels toward decreasing rank.

Figures in `stage4-idlewave/figures/`: `stage4-wait-heatmap.png`, `stage4-wavefront.png`, `stage4-decay.png`, `stage4-decay-normalised.png`, `stage4-timeline.png`, and `stage4-idlewave-comparison.png`. The comparison figure draws the measured and simulated rank-time maps (compute blue, injected delay amber, idle white) and the largest post-injection wait against downstream distance. `stage4_wave.csv` adds `front_ranks_per_s_{meas,sim}_lower` and `front_steps_per_rank_{meas,sim}_lower` for that fit. The wave travels downstream, towards lower ranks (distance at least 2, wait above 25% of that side's delay; the slope is divided by the median compute time of steps 0–9). The higher-rank columns are empty on this one-way ring.

Every rank leaves an `MPI_Barrier` immediately before repetition 0, so the timeline starts every rank at time 0. `MPI_WTIME_IS_GLOBAL` is 1 on this Intel MPI; start times are not compared across ranks. `stage4_wave.csv` holds the comparison numbers.

Finding, model split, medians over repetitions 0–9. Measured per-frame times come from the scratch run that logs `RTOF_FRAME_TIMING`; those repetitions are before the delay. Simulated durations are the RT and OF events in `rtof-idlewave.dms`.

| Operation | Measured median | Simulated duration |
|-----------|----------------:|-------------------:|
| RT frame | 0.0820 s | 0.0201 s |
| OF frame | 0.0465 s | 0.0963 s |

The measured first RT frame is about four times the simulated RT duration, and the measured OF frame is about half the simulated OF duration. The simulated idle-wave delay is 25 times the simulated RT duration, 0.503 s, while the measured delay is 2.125 s.

Same-delay check. One untraced measured run used rank 36, repetition 10, 110 repetitions, and `RTOF_IDLEWAVE_TARGET_S=0.503`, the simulated delay. The achieved injected time was 0.572 s. That measured wave travelled 14 ranks at 1 rank/step. The simulation with the same 0.503 s delay did not propagate past the neighbour. The raw output of that check stays outside the repo. Two candidate causes are the RT/OF duration split and the measured blocking receive versus the simulator communication model. This check does not decide between them.

Main result, from `stage4_wave.csv` of the traced run, for the Stage 4 pair with each side's own delay. The traced wave travels at about 1 rank/step, reaches 45 ranks, and falls below the threshold on step 53 (the untraced run reached 37 ranks and fell below the threshold on step 46). The farthest traced front wait is 0.569 s at rank 64, 0.268 of the 2.119 s delay, and it first drops below 50% of the delay at distance 37 (untraced farthest wait 0.464 s at rank 0, 0.219 of 2.125 s, half-decay distance 32). The simulated wave reaches 1 rank and does not travel. Extra runtime is indicative: 0.385 s traced, 18.1% of the 2.119 s delay, and 0.800 s untraced, 37.7% of the 2.125 s delay, against 0.444 s simulated. Speed, reach and decay are the comparison. Rank 8's compute time jumps to 1.870 s at step 69 and starts a spontaneous wave; the untraced run's spontaneous wave was rank 19 at step 64. Spontaneous 1.6–2.0 s stalls were seen on ranks 19/20 on two different nodes (f0378, f0563). Rank 37's wait at repetition 10 is upstream back-pressure.

The measured benchmark and `RTOF4` use the same one-way ring. The measured repetition includes the image map; the simulator timestep is RT and OF.

```bash
module load intel-itac/2022.4.0
traceanalyzer stage4-idlewave/results/simulated/icx/rtof-idlewave.single.stf
traceanalyzer stage4-idlewave/results/measured-trace/icx/rtof-idlewave-measured.single.stf
```

## How results are read

Scoring uses wall time. Simulated wall is the max-rank `runtime [s]` in pass-2. Measured wall is `wall_seconds` in the stage TSV. If a config appears more than once, the last row wins.

```
wall_err = (sim − meas) / meas
```

Rates in [`../metrics.py`](../metrics.py) use that same wall. Mpix/s adds both kernels' pixels.

| Metric | Formula |
|--------|---------|
| Mpix/s | `(N + Nsteps) × nreps / wall / 1e6`, with `nxOF = 2^(MG−1) + 2` and `nxRT = nxOF × supersampling` |
| Strong efficiency | `T(1) / (n · T(n))` from the combined wall |
| Weak efficiency | `T(1) / T(n)` from the combined wall |
| Rate error | `(sim − meas) / meas` on the combined wall |

Recorded wall error on ICX, `-O3`:

| Config | Wall error |
|--------|------------|
| Stage 2 tpn=1 / socket | about +3.8% / −10.1% |
| Stage 3 tpn=1, 100–10 000 | about +3.9% to −0.9% |
| Stage 3 socket, 100–10 000 | about −5.6% to −13.1% |
| Stage 4 | about −11.4% |
| Stage 5 strong, 1–8 nodes | about −9.5% to +1.0% |
| Stage 5 weak, 2–8 nodes | about −25% to −37% |

## Large simulator files

A simulation writes a Chrome trace (`.dms`) and can convert the `.avt` event log into an ITAC `.single.stf`. Stage 4 keeps all three: the idle-wave figures read the `.dms`, and the `.stf` files are what ITAC opens. Every other stage deletes that job's `.dms` after a successful run, once the pass-2 log is present, and skips the STF conversion. A failed job deletes nothing. Files left by earlier runs are not removed.

`python3 run_job_chain.py --keep-dms` keeps the `.dms` for every simulation that run submits. `--keep-stf` converts and keeps the `.avt` and `.stf` as well. Stage 4 keeps them either way.

One job by hand, from this directory:

```bash
sbatch --export=NONE,DISCOSTIC_KEEP_DMS=1,DISCOSTIC_KEEP_STF=1 stage2-single-timestep/jobs/simulated/icx-socket-1.sh
```

## Figures

Node fill uses the socket image at 1, 2, 4, 6, 8, 10, 12, 14, 16, 18, 36, 54 and 72 cores. Figures: `stage2-single-timestep/figures/stage2-nodefill-icx-{wall,mpix}.png` and `stage2-nodefill-icx.csv`.

`generate_figures.py` reads the files below. Each metric is its own PNG. Stage 2 draws one panel per platform. Stage 3 draws wall or rate lines with `|% error|` on a second axis. Stage 5 annotates that error on the lines; the y-axis starts at 0 except for efficiency, and node ticks are powers of two. Stage 4 writes the idle-wave figures; the STF files open in Intel Trace Analyzer.

Stage 1 ECM terms are read from `nodelevel/configs/RT.cfg` and `nodelevel/configs/OF.cfg`. If either file is missing, the script uses `stage2-single-timestep/results/simulated/icx-socket-1/RT_ecm.cfg` or `OF_ecm.cfg`. With the current tree those copies match the `nodelevel` files. `T_ECM = max(T_comp, data path)`.

| Output | Measured | Simulated |
|--------|----------|-----------|
| `stage1-ecm-modeling/figures/stage1-ecm-breakdown.png`, `stage1-measured-*.png`, `stage1_ecm_data.csv` | `results/measured/stage1-measured.tsv` | `nodelevel/configs/RT.cfg` and `OF.cfg` |
| `stage2-single-timestep/figures/stage2-{wall,mpix}.png`, `stage2_data.csv` | `results/measured/stage2-measured-1.tsv` | pass-2 `runtime [s]` |
| `stage3-multi-timestep/figures/stage3-{wall,mpix}.png`, `stage3_data.csv` | `results/measured/stage3-measured.tsv` | pass-2 `runtime [s]` |
| `stage4-idlewave/figures/stage4-{wait-heatmap,wavefront,decay,decay-normalised,timeline,idlewave-comparison}.png`, `stage4_wave.csv` | `results/measured-trace/icx/step_timing.csv` | `results/simulated/icx/step_timing.csv` from the `.dms` |
| Stage 4 traces | `results/measured-trace/icx/rtof-idlewave-measured.single.stf` | `results/simulated/icx/rtof-idlewave.single.stf` |
| `stage5-scaling/figures/stage5-{wall,mpix,efficiency}.png`, `stage5-{strong,weak}-{wall,mpix,efficiency}.png`, `stage5_scaling_wall.csv` | `results/measured/stage5-measured.tsv` | pass-2 `runtime [s]` |

Stage 5 also writes one PNG per series (`stage5-{strong,weak}-<metric>.png`). CSV columns include `wall_err_pct` and `rate_err_pct`. Paths above are relative to the stage directory unless they start with `nodelevel/`.
