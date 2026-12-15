# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Isolate SBCL 2.6.10 top-level batching with compiler_cost.py inputs."""
import csv
import random
import sys

import compiler_cost as cost


def main():
    rng = random.Random(690)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["sample", "case", "threshold", "definitions", "repeats", "ms_per_file", "bytes"])
    for sample in range(11):
        for case in rng.sample(["simple", "loops", "constants"], 3):
            for threshold in rng.sample([0, 20], 2):
                command = [*cost.SBCL, "--eval", f"(setf sb-c::top-level-lambda-max {threshold})"]
                for row in cost.measure("sbcl", [100], constants=case == "constants",
                                        loops=case == "loops", sbcl=command):
                    writer.writerow([sample, case, threshold, *row])
                sys.stdout.flush()


if __name__ == "__main__":
    main()
