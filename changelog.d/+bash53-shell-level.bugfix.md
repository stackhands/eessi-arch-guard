The restore helper reads `SHLVL` as the `bash` on the module environment's `PATH` reads it.
Bash 5.3 and later skip any trailing white space after the digits.
With Bash 5.3, a fragment `SHLVL` of `5` and a newline ends at 4.
Bash 5.2 and earlier still skip only a trailing space or tab.
`tests/verify_harness.zig` expects the shell level of the Bash release it runs.
`tests/claim_check.zig` compares incoming and fragment shell levels that end in a newline, carriage return, vertical tab or form feed against that Bash.
`zig build comparator` checks the 6 theorems of `BashNumber` and the 18 theorems of `ShellBook` and `CpuFlagsTail`.
