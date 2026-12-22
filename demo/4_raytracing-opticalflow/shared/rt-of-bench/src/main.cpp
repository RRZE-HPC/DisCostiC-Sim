#include <cstring>
#include <sstream>
#include <omp.h>

#include <chrono>
#include <fstream>
#include <iomanip>
#include <string>
#include <cstdlib>
#include <vector>
#include <algorithm>
#include <iostream>
#include "json.hpp"

using json = nlohmann::json;

#include <mpi.h>

#include "ray-tracing.h"
#include "optical-flow.h"
#include "image.h"
#include "timer.h"


void parseCLA(int argc, char *const *argv, size_t &numLevels, size_t &supersampling, size_t &mgIterations,
              double &tStart, double &dt, size_t &numTimeSteps, size_t &numReps, bool &printImages, double &offset, double &scalingFactor) {
    // default values
    numLevels = 10;
    supersampling = 2;
    mgIterations = 10;
    dt = 1e-2;
    numTimeSteps = 4;
    numReps = 1;
    printImages = false;
    offset = 0.625;
    scalingFactor = 0.375;

    // override with command line arguments
    int i = 1;
    if (argc > i) numLevels = atoi(argv[i]);
    ++i;
    if (argc > i) supersampling = atoi(argv[i]);
    ++i;
    if (argc > i) mgIterations = atoi(argv[i]);
    ++i;
    if (argc > i) dt = atof(argv[i]);
    ++i;
    if (argc > i) numTimeSteps = atoi(argv[i]);
    ++i;
    if (argc > i) numReps = atoi(argv[i]);
    ++i;
    if (argc > i) printImages = atoi(argv[i]);
    ++i;
    if (argc > i) offset = atof(argv[i]);
    ++i;
    if (argc > i) scalingFactor = atof(argv[i]);
    ++i;


    int mpiRank;
    MPI_Comm_rank(MPI_COMM_WORLD, &mpiRank);
    tStart = mpiRank * dt * numTimeSteps;
}


void logEvent(const std::string& eventName, int phase, int rank, int iteration, std::string color) {
    static auto startTime = std::chrono::steady_clock::now();
    static std::ofstream traceFile("trace_rank" + std::to_string(rank) + ".json");
    static bool initialized = false;
    static bool firstEvent = true;

    if (!initialized) {
        traceFile << "[\n";  // start of JSON array
        initialized = true;
    }

    auto now = std::chrono::steady_clock::now();
    double timestamp = std::chrono::duration<double, std::micro>(now - startTime).count();

    json traceEvent = {
        {"name", eventName},
        {"ph", (phase == 1 ? "B" : "E")},
        {"ts", timestamp},
        {"pid", 0},
        {"tid", rank},
        {"cname", color},
        {"args", {
            {"iteration", iteration}
        }}
    };

    if (!firstEvent) {
        traceFile << ",\n";
    }
    traceFile << traceEvent.dump();
    firstEvent = false;
}

void closeTraceFile(int mpiRank) {
    std::ofstream traceFile("trace_rank" + std::to_string(mpiRank) + ".json", std::ios_base::app);
    if (traceFile.is_open()) {
        traceFile << "\n]";  // Close the JSON array
        std::cerr << "Closing trace file for rank " << mpiRank << "\n";  // Debugging
        traceFile.close();   // Explicitly close the file
        std::cerr << "Trace file closed for rank " << mpiRank << "\n";  // Debugging
    } else {
        std::cerr << "Error: Could not open trace file for rank " << mpiRank << "\n";
    }
}


int main(int argc, char *argv[]) {
    
    MPI_Init(&argc, &argv);
    //int provided;
    //MPI_Init_thread(&argc, &argv, MPI_THREAD_MULTIPLE, &provided);
    //if (provided < MPI_THREAD_MULTIPLE) {
        //printf("Threading support insufficient\n");
        //MPI_Abort(MPI_COMM_WORLD, 1);
    //}

#ifdef LIKWID_PERFMON
    LIKWID_MARKER_INIT;
#endif

    size_t numLevels, supersampling, mgIterations;
    double tStart, dt;
    size_t numTimeSteps, numReps;
    bool printImages;
    double offset, scalingFactor;
    parseCLA(argc, argv, numLevels, supersampling, mgIterations, tStart, dt, numTimeSteps, numReps, printImages, offset, scalingFactor);

    size_t nxOF = (1u << (numLevels - 1)) + 2;
    size_t nyOF = (1u << (numLevels - 1)) + 2;
    auto nxRT = supersampling * nxOF;
    auto nyRT = supersampling * nyOF;

    // allocate for ray tracer
    auto imgRT = new Color[nxRT * nyRT];
    auto imgPrintRT = new Color[nxOF * nyOF]; // image to print on (reduced) OF resolution

    // allocate for optical flow solver
    auto imgOF_0 = new double[nxOF * nyOF];
    auto imgOF_1 = new double[nxOF * nyOF];

    auto mgSolU = new double *[numLevels];
    auto mgSolV = new double *[numLevels];
    auto mgSolNewU = new double *[numLevels];
    auto mgSolNewV = new double *[numLevels];
    auto mgResU = new double *[numLevels];
    auto mgResV = new double *[numLevels];
    auto mgRhsU = new double *[numLevels];
    auto mgRhsV = new double *[numLevels];
    auto mgIxIx = new double *[numLevels];
    auto mgIxIy = new double *[numLevels];
    auto mgIyIy = new double *[numLevels];

    for (auto level = 0; level < numLevels; ++level) {
        auto nx = (1u << level) + 2;
        auto ny = (1u << level) + 2;

        for (auto ptr: {mgSolU, mgSolV, mgSolNewU, mgSolNewV, mgResU, mgResV, mgRhsU, mgRhsV, mgIxIx, mgIxIy, mgIyIy}) {
            ptr[level] = new double[nx * ny];
            memset(ptr[level], 0, nx * ny);
        }
    }

    // init MPI
    int mpiRank, numRanks;
    MPI_Comm_rank(MPI_COMM_WORLD, &mpiRank);
    MPI_Comm_size(MPI_COMM_WORLD, &numRanks);

    MPI_Request mpiReq;
    auto mpiBuffer = new Color[nxRT * nyRT];

    // allocate spheres
    numSpheres = 32;
    spheres = static_cast<Sphere *>(malloc(numSpheres * sizeof(Sphere)));
    if (0 == mpiRank)
        initSpheres(offset, scalingFactor);
    MPI_Bcast(spheres, numSpheres * (sizeof(Sphere) / sizeof(double)), MPI_DOUBLE, 0, MPI_COMM_WORLD);
    MPI_Barrier(MPI_COMM_WORLD);

    // prepare timers
    Timer timerRT("ray-tracing"), timerMap("map"), timerOF("optical-flow"), timerMPISend("mpi-send"), timerMPIRecv("mpi-recv");

    double timetillIter;
    
    if(mpiRank ==0 )
        std::cout << "Rank" << "," << "NITER" << "," << "TimePerReps" << "," << "Performance" << std::endl;


    //WARMUP STEPS
    for (size_t rep = 0; rep < 10; ++rep) {
        for (size_t tIt = 0; tIt < 2; ++tIt) {
            auto t = tStart + tIt * dt + rep * dt * 1.0 * numRanks;

            updateSpherePositions(t);

            // measurement
            // One rank has no neighbour. Recv-from-self deadlocks because the
            // matching send is skipped on the first repetition.
            if (numRanks > 1 && 1 == tIt && !(10 - 1 == rep && numRanks - 1 == mpiRank)) {
                MPI_Recv(imgRT, nxRT * nyRT * sizeof(Color) / sizeof(double), MPI_DOUBLE, (mpiRank + numRanks + 1) % numRanks, 0, MPI_COMM_WORLD, MPI_STATUS_IGNORE);
            } else {
                createImage(nxRT, nyRT, t, imgRT);
            }

            if (numRanks > 1 && 0 == tIt && !(0 == mpiRank && 0 == rep)) {
                memcpy(mpiBuffer, imgRT, nxRT * nyRT * sizeof(Color));
                MPI_Isend(mpiBuffer, nxRT * nyRT * sizeof(Color) / sizeof(double), MPI_DOUBLE, (mpiRank + numRanks - 1) % numRanks, 0, MPI_COMM_WORLD, &mpiReq);
            }

            mapImageToDouble(nxOF, nyOF, nxRT, imgRT, imgOF_1, supersampling);
            std::swap(imgOF_0, imgOF_1);

            if (tIt > 0) {
                initGradientsAndRHS(nxOF, nyOF, dt, imgOF_0, imgOF_1, mgIxIx[numLevels - 1], mgIxIy[numLevels - 1], mgIyIy[numLevels - 1], mgRhsU[numLevels - 1], mgRhsV[numLevels - 1]);
                for (auto level = numLevels - 1; level >= 1; --level)
                    coarsenOperator((1u << (level - 1)) + 2, (1u << (level - 1)) + 2, (1u << level) + 2, (1u << level) + 2,
                                    mgIxIx[level], mgIxIy[level], mgIyIy[level], mgIxIx[level - 1], mgIxIy[level - 1], mgIyIy[level - 1]);

                for (auto mgIt = 0; mgIt < mgIterations; ++mgIt)
                    multigrid(numLevels - 1, 2. / 3., mgRhsU, mgRhsV, mgSolU, mgSolV, mgSolNewU, mgSolNewV, mgResU, mgResV, mgIxIx, mgIxIy, mgIyIy);
            }
        }
    }

   //std::cout << "End of WarmUp loop" << std::endl;

    MPI_Barrier(MPI_COMM_WORLD);

    //std::cout << "Start of original Iterations" << std::endl;

    /* RTOF_IDLEWAVE_RANK/STEP/MULT: rank R at repetition S keeps doing extra
       ray traces until the injected time reaches MULT times that rank's median
       first-frame RT time over the earlier repetitions. Off unless all three
       are set. RTOF_IDLEWAVE_TARGET_S, if set and positive, replaces that
       target with a fixed time in seconds. One repetition is one simulator
       timestep. */
    int idle_rank = -1, idle_step = -1, idle_mult = 0;
    double idle_target_override = 0.0;
    {
        const char *env_rank = std::getenv("RTOF_IDLEWAVE_RANK");
        const char *env_step = std::getenv("RTOF_IDLEWAVE_STEP");
        const char *env_mult = std::getenv("RTOF_IDLEWAVE_MULT");
        const char *env_target = std::getenv("RTOF_IDLEWAVE_TARGET_S");
        if (env_rank && env_step && env_mult) {
            idle_rank = std::atoi(env_rank);
            idle_step = std::atoi(env_step);
            idle_mult = std::atoi(env_mult);
        }
        if (env_target && env_target[0])
            idle_target_override = std::atof(env_target);
    }
    const char *timing_path = std::getenv("RTOF_STEP_TIMING");
    const int timing = timing_path && timing_path[0];
    std::vector<double> log_comp, log_inj, log_wait;
    std::vector<double> settle;
    const char *frame_path = std::getenv("RTOF_FRAME_TIMING");
    const int frame_timing = frame_path && frame_path[0];
    std::vector<double> log_rt, log_of;
    if (timing) {
        log_comp.assign(numReps, 0.0);
        log_inj.assign(numReps, 0.0);
        log_wait.assign(numReps, 0.0);
    }
    if (frame_timing) {
        log_rt.assign(numReps * 8, 0.0);
        log_of.assign(numReps * 8, 0.0);
    }

    for (size_t rep = 0; rep < numReps; ++rep) {
        auto startRepsTime = std::chrono::steady_clock::now();
        double step_comp = 0.0, step_inj = 0.0;
        double step_t0 = timing ? MPI_Wtime() : 0.0;
        for (size_t tIt = 0; tIt < numTimeSteps + 1; ++tIt) {
            auto t = tStart + tIt * dt + rep * dt * numTimeSteps * numRanks;

            updateSpherePositions(t);

           // measurement
            if (numRanks > 1 && numTimeSteps == tIt && !(numReps - 1 == rep && numRanks - 1 == mpiRank)) {
                timerMPIRecv.start();
                logEvent("Recv", 1, mpiRank, rep, "terrible");
                {
                    MPI_Recv(imgRT, nxRT * nyRT * sizeof(Color) / sizeof(double), MPI_DOUBLE, (mpiRank + numRanks + 1) % numRanks, 0, MPI_COMM_WORLD, MPI_STATUS_IGNORE);
                }
                logEvent("Recv", 0, mpiRank, rep, "terrible");
                timerMPIRecv.stop();
            } else {
                timerRT.start();
                logEvent("RT", 1, mpiRank, rep, "cq_build_failed");
                {
                    double tc0 = (timing || frame_timing || (tIt == 0 && idle_mult > 0 && mpiRank == idle_rank && static_cast<int>(rep) < idle_step)) ? MPI_Wtime() : 0.0;
                    createImage(nxRT, nyRT, t, imgRT);
                    double tc1 = (timing || frame_timing || (tIt == 0 && idle_mult > 0 && mpiRank == idle_rank && static_cast<int>(rep) < idle_step)) ? MPI_Wtime() : 0.0;
                    if (timing)
                        step_comp += tc1 - tc0;
                    if (frame_timing && tIt < 8)
                        log_rt[rep * 8 + tIt] = tc1 - tc0;
                    if (tIt == 0 && idle_mult > 0 && mpiRank == idle_rank && static_cast<int>(rep) < idle_step)
                        settle.push_back(tc1 - tc0);
                }
                logEvent("RT", 0, mpiRank, rep, "cq_build_failed");
                timerRT.stop();

                if (tIt == 0 && idle_mult > 0 && mpiRank == idle_rank && static_cast<int>(rep) == idle_step) {
                    if (settle.empty()) {
                        std::cerr << "idlewave_delay ERROR: no settling samples" << std::endl;
                        MPI_Abort(MPI_COMM_WORLD, 1);
                    }
                    std::vector<double> sorted = settle;
                    std::sort(sorted.begin(), sorted.end());
                    double median = (sorted.size() % 2) ? sorted[sorted.size() / 2]
                        : 0.5 * (sorted[sorted.size() / 2 - 1] + sorted[sorted.size() / 2]);
                    double target = idle_target_override > 0.0
                        ? idle_target_override
                        : static_cast<double>(idle_mult) * median;
                    double tinj0 = MPI_Wtime();
                    double first25 = -1.0;
                    int extra = 0;
                    do {
                        createImage(nxRT, nyRT, t, imgRT);
                        ++extra;
                        if (extra == 25)
                            first25 = MPI_Wtime() - tinj0;
                    } while ((MPI_Wtime() - tinj0) < target && extra < 1000000);
                    double achieved = MPI_Wtime() - tinj0;
                    std::cout << "idlewave_delay rank=" << mpiRank
                              << " step=" << rep
                              << " median_first_comp_s=" << median
                              << " target_s=" << target
                              << " achieved_s=" << achieved
                              << " extra_ops=" << extra
                              << " first25_s=" << first25 << std::endl;
                    if (timing)
                        step_inj = achieved;
                }
            }

            if (numRanks > 1 && 0 == tIt && !(0 == mpiRank && 0 == rep)) {
                timerMPISend.start();
                logEvent("Send", 1, mpiRank, rep, "terrible");
                {
                    memcpy(mpiBuffer, imgRT, nxRT * nyRT * sizeof(Color));
                    MPI_Isend(mpiBuffer, nxRT * nyRT * sizeof(Color) / sizeof(double), MPI_DOUBLE, (mpiRank + numRanks - 1) % numRanks, 0, MPI_COMM_WORLD, &mpiReq);
                }
                logEvent("Send", 0, mpiRank, rep, "terrible");
                timerMPISend.stop();
            }

            timerMap.start();
            {
                double tc0 = timing ? MPI_Wtime() : 0.0;
                mapImageToDouble(nxOF, nyOF, nxRT, imgRT, imgOF_1, supersampling);
                std::swap(imgOF_0, imgOF_1);
                if (timing)
                    step_comp += MPI_Wtime() - tc0;
            }
            timerMap.stop();

            if (tIt > 0) {
                timerOF.start();
                logEvent("OF", 1, mpiRank, rep, "cq_build_running");
                {
                    double tc0 = (timing || frame_timing) ? MPI_Wtime() : 0.0;
                    initGradientsAndRHS(nxOF, nyOF, dt, imgOF_0, imgOF_1, mgIxIx[numLevels - 1], mgIxIy[numLevels - 1], mgIyIy[numLevels - 1], mgRhsU[numLevels - 1], mgRhsV[numLevels - 1]);
                    for (auto level = numLevels - 1; level >= 1; --level)
                        coarsenOperator((1u << (level - 1)) + 2, (1u << (level - 1)) + 2, (1u << level) + 2, (1u << level) + 2,
                                        mgIxIx[level], mgIxIy[level], mgIyIy[level], mgIxIx[level - 1], mgIxIy[level - 1], mgIyIy[level - 1]);

//                auto initRes = resNorm(nxOF, nyOF,
//                                       mgSolU[numLevels - 1], mgSolV[numLevels - 1],
//                                       mgIxIx[numLevels - 1], mgIxIy[numLevels - 1], mgIyIy[numLevels - 1],
//                                       mgRhsU[numLevels - 1], mgRhsV[numLevels - 1]);

                    for (auto mgIt = 0; mgIt < mgIterations; ++mgIt)
                        multigrid(numLevels - 1, 2. / 3., mgRhsU, mgRhsV, mgSolU, mgSolV, mgSolNewU, mgSolNewV, mgResU, mgResV, mgIxIx, mgIxIy, mgIyIy);

//                auto res = resNorm(nxOF, nyOF,
//                                   mgSolU[numLevels - 1], mgSolV[numLevels - 1],
//                                   mgIxIx[numLevels - 1], mgIxIy[numLevels - 1], mgIyIy[numLevels - 1],
//                                   mgRhsU[numLevels - 1], mgRhsV[numLevels - 1]);
//                std::cout << "Residual before / after " << mgIterations << " : " << initRes << " / " << res << std::endl;
                    double tc1 = (timing || frame_timing) ? MPI_Wtime() : 0.0;
                    if (timing)
                        step_comp += tc1 - tc0;
                    if (frame_timing && tIt < 8)
                        log_of[rep * 8 + tIt] = tc1 - tc0;
                }
                logEvent("OF", 0, mpiRank, rep, "cq_build_running");
                timerOF.stop();
            }

            // print images
            if (printImages) {
                if (tIt < numTimeSteps) {
                    mapImageToColor(nxOF, nyOF, nxRT, imgRT, imgPrintRT, supersampling);

                    std::stringstream filename;
                    filename << "../imageData/ray-tracing-" << std::setw(5) << std::setfill('0') << std::right << t / dt << ".raw";
                    printImage(nxOF, nyOF, imgPrintRT, filename.str());
                }
                if (tIt > 0) {
                    std::stringstream filename;
                    filename << "../imageData/optical-flow-" << std::setw(5) << std::setfill('0') << std::right << t / dt << ".raw";
                    printImage(nxOF, nyOF, mgSolU[numLevels - 1], mgSolV[numLevels - 1], filename.str());
                }
            }
        }

        if (numRanks > 1 && (mpiRank > 0 || rep > 0)) {
            logEvent("Wait", 1, mpiRank, rep, "terrible");
            MPI_Wait(&mpiReq, MPI_STATUS_IGNORE);
            logEvent("Wait", 0, mpiRank, rep, "terrible");
            mpiReq = MPI_REQUEST_NULL;
        }

        auto endRepsTime = std::chrono::steady_clock::now();
        std::chrono::duration<double> duration = endRepsTime - startRepsTime;
        double timeperIter = duration.count();
        if (timing) {
            double step_t1 = MPI_Wtime();
            log_comp[rep] = step_comp;
            log_inj[rep] = step_inj;
            log_wait[rep] = (step_t1 - step_t0) - step_comp - step_inj;
        }
        for (int rank = 0; rank < numRanks; ++rank) {
            if (mpiRank == rank)
                fprintf(stdout, "%d,%d,%.6f,%.6f\n", mpiRank, rep, timeperIter, 1.0/timeperIter);
                fflush(stdout);
                //std::cout << mpiRank << "," << rep << "," << timeperIter << "," << 1.0/timeperIter << std::endl;
        }

    }

    if (timing) {
        std::vector<double> local(numReps * 3);
        for (size_t s = 0; s < numReps; ++s) {
            local[3 * s + 0] = log_comp[s];
            local[3 * s + 1] = log_inj[s];
            local[3 * s + 2] = log_wait[s];
        }
        std::vector<double> all;
        if (mpiRank == 0)
            all.resize(static_cast<size_t>(numRanks) * numReps * 3);
        MPI_Gather(local.data(), static_cast<int>(numReps * 3), MPI_DOUBLE,
                   mpiRank == 0 ? all.data() : nullptr,
                   static_cast<int>(numReps * 3), MPI_DOUBLE, 0, MPI_COMM_WORLD);
        if (mpiRank == 0) {
            std::ofstream fp(timing_path);
            fp << "rank,step,t_comp,t_injected,t_wait\n";
            fp << std::scientific;
            fp.precision(9);
            for (int r = 0; r < numRanks; ++r) {
                for (size_t s = 0; s < numReps; ++s) {
                    size_t idx = (static_cast<size_t>(r) * numReps + s) * 3;
                    fp << r << "," << s << "," << all[idx] << "," << all[idx + 1] << "," << all[idx + 2] << "\n";
                }
            }
        }
    }

    if (frame_timing) {
        const int nslot = 8;
        std::vector<double> local(static_cast<size_t>(numReps) * nslot * 2);
        for (size_t s = 0; s < numReps; ++s) {
            for (int f = 0; f < nslot; ++f) {
                local[(s * nslot + f) * 2 + 0] = log_rt[s * 8 + f];
                local[(s * nslot + f) * 2 + 1] = log_of[s * 8 + f];
            }
        }
        std::vector<double> all;
        if (mpiRank == 0)
            all.resize(static_cast<size_t>(numRanks) * numReps * nslot * 2);
        MPI_Gather(local.data(), static_cast<int>(local.size()), MPI_DOUBLE,
                   mpiRank == 0 ? all.data() : nullptr,
                   static_cast<int>(local.size()), MPI_DOUBLE, 0, MPI_COMM_WORLD);
        if (mpiRank == 0) {
            std::ofstream fp(frame_path);
            fp << "rank,step,frame,t_rt,t_of\n";
            fp << std::scientific;
            fp.precision(9);
            for (int r = 0; r < numRanks; ++r) {
                for (size_t s = 0; s < numReps; ++s) {
                    for (int f = 0; f < nslot; ++f) {
                        size_t idx = ((static_cast<size_t>(r) * numReps + s) * nslot + f) * 2;
                        if (all[idx] == 0.0 && all[idx + 1] == 0.0)
                            continue;
                        fp << r << "," << s << "," << f << "," << all[idx] << "," << all[idx + 1] << "\n";
                    }
                }
            }
        }
    }

    closeTraceFile(mpiRank);
    
    for (auto timer: {timerRT, timerOF, timerMap, timerMPISend, timerMPIRecv})
        timer.gatherAndPrint(mpiRank, numRanks);

    // de-allocate MPI
    delete[] mpiBuffer;

    // de-allocate optical flow solver
    delete[] imgOF_0;
    delete[] imgOF_1;

    for (auto ptr: {mgSolU, mgSolV, mgSolNewU, mgSolNewV,
                    mgResU, mgResV, mgRhsU, mgRhsV, mgIxIx,
                    mgIxIy, mgIyIy}) {
        for (auto level = 0; level < numLevels; ++level)
            delete[] ptr[level];
        delete[] ptr;
    }

    // de-allocate ray tracer
    delete[] imgRT;
    delete[] imgPrintRT;

    free(spheres);

    MPI_Finalize();

#ifdef LIKWID_PERFMON
    LIKWID_MARKER_CLOSE;
#endif

    return 0;
}
