The 41 fuzz seeds from `zig/fuzz_corpus/` are now string and byte literals in `zig/fuzz_corpus.zig`.
Each seed keeps its bytes.
The structured cpuinfo and JSON fuzz tests have seeds of their own.
The structured timeout test gains a seed that `parseTimeout` accepts.
Structured syslog seeds reach a unix path, a journal path and a port that `parseTarget` refuses.
The other structured tests gain the arms their original seeds skipped, including a cpuinfo seed with no flags line.
`zig build fuzz-corpus-check` refuses a binary file in `zig/fuzz_corpus/`.
It also refuses a `.bin` or `.gz` name in any letter case, a directory or a symlink.
Every test run under `zig build test`, `zig build fuzz-tests`, `zig build fuzz` and `zig build suite` waits for that check.
`zig build comparator` checks the 8 theorems of `FuzzSeeds` and the 22 theorems of `CompareConfig` and `SiteCheck`.
