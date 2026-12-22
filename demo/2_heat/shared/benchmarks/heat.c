/* =======================================================================================
 *
 *  Copyright (c) 2022 NHR@FAU, University Erlangen-Nuremberg
 *
 *  Permission is hereby granted, free of charge, to any person obtaining a copy
 *  of this software and associated documentation files (the "Software"), to deal
 *  in the Software without restriction, including without limitation the rights
 *  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 *  copies of the Software, and to permit persons to whom the Software is
 *  furnished to do so, subject to the following conditions:
 *
 *  The above copyright notice and this permission notice shall be included in all
 *  copies or substantial portions of the Software.
 *
 *  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 *  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 *  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 *  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 *  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 *  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 *  SOFTWARE.
 *
 * =======================================================================================
 *
 *    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
 *
 * Purpose: Measured Jacobi 2D heat stencil (vertical halo exchange) for DisCostiC Stages 1–5.
 *          Prints wall_seconds= (MPI_MAX across ranks) for demo TSV scoring.
 */

/*

  heat: a simple Jacobi 2D stencil sweep with vertical ghost cell exchange

  usage: heat [global_dim_y] [global_dim_x] [iterations]

  by default global_dim_y = 100, global_dim_x = 100, iterations = 1000

  - (global_)dim_x: width of domain/grid
  - (global_)dim_y: height of domain/grid
  - decompose domain only **vertically**, see example below
  - data layout
    - one chunk of memory holds ghost cells and inner cells of the grid
    - row major layout
    - cells start bottom left, go to top right
    - pointer to ghost_cells_top/ghost_cells_bottom point to start of ghost
      cells
      - pointer to ghost cells is NULL if they are not available, e.g. for
        rank 0 and rank size-1
    - pointer to inner_cells points to start of inner cells
    - ghost cells are at the bottom/top of the grid

    - sample data layout:
      I: inner cells
      T: top ghost cells
      B: bottom ghost cells

      ghost_cells_top    -> T T T T
                            I I I I
                            . . . .
      inner_cells        -> I I I I
      ghost_cells_bottom -> B B B B

  - domain decomposed over three MPI ranks:
    rank
    2     I I I I
          .......
          I I I I
          B B B B

    1     T T T T
          I I I I
          .......
          I I I I
          B B B B

    0     T T T T
          I I I I
          . . . .
          I I I I
*/
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <mpi.h>

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

const double V_DEFAULT = 0.1;
const double V_TOP = 1.0;
const double V_RIGHT = 2.0;
const double V_BOTTOM = 3.0;
const double V_LEFT = 4.0;
const double V_MAX = 4.0;

struct grid_t
{
    double *data;               /* pointer to start of data */
    double *inner_cells;        /* pointer to inner cells of process' local part of the domain */
    double *ghost_cells_bottom; /* pointer to bottom ghost cells, if available on this process */
    double *ghost_cells_top;    /* pointer to top ghost cells, if available on this process */
};

struct domain_t
{
    int x;                     /* process local x location in domain */
    int y;                     /* process local y location in domain */
    int dim_x;                 /* process local x dimension */
    int dim_y;                 /* process local y dimension */
    int global_dim_x;          /* global x dimension of domain */
    int global_dim_y;          /* global y dimension of domain */
    struct grid_t grids[2];    /* two grids */
    int comm_rank;             /* process' rank in MPI_COMM_WORLD */
    int comm_size;             /* size of MPI_COMM_WORLD */
    int iterations_performed;  /* no. of iterations performed on grids */
    int iterations_to_perform; /* no. of iterations to perform */
    int active_grid;           /* index of the grid which currently acts as source grid */
};

static int
max_int(int a, int b)
{
    return a <= b ? a : b;
}

/**
 * @brief Collective routine that writs the domain as a PGM file.
 *
 * Simple implementation for writing the domain as PGM file.
 * No MPI comminucation or IO is involved.
 *
 * @param domain    The domain to dump.
 */
static void
dump_domain(struct domain_t *domain)
{
    int rank = domain->comm_rank;
    int dim_x = domain->dim_x;
    int dim_y = domain->dim_y;
    double *cells = domain->grids[domain->active_grid].inner_cells;

    char *file_name = NULL;
    int err = asprintf(&file_name, "domain-%08d.pgm", domain->iterations_performed);
    if (err == -1)
    {
        fprintf(stderr, "[%d] ERROR: asprintf failed.\n", rank);
        MPI_Abort(MPI_COMM_WORLD, 1);
    }

    if (rank == 0)
    {
        FILE *f = fopen(file_name, "wb");

        if (f == NULL)
        {
            fprintf(stderr, "[%d] ERROR: open file for writing failed.\n", rank);
            MPI_Abort(MPI_COMM_WORLD, 1);
        }

        fprintf(f, "P5\n%d %d\n255\n", domain->global_dim_x, domain->global_dim_y);

        fclose(f);
    }

    MPI_Barrier(MPI_COMM_WORLD);

    for (int r = domain->comm_size - 1; r >= 0; --r)
    {

        if (r == rank)
        {
            FILE *f = fopen(file_name, "ab");

            if (f == NULL)
            {
                fprintf(stderr, "[%d] ERROR: open file for writing failed.\n", rank);
                MPI_Abort(MPI_COMM_WORLD, 1);
            }

            for (int y = dim_y - 1; y >= 0; --y)
            {
                for (int x = 0; x < dim_x; ++x)
                {
                    unsigned char gray = (unsigned char)(255.0 * (cells[y * dim_x + x] / V_MAX));
                    fwrite(&gray, sizeof(gray), 1, f);
                }
            }

            fclose(f);
        }

        MPI_Barrier(MPI_COMM_WORLD);
    }

    free(file_name);
}

/**
 * @brief Initialize grid @grid_idx in domain.
 * @param domain        The domain that contains the grids.
 * @param grid_idx      The grid in @p domain to initialize.
 */
static void
init_grid_data(struct domain_t *domain, int grid_idx)
{
    int dim_x = domain->dim_x;
    int dim_y = domain->dim_y;
    struct grid_t *grid = &domain->grids[grid_idx];
    double *cells = grid->inner_cells;

    for (int i = 0; i < dim_x * dim_y; ++i)
    {
        cells[i] = V_DEFAULT;
    }

    for (int i = 0; i < dim_y; ++i)
    {
        cells[dim_x * i] = V_LEFT;
        cells[dim_x * (i + 1) - 1] = V_RIGHT;
    }

    if (!grid->ghost_cells_top)
    {
        for (int i = 0; i < dim_x; ++i)
        {
            cells[dim_x * (dim_y - 1) + i] = V_TOP;
        }
    }

    if (!grid->ghost_cells_bottom)
    {
        for (int i = 0; i < dim_x; ++i)
        {
            cells[i] = V_BOTTOM;
        }
    }
}

/**
 * @brief Allocate and initialize domain and grids. Aborts on error.
 * @param argc
 * @param argv
 * @param rank  The rank the current MPI process in MPI_COMM_WORLD.
 * @param size  The size of MPI_COMM_WORLD.
 * @return an initialized domain or stopps execution on error.
 */
struct domain_t *
init(int argc, char *argv[], int rank, int size)
{
    int global_dim_x = 100;
    int global_dim_y = 100;
    int iterations_to_perform = 1000;

    if (argc > 1)
    {
        global_dim_y = atoi(argv[1]);
    }

    if (argc > 2)
    {
        global_dim_x = atoi(argv[2]);
    }

    if (argc > 3)
    {
        iterations_to_perform = atoi(argv[3]);
    }

    int dim_x = global_dim_x;
    int dim_y = global_dim_y / size;

    int x = 0;
    int y = rank * dim_y;

    if (global_dim_y % size != 0)
    {
        y += max_int(rank, global_dim_y % size);
        if (rank < global_dim_y % size)
        {
            ++dim_y;
        }
    }

    int have_ghost_cells_top = rank + 1 == size ? 0 : 1;
    int have_ghost_cells_bottom = rank == 0 ? 0 : 1;
    int n_cells = dim_x * (dim_y + have_ghost_cells_bottom + have_ghost_cells_top);

    int initialization_failed = 0;

    struct domain_t *domain = NULL;
    if (!initialization_failed)
    {
        domain = malloc(sizeof(struct domain_t));
        if (domain == NULL)
        {
            fprintf(stderr, "[%d] malloc failed: %d - %s\n",
                    rank, errno, strerror(errno));
            initialization_failed = 1;
        }
    }

    double *data[2] = {NULL, NULL};

    if (!initialization_failed)
    {
        data[0] = malloc(sizeof(double) * n_cells);
        data[1] = malloc(sizeof(double) * n_cells);
        if (data[0] == NULL || data[1] == NULL)
        {
            fprintf(stderr, "[%d] malloc failed: %d - %s\n",
                    rank, errno, strerror(errno));
            initialization_failed = 1;
        }
    }

    else
    {
        int failed_initializations = 0;
        MPI_Allreduce(&initialization_failed, &failed_initializations,
                      1, MPI_INT, MPI_SUM, MPI_COMM_WORLD);
        if (failed_initializations)
        {
            if (rank == 0)
            {
                fprintf(stderr, "ERROR: initialization failed in %d processes. Stopping.\n",
                        failed_initializations);
            }
            free(data[0]);
            free(data[1]);
            free(domain);
            MPI_Finalize();
            exit(EXIT_FAILURE);
        }
    }

    domain->comm_rank = rank;
    domain->comm_size = size;

    domain->x = x;
    domain->y = y;
    domain->dim_x = dim_x;
    domain->dim_y = dim_y;
    domain->global_dim_x = global_dim_x;
    domain->global_dim_y = global_dim_y;
    domain->active_grid = 0;
    domain->iterations_performed = 0;
    domain->iterations_to_perform = iterations_to_perform;

    for (int i = 0; i < 2; ++i)
    {
        domain->grids[i].data = data[i];
        domain->grids[i].inner_cells = data[i] + (have_ghost_cells_bottom * dim_x);
        domain->grids[i].ghost_cells_bottom = have_ghost_cells_bottom ? data[i] : NULL;
        domain->grids[i].ghost_cells_top = have_ghost_cells_top ? data[i] + (dim_y + have_ghost_cells_bottom) * dim_x : NULL;
    }

    for (int i = 0; i < 2; ++i)
    {
        init_grid_data(domain, i);
    }

    if (rank == 0)
    {
        printf("[%3d] global domain %d x %d, performing %d iterations\n",
               domain->comm_rank, domain->global_dim_y,
               domain->global_dim_x, domain->iterations_to_perform);
    }

    printf("[%3d] at (%d,%d) local domain %d x %d, with ghost cells: %d x %d  ghost cells at bottom: %d at top: %d\n",
           rank,
           x, y,
           dim_y, dim_x,
           dim_y + have_ghost_cells_bottom + have_ghost_cells_top, dim_x,
           have_ghost_cells_bottom, have_ghost_cells_top);

    return domain;
}

/**
 * @brief Deinitialize and free resources associated with @p domain.
 * @param domain        The domain to free.
 */
static void
deinit(struct domain_t *domain)
{
    if (domain)
    {
        for (int i = 0; i < 2; ++i)
        {
            if (domain->grids[i].data)
            {
                free(domain->grids[i].data);
            }
        }
        free(domain);
    }
}

/**
 * @brief Exchange ghost cells.
 * @param domain        The domain to use.
 * @param grid_idx      The grid in @p domain to use.
 */
static void
exchange(struct domain_t *domain, int grid_idx)
{
    int dim_x = domain->dim_x;
    int dim_y = domain->dim_y;
    struct grid_t *grid = &domain->grids[grid_idx];
    double *src = grid->inner_cells;

    MPI_Request requests[4] = {MPI_REQUEST_NULL, MPI_REQUEST_NULL, MPI_REQUEST_NULL, MPI_REQUEST_NULL};

    /* exchange ghost cells with top neighbor */
    if (domain->comm_rank + 1 < domain->comm_size)
    {
        int top = domain->comm_rank + 1;
        MPI_Isend(&src[(dim_y - 1) * dim_x], dim_x, MPI_DOUBLE, top, 1, MPI_COMM_WORLD, &requests[0]);
        MPI_Irecv(grid->ghost_cells_top, dim_x, MPI_DOUBLE, top, 2, MPI_COMM_WORLD, &requests[1]);
    }

    /* exchange ghost cells with bottom neighbor */
    if (domain->comm_rank > 0)
    {
        int bottom = domain->comm_rank - 1;
        MPI_Isend(&src[0], dim_x, MPI_DOUBLE, bottom, 2, MPI_COMM_WORLD, &requests[2]);
        MPI_Irecv(grid->ghost_cells_bottom, dim_x, MPI_DOUBLE, bottom, 1, MPI_COMM_WORLD, &requests[3]);
    }

    MPI_Waitall(4, requests, MPI_STATUSES_IGNORE);

    return;
}

/**
 * @brief Perform one sweep over the domain.
 * @param domain        The domain to use.
 * @param src_grid_idx  Source grid index in @p domain.
 * @param dst_grid_idx  Destination grid index in @p domain.
 */
static void
relax(struct domain_t *domain, int src_grid_idx, int dst_grid_idx)
{
    int dim_x = domain->dim_x;
    int dim_y = domain->dim_y;
    struct grid_t *grid = &domain->grids[src_grid_idx];
    double *src = domain->grids[src_grid_idx].inner_cells;
    double *dst = domain->grids[dst_grid_idx].inner_cells;

    int start_x = 1, end_x = dim_x - 1;
    int start_y = 1, end_y = dim_y - 1;

    if (grid->ghost_cells_bottom)
    {
        start_y = 0;
    }

    if (grid->ghost_cells_top)
    {
        end_y = dim_y;
    }

    for (int y = start_y; y < end_y; ++y)
    {
        for (int x = start_x; x < end_x; ++x)
        {
            dst[y * dim_x + x] = 0.25 * (src[y * dim_x + x - 1] + src[y * dim_x + x + 1] + src[(y - 1) * dim_x + x] + src[(y + 1) * dim_x + x]);
        }
    }
}

/**
 * @brief Perform a fixed amount of iterations over given domain.
 *
 * @param domain    The domain to iterate over.
 *
 * A single iteration consists of a ghost cell exchange and a relaxation step.
 * The active_grid and iterations_performed member of @p domain will be updated
 * upon return.
 */
#define HEAT_WARMUP 10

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

static double
heat_median(double *v, int n)
{
    int i, j;
    for (i = 1; i < n; ++i)
    {
        double key = v[i];
        j = i - 1;
        while (j >= 0 && v[j] > key)
        {
            v[j + 1] = v[j];
            --j;
        }
        v[j + 1] = key;
    }
    if (n <= 0)
        return 0.0;
    if (n % 2)
        return v[n / 2];
    return 0.5 * (v[n / 2 - 1] + v[n / 2]);
}

static void
heat_idlewave_inject(struct domain_t *domain, int *src_grid_idx, int *dst_grid_idx,
                     int rank, int iter, int idle_rank, int idle_step, int idle_mult,
                     double *settle, int nsettle)
{
    int extra, tmp;
    if (!(idle_mult > 0 && rank == idle_rank && iter == idle_step))
        return;
    if (nsettle <= 0)
    {
        fprintf(stderr, "idlewave_delay rank=%d step=%d ERROR: no settling samples\n", rank, iter);
        MPI_Abort(MPI_COMM_WORLD, 1);
    }
    double median = heat_median(settle, nsettle);
    double target = (double)idle_mult * median;
    double t0 = MPI_Wtime();
    double first25 = -1.0;
    extra = 0;
    do
    {
        relax(domain, *src_grid_idx, *dst_grid_idx);
        tmp = *src_grid_idx;
        *src_grid_idx = *dst_grid_idx;
        *dst_grid_idx = tmp;
        ++extra;
        if (extra == 25)
            first25 = MPI_Wtime() - t0;
    } while ((MPI_Wtime() - t0) < target && extra < 1000000);
    double achieved = MPI_Wtime() - t0;
    printf("idlewave_delay rank=%d step=%d median_first_comp_s=%.9e target_s=%.9e achieved_s=%.9e extra_ops=%d first25_s=%.9e\n",
           rank, iter, median, target, achieved, extra, first25);
    fflush(stdout);
}

static void
heat_write_timing(const char *path, int rank, int nprocs, int ntimes,
                  const double *t_comp, const double *t_injected, const double *t_wait)
{
    double *local = (double *)malloc((size_t)ntimes * 3 * sizeof(double));
    double *all = NULL;
    int r, s;
    if (!local)
    {
        fprintf(stderr, "timing buffer alloc failed on rank %d\n", rank);
        MPI_Abort(MPI_COMM_WORLD, 1);
    }
    for (s = 0; s < ntimes; ++s)
    {
        local[3 * s + 0] = t_comp[s];
        local[3 * s + 1] = t_injected[s];
        local[3 * s + 2] = t_wait[s];
    }
    if (rank == 0)
        all = (double *)malloc((size_t)nprocs * (size_t)ntimes * 3 * sizeof(double));
    MPI_Gather(local, ntimes * 3, MPI_DOUBLE, all, ntimes * 3, MPI_DOUBLE, 0, MPI_COMM_WORLD);
    if (rank == 0)
    {
        FILE *fp = fopen(path, "w");
        if (!fp)
        {
            fprintf(stderr, "cannot write %s\n", path);
            MPI_Abort(MPI_COMM_WORLD, 1);
        }
        fprintf(fp, "rank,step,t_comp,t_injected,t_wait\n");
        for (r = 0; r < nprocs; ++r)
        {
            for (s = 0; s < ntimes; ++s)
            {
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

static double
iterate(struct domain_t *domain)
{
    int n_iterations = domain->iterations_to_perform;
    int src_grid_idx = domain->active_grid;
    int dst_grid_idx = (src_grid_idx + 1) % 2;
    int rank = domain->comm_rank;
    int idle_rank = -1;
    int idle_step = -1;
    int idle_mult = 0;
    const char *env_rank = getenv("HEAT_IDLEWAVE_RANK");
    const char *env_step = getenv("HEAT_IDLEWAVE_STEP");
    const char *env_mult = getenv("HEAT_IDLEWAVE_MULT");
    const char *timing_path = getenv("HEAT_STEP_TIMING");
    int timing = timing_path && timing_path[0];
    double *log_comp = NULL, *log_inj = NULL, *log_wait = NULL;
    double *log_relax_start = NULL, *log_relax_end = NULL;
    if (env_rank && env_step && env_mult)
    {
        idle_rank = atoi(env_rank);
        idle_step = atoi(env_step);
        idle_mult = atoi(env_mult);
    }
    double *settle = NULL;
    int nsettle = 0;
    if (idle_mult > 0 && idle_step > 0)
    {
        settle = (double *)calloc((size_t)idle_step, sizeof(double));
        if (!settle)
        {
            fprintf(stderr, "idlewave settle alloc failed on rank %d\n", rank);
            MPI_Abort(MPI_COMM_WORLD, 1);
        }
    }

    /* HEAT_PER_ITER=1 prints one slowest-rank time per iteration.
       Unset (every existing job) keeps this loop and the wall_seconds line. */
    const char *per_iter_env = getenv("HEAT_PER_ITER");
    int per_iter = per_iter_env && strcmp(per_iter_env, "1") == 0;

    if (per_iter)
    {
        int w;
        for (w = 0; w < HEAT_WARMUP; ++w)
        {
            exchange(domain, src_grid_idx);
            relax(domain, src_grid_idx, dst_grid_idx);
            int tmp = src_grid_idx;
            src_grid_idx = dst_grid_idx;
            dst_grid_idx = tmp;
        }
    }

    /* HEAT_STEP_START=<path> records each rank's MPI_Wtime at the start of
       the timed loop. Off unless set. The timed loop itself has no barrier.
       The timestamp is taken after the logging collective, so it is the
       start of the timed loop rather than the arrival at this block. */
    const char *start_path = getenv("HEAT_STEP_START");
    if (start_path && start_path[0])
    {
        double *all_start = NULL;
        if (rank == 0)
            all_start = (double *)malloc((size_t)domain->comm_size * sizeof(double));
        MPI_Barrier(MPI_COMM_WORLD);
        double t_start = MPI_Wtime();
        MPI_Gather(&t_start, 1, MPI_DOUBLE, all_start, 1, MPI_DOUBLE, 0, MPI_COMM_WORLD);
        if (rank == 0)
        {
            FILE *fp = fopen(start_path, "w");
            int r;
            if (!fp)
            {
                fprintf(stderr, "cannot write %s\n", start_path);
                MPI_Abort(MPI_COMM_WORLD, 1);
            }
            fprintf(fp, "rank,t_start\n");
            for (r = 0; r < domain->comm_size; ++r)
                fprintf(fp, "%d,%.9e\n", r, all_start[r]);
            fclose(fp);
            free(all_start);
        }
    }

    /* Timing logs start every rank together. HEAT_STEP_START already barriers. */
    if (timing && !(start_path && start_path[0]))
        MPI_Barrier(MPI_COMM_WORLD);

    double t = MPI_Wtime();

    if (timing)
    {
        log_comp = (double *)calloc((size_t)n_iterations, sizeof(double));
        log_inj = (double *)calloc((size_t)n_iterations, sizeof(double));
        log_wait = (double *)calloc((size_t)n_iterations, sizeof(double));
        log_relax_start = (double *)calloc((size_t)n_iterations, sizeof(double));
        log_relax_end = (double *)calloc((size_t)n_iterations, sizeof(double));
        if (!log_comp || !log_inj || !log_wait || !log_relax_start || !log_relax_end)
        {
            fprintf(stderr, "timing alloc failed on rank %d\n", rank);
            MPI_Abort(MPI_COMM_WORLD, 1);
        }
    }

    if (!per_iter && !timing && idle_mult <= 0)
    {
        for (int iter = 0; iter < n_iterations; ++iter)
        {
            exchange(domain, src_grid_idx);
            relax(domain, src_grid_idx, dst_grid_idx);

            int tmp = src_grid_idx;
            src_grid_idx = dst_grid_idx;
            dst_grid_idx = tmp;

            ++domain->iterations_performed;
        }
    }
    else if (!per_iter)
    {
        for (int iter = 0; iter < n_iterations; ++iter)
        {
            double t0 = 0.0, t1 = 0.0;
            int injected = (idle_mult > 0 && rank == idle_rank && iter == idle_step);
            /* Match DisCostiC idlewave: extra relaxes before this step's halo. */
            if (timing)
                t0 = MPI_Wtime();
            if (injected)
                heat_idlewave_inject(domain, &src_grid_idx, &dst_grid_idx,
                                     rank, iter, idle_rank, idle_step, idle_mult,
                                     settle, nsettle);
            if (timing)
                t1 = MPI_Wtime();
            exchange(domain, src_grid_idx);
            double relax0 = (timing || (rank == idle_rank && iter < idle_step)) ? MPI_Wtime() : 0.0;
            if (timing)
                log_relax_start[iter] = relax0;
            relax(domain, src_grid_idx, dst_grid_idx);
            double relax1 = (timing || (rank == idle_rank && iter < idle_step)) ? MPI_Wtime() : 0.0;
            if (rank == idle_rank && iter < idle_step)
                settle[nsettle++] = relax1 - relax0;
            if (timing)
            {
                log_relax_end[iter] = relax1;
                log_inj[iter] = injected ? (t1 - t0) : 0.0;
                log_comp[iter] = log_relax_end[iter] - log_relax_start[iter];
            }

            int tmp = src_grid_idx;
            src_grid_idx = dst_grid_idx;
            dst_grid_idx = tmp;

            ++domain->iterations_performed;
        }
    }
    else
    {
        int nprocs = domain->comm_size;
        double *all = NULL;
        if (rank == 0)
            all = (double *)malloc((size_t)nprocs * sizeof(double));
        for (int iter = 0; iter < n_iterations; ++iter)
        {
            MPI_Barrier(MPI_COMM_WORLD);
            double t_iter = MPI_Wtime();
            if (!timing && idle_mult <= 0)
            {
                exchange(domain, src_grid_idx);
                relax(domain, src_grid_idx, dst_grid_idx);
                int tmp = src_grid_idx;
                src_grid_idx = dst_grid_idx;
                dst_grid_idx = tmp;
            }
            else
            {
            double t0 = 0.0, t1 = 0.0;
            int injected = (idle_mult > 0 && rank == idle_rank && iter == idle_step);
            if (timing)
                t0 = MPI_Wtime();
            if (injected)
                heat_idlewave_inject(domain, &src_grid_idx, &dst_grid_idx,
                                     rank, iter, idle_rank, idle_step, idle_mult,
                                     settle, nsettle);
            if (timing)
                t1 = MPI_Wtime();
            exchange(domain, src_grid_idx);
            double relax0 = (timing || (rank == idle_rank && iter < idle_step)) ? MPI_Wtime() : 0.0;
            if (timing)
                log_relax_start[iter] = relax0;
            relax(domain, src_grid_idx, dst_grid_idx);
            double relax1 = (timing || (rank == idle_rank && iter < idle_step)) ? MPI_Wtime() : 0.0;
            if (rank == idle_rank && iter < idle_step)
                settle[nsettle++] = relax1 - relax0;
            if (timing)
            {
                log_relax_end[iter] = relax1;
                log_inj[iter] = injected ? (t1 - t0) : 0.0;
                log_comp[iter] = log_relax_end[iter] - log_relax_start[iter];
            }

            int tmp = src_grid_idx;
            src_grid_idx = dst_grid_idx;
            dst_grid_idx = tmp;
            }

            ++domain->iterations_performed;
            t_iter = MPI_Wtime() - t_iter;
            MPI_Gather(&t_iter, 1, MPI_DOUBLE, all, 1, MPI_DOUBLE, 0, MPI_COMM_WORLD);
            if (rank == 0)
            {
                double tmax = all[0];
                int i;
                for (i = 1; i < nprocs; ++i)
                    if (all[i] > tmax)
                        tmax = all[i];
                printf("iter_max_seconds=%d %.6f\n", iter, tmax);
                printf("iter_median_seconds=%d %.6f\n", iter, median_of(all, nprocs));
            }
        }
        free(all);
    }

    t = MPI_Wtime() - t;

    if (timing)
    {
        /* t_wait: end of this relax to start of the next relax, excluding the
           next step's injected relaxes. Last step has no following compute. */
        int iter;
        for (iter = 0; iter < n_iterations - 1; ++iter)
            log_wait[iter] = log_relax_start[iter + 1] - log_relax_end[iter] - log_inj[iter + 1];
        log_wait[n_iterations - 1] = 0.0;
        heat_write_timing(timing_path, rank, domain->comm_size, n_iterations,
                          log_comp, log_inj, log_wait);
        free(log_comp);
        free(log_inj);
        free(log_wait);
        free(log_relax_start);
        free(log_relax_end);
    }

    domain->active_grid = src_grid_idx;

    return t;
}

int main(int argc, char *argv[])
{
    MPI_Init(&argc, &argv);

    int rank = -1;
    int size = -1;

    MPI_Comm_rank(MPI_COMM_WORLD, &rank);
    MPI_Comm_size(MPI_COMM_WORLD, &size);

    struct domain_t *domain = init(argc, argv, rank, size);

    // dump_domain(domain);

    int global_dim_y = domain->global_dim_y;
    int global_dim_x = domain->global_dim_x;
    int ntimes = domain->iterations_to_perform;

    double runtime = iterate(domain);
    double max_runtime = 0.0;
    MPI_Reduce(&runtime, &max_runtime, 1, MPI_DOUBLE, MPI_MAX, 0, MPI_COMM_WORLD);

    // dump_domain(domain);

    deinit(domain);

    if (0 == rank)
    {
        printf("[%3d] Runtime: %.6f sec\n", rank, runtime);
        printf("wall_seconds=%.6f  dim_y=%d  dim_x=%d  ntimes=%d  nprocs=%d\n",
               max_runtime, global_dim_y, global_dim_x, ntimes, size);
    }

    MPI_Finalize();

    return EXIT_SUCCESS;
}
