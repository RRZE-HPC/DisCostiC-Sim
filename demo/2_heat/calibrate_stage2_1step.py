#!/usr/bin/env python3
#    \Copyright © 2026 HPC, FAU Erlangen-Nuremberg. All rights reserved.
#
# Purpose: Calibrate the Stage 2 one-timestep penalty into penalty_active_1step.tsv.

import calibrate_penalties

if __name__ == "__main__":
    raise SystemExit(calibrate_penalties.main(["--stage2-1step"]))
