# Collectives demo

Validates DisCostiC MPI collectives against Intel MPI Benchmarks (IMB) on Fritz Ice Lake-SP. The kernel is `test/STREAM_COLLECTIVE.hpp` (STREAM plus one collective). This demo compares simulated collective duration with IMB for four algorithms, and reports the per-rank simulator output at 64 KB.

Suite overview: [`../README.md`](../README.md).

## What this demo leaves out

- Algorithm survey, idle-wave / cb-he-bench experiments, synchronization cost, non-blocking collectives, neighbourhood collectives.
- Collectives other than binomial Bcast, ring Bcast, binomial Reduce, and recursive-doubling Allreduce.
- More than one timestep (`collective_mode = 1` forces a single timestep).
- More than 72 ranks. Hard limit: `collective_data_storage[72][2]` in `src/DisCosTiC.cpp`.
- Stage 2 traces (ITAC). Those configs, jobs, and results were removed.

## Stages

| Stage | What it checks | Placement |
|------:|----------------|-----------|
| 1 | Collective duration versus IMB, four algorithms, two simulated placements | IMB: 1 node × 72 ranks. Simulation tpn36: 2 nodes × 36. Simulation tpn72: 1 node × 72. |

## Software versions

This demo uses:

| Side | Modules | Why |
|------|---------|-----|
| Measured (IMB) | `intel/2023.2.1` + `intelmpi/2021.10.0` | IMB-MPI1 from that module reports Intel MPI Benchmarks 2021.6. |
| Simulated (DisCostiC) | existing shared `./discostic`, built with `intel/2023.2.1` + `intelmpi/2021.16.0` | The simulator’s MPI version does not change the simulated collective times. This demo does not rebuild DisCostiC. |

Kerncraft compiles the STREAM kernel with `-O3 -fno-alias -xCORE-AVX512 -qopenmp -qopt-zmm-usage=high`. The simulation uses the shared `./discostic` build (`-O3 -w`).

If `./discostic` is missing, build it from the repository root before running the chain:

```bash
module load intel/2023.2.1 intelmpi/2021.16.0 cmake
ln -sfn STREAM_COLLECTIVE.hpp test/P2P.hpp
cmake -S . -B build
make -C build discostic
```

The build must compile `test/STREAM_COLLECTIVE.hpp`. If `./discostic` already exists, this demo does not rebuild it. `run_job_chain.py` records `sha256sum ./discostic` in `chain-logs/discostic.sha256` at submission. Each simulation job compares the binary with that file and aborts on a mismatch. `--dry-run` prints the checksum it would record. `chain-logs/` is not committed.

Each job log records the modules loaded on that side.

## Algorithms

Intel MPI 2021.10 / 2021.16 developer-reference IDs (the same first IDs as the current jobs). `impi_info -v` on Fritz prints only the ID range, not the names.

| Case | DisCostiC | Job setting |
|------|-----------|-------------|
| Broadcast, binomial | `collective_type=0`, `collective_algorithm=0` | `I_MPI_ADJUST_BCAST=1` |
| Broadcast, ring | `collective_type=0`, `collective_algorithm=1` | `I_MPI_ADJUST_BCAST=3` |
| Reduce, binomial | `collective_type=1`, `collective_algorithm=0` | `I_MPI_ADJUST_REDUCE=2` |
| Allreduce, recursive doubling | `collective_type=2`, `collective_algorithm=0` | `I_MPI_ADJUST_ALLREDUCE=1` |

Ring Bcast uses the non-topology-aware ring (ID 3). Topology-aware ring is ID 6.

## Placement and LogGP

Two simulated configurations per algorithm, `number_of_processes = 72` (72 workers plus the coordinator):

| Case suffix | `task_per_node` | Simulated nodes | LogGP level used by the size table | Role |
|-------------|----------------:|----------------:|-------------------------------------|------|
| `tpn36` | 36 | 2 | inter-node (`numRanks > task_per_node`) | Primary configuration. |
| `tpn72` | 72 | 1 | inter-chip (`numRanks > 36` cores/socket and `numRanks <= task_per_node`) | Same node and rank placement as IMB. |

tpn36: 2 nodes × 36 ranks, inter-node LogGP (primary configuration). tpn72: 1 node × 72 ranks, inter-chip LogGP, same placement as IMB.

IMB runs over shared memory on one node. The collective model has no shared-memory parameter set, so neither tpn36 nor tpn72 matches the measurement placement.

Simulation world size is 73. tpn36 jobs request 2 nodes and 73 tasks. tpn72 jobs request 1 node, 72 tasks, and `--overcommit` for the coordinator.

## Measured IMB settings

Pinning and MPI environment:

```
I_MPI_PIN_PROCESSOR_LIST=0-71
I_MPI_PIN=1
I_MPI_PIN_DOMAIN=core
I_MPI_DEBUG=5
I_MPI_PMI_LIBRARY=/usr/lib64/libpmi2.so
I_MPI_HYDRA_BOOTSTRAP=slurm
```

plus the `I_MPI_ADJUST_<OP>` ID from the table above. `--cpu-freq=2400000-2400000:performance` is passed to `srun`. `#SBATCH --cpu-freq` has no effect.

IMB options: `-npmin 72 -iter 10000 -iter_policy dynamic -warm_up on -msglen shared/sizes.txt`. `-root_shift on` for Bcast and Reduce, `off` for Allreduce.

Sizes: 1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024 KB.

Five repeat runs per algorithm, one Slurm job per repeat. Official value per size = mean over repeats of `t_min`, `t_avg`, `t_max`. Repeats stay in the case folder as `imb-run1.out` … `imb-run5.out`, plus `imb-summary.tsv`. `I_MPI_DEBUG=5` output is kept in the job log so pinning and the algorithm ID can be checked.

## Measurement notes

Measured with intelmpi 2021.10.0 and the default fabric: libfabric provider `mlx`, tuning file `tuning_skx_shm-ofi.dat`. Demo jobs do not set `I_MPI_FABRICS` or `I_MPI_COLL_INTRANODE`.

Scratch checks, not demo results, were run once each under `$WORK/discostic-imb-checks/`. The raw outputs stay outside `demo/`. Settings and key numbers:

| Check | Setting | Result used here |
|------:|---------|------------------|
| Reduce / Allreduce | `I_MPI_COLL_INTRANODE=pt2pt`, same ADJUST IDs | Same algorithm path as the demo. A single pt2pt run is not always inside the min–max of the 5 demo repeats. The largest gaps from the demo means are Reduce 4 KB max, 2.51 µs against 2.37 µs (6.1 %), and Allreduce 1024 KB min, 5220.90 µs against 4928.96 µs (5.9 %). Reduce 1024 KB: demo 851.83 / 976.06 µs, pt2pt 854.08 / 966.12 µs. |
| Bcast binomial / ring | `I_MPI_COLL_INTRANODE=pt2pt`, ADJUST 1 and 3 | Agree with the demo within run-to-run variation, ≤ 1.2 %. Ring matches the repeat spread at every checked size. Binomial 64 KB min is 40.40 µs against a demo mean of 40.10 µs (+0.75 %). Binomial 1024 KB max is 1032.46 µs against a demo mean of 1020.63 µs (+1.2 %). |
| Allreduce | `I_MPI_FABRICS=shm`, ADJUST=1 | `I_MPI_ADJUST_ALLREDUCE=1` is not applied below 16 KB: 1 KB is 5.68 / 8.00 µs, close to the library default, not the measured mean 23.52 / 30.57 µs. |
| Allreduce | intelmpi 2021.16.0, ADJUST=1 | Recursive doubling is 4557–8782 µs min at 1–8 KB. Not used by this demo. |
| Allreduce | `I_MPI_SHM_EAGER_THRESHOLD=4096`, ADJUST=1 | The 16 KB drop stays at 16 KB (29.15 / 43.61 µs). |

With and without `I_MPI_COLL_INTRANODE=pt2pt`, the four demo measurements follow the same curves. Bcast agrees within ≤ 1.2 %. Reduce and Allreduce agree within about 6 % of the demo means. The demo therefore measures the point-to-point algorithms the simulator models.

Do not set `I_MPI_FABRICS=shm`: with it, `I_MPI_ADJUST_ALLREDUCE=1` is not applied below 16 KB. intelmpi 2021.16 recursive-doubling Allreduce is 4.5–9.8 ms at 1–8 KB and is not used.

IMB Allreduce drops at 16 KB: recursive doubling grows to 128 µs at 8 KB and drops to 29 µs at 16 KB. The drop persists with `I_MPI_COLL_INTRANODE=pt2pt`, so it is not the SHM collective threshold, and it persists with `I_MPI_SHM_EAGER_THRESHOLD=4096`, so it is not the SHM eager threshold. The cause is not identified.

A rank-scaling check (IMB with 2–72 ranks at 4 KB) confirmed that I_MPI_ADJUST_BCAST=3 runs a ring: its time roughly doubles when the rank count doubles, while ID 1 (binomial) grows with log2 of the rank count. The same holds with intelmpi 2021.7.0.

## Model notes

LogGP stage time is `L + o + m · max(g, G)` for messages of at most `eagerLimit = 65535` bytes, and `L + o + m / bandwidth` above that. The switch is between 32 KB (32768 B, eager) and 64 KB (65536 B, already rendezvous).

The per-rank values (the `collective_bytes` run) take the eager limit from the inter-cluster network file. With `heteregeneous = 0` that file is not loaded, so the limit is 0 and every message is rendezvous. The size table uses 65535 from the selected LogGP level. Both agree at `collective_bytes = 65536` (used here). Keep `collective_bytes` > 65535 until the simulator is fixed.

Undocumented constants in the code, left unchanged:

- Reduce: `γ = 0.001 × message size` per stage.
- Allreduce: per-rank delay = `0.1 × stage time × rank offset`.

Binomial trees have `ceil(log2(72)) = 7` stages. Collectives always use LogGP; `comm_model` only affects point-to-point messages, and this kernel has none. The configs set `comm_model = 0`. Idle wave is off.

Simulated ring Bcast is a chain of 71 hops, and each hop passes the full message, so the duration scales with ranks × message size. Intel’s ring Bcast (`I_MPI_ADJUST_BCAST=3`) is likely scatter plus ring allgather. That is why the simulation overestimates IMB by about 7–9×.

In the binomial Bcast model the root finishes last, after 7 stages, and the leaves finish first, after 5 stages. Real MPI with eager sends finishes leaves last. Per-rank simulated values cannot be checked against IMB.

The size table values are microseconds.

Per-rank simulated durations are printed only for `collective_bytes` (64 KB), in nanoseconds.

## Expected result

Agreement below 64 KB holds in absolute time, but relative errors at small sizes are large. For example, bcast-binomial tpn36 at 1 KB is about +242 % on the minimum and +150 % on the maximum. Neither tpn36 nor tpn72 matches IMB’s shared-memory placement. Per-rank simulated times cannot be matched to measured ranks, because Intel MPI does not expose its propagation order.

## Layout

```
5_collectives/
├── shared/
│   ├── sizes.txt
│   └── scripts/
├── stage1-collective-cost/
│   ├── configs/                 # <algo>-tpn36.cfg and <algo>-tpn72.cfg
│   ├── jobs/measured/           # <algo>-run1.sh … run5.sh
│   ├── jobs/simulated/          # <algo>-tpn36.sh and <algo>-tpn72.sh
│   ├── results/measured/<algo>/
│   ├── results/simulated/<algo>-tpn36|tpn72/
│   └── figures/
├── setup_output_dirs.sh
├── run_job_chain.py
└── generate_figures.py
```

## Run

```bash
cd demo/5_collectives/
bash setup_output_dirs.sh
module load intel/2023.2.1 intelmpi/2021.16.0 python git cmake likwid

python3 run_job_chain.py --dry-run
python3 run_job_chain.py
python3 generate_figures.py
```

Measured jobs load `intelmpi/2021.10.0` themselves. Simulated jobs load `intelmpi/2021.16.0` and use the shared `./discostic` build. If that binary is missing, the chain stops and prints the build commands above. Submit SLURM jobs from inside `demo/5_collectives/`. The chain skips steps whose artifacts already verify. Use `--force` to re-run them. `--slurm-deps` submits that same order with Slurm `afterok` dependencies and exits.

## How results are read

Scoring uses collective duration, not application wall. Error is computed separately for the minimum and the maximum:

```
err = (sim − meas) / meas
```

| Side | File | Fields |
|------|------|--------|
| Simulation | `stage1-collective-cost/results/simulated/<algo>-tpn36\|tpn72/slurm-discostic-pass2.out` | `Collective Performance Analysis (Multiple Sizes)`, `Stages`, per-rank table |
| IMB | `stage1-collective-cost/results/measured/<algo>/imb-runN.out` | `t_min`, `t_max`, `t_avg` |

Parsers in this demo read those files directly. Shared helpers `parse_sim_collective_sizes` and `parse_imb_collective_sizes` live in [`../metrics.py`](../metrics.py). Scored sizes are the 1–1024 KB list above. IMB times are microseconds.

## Large simulator files

A simulation writes a Chrome trace (`.dms`) and can convert the `.avt` event log into an ITAC `.single.stf`. This demo has no Stage 4, so a successful run deletes that job's `.dms` once the pass-2 log is present and skips the STF conversion. A failed job deletes nothing. Files left by earlier runs are not removed.

`python3 run_job_chain.py --keep-dms` keeps the `.dms` for every simulation that run submits. `--keep-stf` converts and keeps the `.avt` and `.stf` as well.

One job by hand, from this directory:

```bash
sbatch --export=NONE,DISCOSTIC_KEEP_DMS=1,DISCOSTIC_KEEP_STF=1 stage1-collective-cost/jobs/simulated/bcast-binomial-tpn36.sh
```

## Figures

`generate_figures.py` writes:

| Output | Contents |
|--------|----------|
| `stage1-collective-cost/figures/stage1-<algo>.png` | Linear axes: IMB min vs simulated min, IMB max vs simulated max, tpn36 and tpn72, absolute difference, eager/rendezvous mark between 32 and 64 KB |
| `stage1-collective-cost/figures/stage1-<algo>-loglog.png` | Log–log duration and relative error `(sim − IMB) / IMB` in % for min and max, tpn36 and tpn72 |
| `stage1-collective-cost/figures/stage1-all-algorithms.png` | The four algorithms on one page, linear axes |
| `stage1-collective-cost/figures/stage1-bcast-binomial-per-rank.png` | Simulated duration per rank at 64 KB, coloured by binomial-tree role, with IMB min/avg/max lines |
| `stage1-collective-cost/figures/stage1-<algo>.csv` | Size, IMB mean and spread, both simulated placements, signed error, relative error in %, absolute difference |
| `stage1-collective-cost/figures/stage1-<algo>-tpn36-sim-full.csv` | Full simulated size table (1 KB–10 MB). No measured side above 1024 KB. |
| `stage1-collective-cost/figures/stage1-<algo>-tpn72-sim-full.csv` | Same for tpn72 |

`<algo>` is `bcast-binomial`, `bcast-ring`, `reduce-binomial`, or `allreduce-recdbl`.
