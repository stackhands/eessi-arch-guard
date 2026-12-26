`zig build fuzz` runs the fuzz tests of the eessi-arch-guard parsers in safe optimization.
`-Dfuzz-limit` sets the bound from 1 to 1000000 and defaults to 1000.
The step fails when Zig 0.17.1 prints a fuzz crash and still exits 0.
`zig build unit-debug` runs the unit tests in an unstripped Debug build that keeps error and allocation traces.
`zig build comparator` checks the new Lean 4 theorems against `formal/ComparatorChallenges/`.
