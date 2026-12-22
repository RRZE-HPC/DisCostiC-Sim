/*
 *    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
 *
 * Purpose: Measured STREAM Triad plus closed-ring MPI exchange benchmark for Stages 1–3 validation.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <mpi.h>

#define COMM_BUFSIZE_DEFAULT 20000  /* doubles — must match STREAM_FILE.hpp default */
#define STREAM_SCALAR 55.0
#define ALIGN_BYTES 64
#define STREAM_WARMUP 10

static int cmp_double(const void *a, const void *b)
{
    double da = *(const double *)a;
    double db = *(const double *)b;
    return (da > db) - (da < db);
}

static double median_of(double *v, int n)
{
    qsort(v, (size_t)n, sizeof(double), cmp_double);
    if (n % 2)
        return v[n / 2];
    return 0.5 * (v[n / 2 - 1] + v[n / 2]);
}

static void stream_compute(double **a, double **b, double *c, long n, double scalar)
{
    long i;
    for (i = 0; i < n; i++)
        (*a)[i] = (*b)[i] + scalar * c[i];
    __asm__ volatile("" ::: "memory");
    {
        double *tmp = *a;
        *a = *b;
        *b = tmp;
    }
}

static void stream_halo(double *sbuf_top, double *rbuf_top,
                        double *sbuf_bottom, double *rbuf_bottom,
                        int comm_bufsize, int top, int bottom)
{
    MPI_Request reqs[4] = {MPI_REQUEST_NULL, MPI_REQUEST_NULL,
                           MPI_REQUEST_NULL, MPI_REQUEST_NULL};
    MPI_Isend(sbuf_top, comm_bufsize, MPI_DOUBLE, top, 1, MPI_COMM_WORLD, &reqs[0]);
    MPI_Irecv(rbuf_top, comm_bufsize, MPI_DOUBLE, top, 2, MPI_COMM_WORLD, &reqs[1]);
    MPI_Isend(sbuf_bottom, comm_bufsize, MPI_DOUBLE, bottom, 2, MPI_COMM_WORLD, &reqs[2]);
    MPI_Irecv(rbuf_bottom, comm_bufsize, MPI_DOUBLE, bottom, 1, MPI_COMM_WORLD, &reqs[3]);
    MPI_Waitall(4, reqs, MPI_STATUSES_IGNORE);
}

static void stream_step(double **a, double **b, double *c, long n, double scalar,
                        double *sbuf_top, double *rbuf_top,
                        double *sbuf_bottom, double *rbuf_bottom,
                        int comm_bufsize, int top, int bottom)
{
    stream_compute(a, b, c, n, scalar);
    stream_halo(sbuf_top, rbuf_top, sbuf_bottom, rbuf_bottom, comm_bufsize, top, bottom);
}

/* STREAM_IDLEWAVE_RANK/STEP/MULT: on rank R at step S, keep doing extra STREAM
   triads until the injected time is at least MULT times that rank's median
   STREAM time over the settling steps before S. Off unless all three are set. */
static void stream_idlewave_parse(int *idle_rank, int *idle_step, int *idle_mult)
{
    const char *env_rank = getenv("STREAM_IDLEWAVE_RANK");
    const char *env_step = getenv("STREAM_IDLEWAVE_STEP");
    const char *env_mult = getenv("STREAM_IDLEWAVE_MULT");
    *idle_rank = -1;
    *idle_step = -1;
    *idle_mult = 0;
    if (env_rank && env_step && env_mult) {
        *idle_rank = atoi(env_rank);
        *idle_step = atoi(env_step);
        *idle_mult = atoi(env_mult);
    }
}

static double stream_median(double *v, int n)
{
    int i, j;
    for (i = 1; i < n; i++) {
        double key = v[i];
        j = i - 1;
        while (j >= 0 && v[j] > key) {
            v[j + 1] = v[j];
            j--;
        }
        v[j + 1] = key;
    }
    if (n <= 0)
        return 0.0;
    if (n % 2)
        return v[n / 2];
    return 0.5 * (v[n / 2 - 1] + v[n / 2]);
}

static void stream_idlewave_inject(double **a, double **b, double *c, long n, double scalar,
                                  int rank, int step, int idle_rank, int idle_step, int idle_mult,
                                  double *settle, int nsettle)
{
    if (!(idle_mult > 0 && rank == idle_rank && step == idle_step))
        return;
    if (nsettle <= 0) {
        fprintf(stderr, "idlewave_delay rank=%d step=%d ERROR: no settling samples\n", rank, step);
        MPI_Abort(MPI_COMM_WORLD, 1);
    }
    double median = stream_median(settle, nsettle);
    double target = (double)idle_mult * median;
    double t0 = MPI_Wtime();
    double first25 = -1.0;
    int ops = 0;
    do {
        stream_compute(a, b, c, n, scalar);
        ops++;
        if (ops == 25)
            first25 = MPI_Wtime() - t0;
    } while ((MPI_Wtime() - t0) < target && ops < 1000000);
    double achieved = MPI_Wtime() - t0;
    printf("idlewave_delay rank=%d step=%d median_first_comp_s=%.9e target_s=%.9e achieved_s=%.9e extra_ops=%d first25_s=%.9e\n",
           rank, step, median, target, achieved, ops, first25);
    fflush(stdout);
}

static void stream_write_timing(const char *path, int rank, int nprocs, int ntimes,
                                const double *t_comp, const double *t_injected, const double *t_wait)
{
    double *all = NULL;
    int nrec = nprocs * ntimes;
    double *local = (double *)malloc((size_t)ntimes * 3 * sizeof(double));
    int r, s;
    if (!local) {
        fprintf(stderr, "timing buffer alloc failed on rank %d\n", rank);
        MPI_Abort(MPI_COMM_WORLD, 1);
    }
    for (s = 0; s < ntimes; s++) {
        local[3 * s + 0] = t_comp[s];
        local[3 * s + 1] = t_injected[s];
        local[3 * s + 2] = t_wait[s];
    }
    if (rank == 0)
        all = (double *)malloc((size_t)nrec * 3 * sizeof(double));
    MPI_Gather(local, ntimes * 3, MPI_DOUBLE, all, ntimes * 3, MPI_DOUBLE, 0, MPI_COMM_WORLD);
    if (rank == 0) {
        FILE *fp = fopen(path, "w");
        if (!fp) {
            fprintf(stderr, "cannot write %s\n", path);
            MPI_Abort(MPI_COMM_WORLD, 1);
        }
        fprintf(fp, "rank,step,t_comp,t_injected,t_wait\n");
        for (r = 0; r < nprocs; r++) {
            for (s = 0; s < ntimes; s++) {
                int idx = (r * ntimes + s) * 3;
                fprintf(fp, "%d,%d,%.9e,%.9e,%.9e\n",
                        r, s, all[idx], all[idx + 1], all[idx + 2]);
            }
        }
        fclose(fp);
        free(all);
    }
    free(local);
}

static void *xaligned_alloc(size_t alignment, size_t size)
{
    void *ptr = NULL;
    if (posix_memalign(&ptr, alignment, size) != 0) {
        return NULL;
    }
    return ptr;
}

int main(int argc, char **argv)
{
    MPI_Init(&argc, &argv);
    int rank, nprocs;
    MPI_Comm_rank(MPI_COMM_WORLD, &rank);
    MPI_Comm_size(MPI_COMM_WORLD, &nprocs);

    if (argc < 3 || argc > 4) {
        if (rank == 0) {
            fprintf(stderr,
                    "Usage: %s <N_total> <ntimes> [comm_buf_doubles]\n"
                    "  ntimes must equal config.cfg number_of_timesteps\n"
                    "  comm_buf_doubles defaults to %d\n",
                    argv[0], COMM_BUFSIZE_DEFAULT);
        }
        MPI_Finalize();
        return 1;
    }

    long n_total = atol(argv[1]);
    int ntimes = atoi(argv[2]);
    int comm_bufsize = (argc == 4) ? atoi(argv[3]) : COMM_BUFSIZE_DEFAULT;
    const double scalar = STREAM_SCALAR;

    if (comm_bufsize <= 0) {
        if (rank == 0) {
            fprintf(stderr, "comm_buf_doubles must be positive (got %d)\n", comm_bufsize);
        }
        MPI_Finalize();
        return 1;
    }

    long n = n_total / nprocs;

    if (rank == 0) {
        printf("N_total=%ld  nprocs=%d  N_per_rank=%ld  NTIMES=%d  scalar=%.1f  comm_buf=%d doubles\n",
               n_total, nprocs, n, ntimes, scalar, comm_bufsize);
    }

    size_t nbytes = (size_t)n * sizeof(double);
    double *a = (double *)xaligned_alloc(ALIGN_BYTES, nbytes);
    double *b = (double *)xaligned_alloc(ALIGN_BYTES, nbytes);
    double *c = (double *)xaligned_alloc(ALIGN_BYTES, nbytes);
    double *sbuf_top = (double *)xaligned_alloc(ALIGN_BYTES, (size_t)comm_bufsize * sizeof(double));
    double *rbuf_top = (double *)xaligned_alloc(ALIGN_BYTES, (size_t)comm_bufsize * sizeof(double));
    double *sbuf_bottom = (double *)xaligned_alloc(ALIGN_BYTES, (size_t)comm_bufsize * sizeof(double));
    double *rbuf_bottom = (double *)xaligned_alloc(ALIGN_BYTES, (size_t)comm_bufsize * sizeof(double));

    if (!a || !b || !c || !sbuf_top || !rbuf_top || !sbuf_bottom || !rbuf_bottom) {
        fprintf(stderr, "posix_memalign failed on rank %d: %s\n", rank, strerror(errno));
        MPI_Abort(MPI_COMM_WORLD, 1);
    }

    for (long i = 0; i < n; i++) {
        a[i] = 1.0;
        b[i] = 2.0;
        c[i] = 0.5;
    }
    for (int i = 0; i < comm_bufsize; i++) {
        sbuf_top[i] = sbuf_bottom[i] = (double)rank;
    }

    /* Warm-up (outside timed region) */
    for (long i = 0; i < n; i++) {
        a[i] = b[i] + scalar * c[i];
    }
    __asm__ volatile("" ::: "memory");

    int top = (rank == nprocs - 1) ? 0 : rank + 1;
    int bottom = (rank == 0) ? nprocs - 1 : rank - 1;

    int idle_rank, idle_step, idle_mult;
    stream_idlewave_parse(&idle_rank, &idle_step, &idle_mult);
    double *settle = NULL;
    int nsettle = 0;
    if (idle_mult > 0 && idle_step > 0) {
        settle = (double *)calloc((size_t)idle_step, sizeof(double));
        if (!settle) {
            fprintf(stderr, "idlewave settle alloc failed on rank %d\n", rank);
            MPI_Abort(MPI_COMM_WORLD, 1);
        }
    }

    /* STREAM_STEP_TIMING=<path> writes per-rank per-step t_comp, t_injected,
       t_wait. Unset keeps the original timed loop. */
    const char *timing_path = getenv("STREAM_STEP_TIMING");
    int timing = timing_path && timing_path[0];

    /* STREAM_PER_ITER=1 prints one slowest-rank time per iteration.
       Unset (every existing job) keeps the original timed loop and the
       single wall_seconds line, byte for byte. */
    const char *per_iter_env = getenv("STREAM_PER_ITER");
    int per_iter = per_iter_env && strcmp(per_iter_env, "1") == 0;

    MPI_Barrier(MPI_COMM_WORLD);
    if (per_iter) {
        int w;
        for (w = 0; w < STREAM_WARMUP; w++)
            stream_step(&a, &b, c, n, scalar, sbuf_top, rbuf_top, sbuf_bottom, rbuf_bottom,
                        comm_bufsize, top, bottom);
    }
    double t0 = MPI_Wtime();

    double *log_comp = NULL, *log_inj = NULL, *log_wait = NULL;
    if (timing) {
        log_comp = (double *)calloc((size_t)ntimes, sizeof(double));
        log_inj = (double *)calloc((size_t)ntimes, sizeof(double));
        log_wait = (double *)calloc((size_t)ntimes, sizeof(double));
        if (!log_comp || !log_inj || !log_wait) {
            fprintf(stderr, "timing alloc failed on rank %d\n", rank);
            MPI_Abort(MPI_COMM_WORLD, 1);
        }
    }

    if (!per_iter && !timing && idle_mult <= 0) {
        for (int r = 0; r < ntimes; r++)
            stream_step(&a, &b, c, n, scalar, sbuf_top, rbuf_top, sbuf_bottom, rbuf_bottom,
                        comm_bufsize, top, bottom);
    } else if (!per_iter && !timing) {
        for (int r = 0; r < ntimes; r++) {
            double ts0 = (rank == idle_rank && r < idle_step) ? MPI_Wtime() : 0.0;
            stream_compute(&a, &b, c, n, scalar);
            if (rank == idle_rank && r < idle_step)
                settle[nsettle++] = MPI_Wtime() - ts0;
            stream_idlewave_inject(&a, &b, c, n, scalar, rank, r, idle_rank, idle_step, idle_mult,
                                  settle, nsettle);
            stream_halo(sbuf_top, rbuf_top, sbuf_bottom, rbuf_bottom, comm_bufsize, top, bottom);
        }
    } else if (timing && !per_iter) {
        for (int r = 0; r < ntimes; r++) {
            double tc0 = MPI_Wtime();
            stream_compute(&a, &b, c, n, scalar);
            double tc1 = MPI_Wtime();
            if (rank == idle_rank && r < idle_step)
                settle[nsettle++] = tc1 - tc0;
            int injected = (idle_mult > 0 && rank == idle_rank && r == idle_step);
            if (injected)
                stream_idlewave_inject(&a, &b, c, n, scalar, rank, r, idle_rank, idle_step, idle_mult,
                                      settle, nsettle);
            double tc2 = MPI_Wtime();
            stream_halo(sbuf_top, rbuf_top, sbuf_bottom, rbuf_bottom, comm_bufsize, top, bottom);
            double tc3 = MPI_Wtime();
            log_comp[r] = tc1 - tc0;
            log_inj[r] = injected ? (tc2 - tc1) : 0.0;
            log_wait[r] = tc3 - tc2;
        }
    } else {
        double *all = NULL;
        if (rank == 0)
            all = (double *)malloc((size_t)nprocs * sizeof(double));
        for (int r = 0; r < ntimes; r++) {
            MPI_Barrier(MPI_COMM_WORLD);
            double t_iter = MPI_Wtime();
            if (!timing && idle_mult <= 0) {
                stream_step(&a, &b, c, n, scalar, sbuf_top, rbuf_top, sbuf_bottom, rbuf_bottom,
                            comm_bufsize, top, bottom);
            } else {
                double tc0 = (timing || (rank == idle_rank && r < idle_step)) ? MPI_Wtime() : 0.0;
                stream_compute(&a, &b, c, n, scalar);
                double tc1 = (timing || (rank == idle_rank && r < idle_step)) ? MPI_Wtime() : 0.0;
                if (rank == idle_rank && r < idle_step)
                    settle[nsettle++] = tc1 - tc0;
                int injected = (idle_mult > 0 && rank == idle_rank && r == idle_step);
                if (injected)
                    stream_idlewave_inject(&a, &b, c, n, scalar, rank, r, idle_rank, idle_step, idle_mult,
                                          settle, nsettle);
                double tc2 = timing ? MPI_Wtime() : 0.0;
                stream_halo(sbuf_top, rbuf_top, sbuf_bottom, rbuf_bottom, comm_bufsize, top, bottom);
                double tc3 = timing ? MPI_Wtime() : 0.0;
                if (timing) {
                    log_comp[r] = tc1 - tc0;
                    log_inj[r] = injected ? (tc2 - tc1) : 0.0;
                    log_wait[r] = tc3 - tc2;
                }
            }
            t_iter = MPI_Wtime() - t_iter;
            MPI_Gather(&t_iter, 1, MPI_DOUBLE, all, 1, MPI_DOUBLE, 0, MPI_COMM_WORLD);
            if (rank == 0) {
                double tmax = all[0];
                int i;
                for (i = 1; i < nprocs; i++)
                    if (all[i] > tmax)
                        tmax = all[i];
                printf("iter_max_seconds=%d %.6f\n", r, tmax);
                printf("iter_median_seconds=%d %.6f\n", r, median_of(all, nprocs));
            }
        }
        free(all);
    }

    MPI_Barrier(MPI_COMM_WORLD);
    double elapsed = MPI_Wtime() - t0;

    if (timing) {
        stream_write_timing(timing_path, rank, nprocs, ntimes, log_comp, log_inj, log_wait);
        free(log_comp);
        free(log_inj);
        free(log_wait);
    }

    double local_sum = 0.0;
    for (long i = 0; i < n; i++) {
        local_sum += a[i];
    }

    double global_sum, max_elapsed;
    MPI_Reduce(&local_sum, &global_sum, 1, MPI_DOUBLE, MPI_SUM, 0, MPI_COMM_WORLD);
    MPI_Reduce(&elapsed, &max_elapsed, 1, MPI_DOUBLE, MPI_MAX, 0, MPI_COMM_WORLD);

    if (rank == 0) {
        double bw_gb_s = (double)n_total * 4.0 * sizeof(double) * ntimes
                         / max_elapsed / 1e9;
        double gflops = 2.0 * (double)n_total * ntimes / max_elapsed / 1e9;
        printf("wall_seconds=%.6f  bw_gb_s=%.3f  gflops=%.6f  check=%.6e\n",
               max_elapsed, bw_gb_s, gflops, global_sum);
    }

    free(a);
    free(b);
    free(c);
    free(sbuf_top);
    free(rbuf_top);
    free(sbuf_bottom);
    free(rbuf_bottom);
    MPI_Finalize();
    return 0;
}
