`--check-config [FILE]` reports each line of a configuration file that the guard or the site package ignores or refuses.
Each finding gives the line number and the reason.
The site package keys `hide_toolchains`, `warn_accel_mismatch` and `usage_tracking` are accepted on any line.
Without `FILE`, the check reads `/etc/eessi-arch-guard.conf` or the `eessi-arch-guard.conf` beside the program.
The file may be owned by any user.
The check reads a regular file and refuses a symbolic link.
The check runs no chain, writes no cache and sends no syslog event.
Exit 0 means no line is reported, exit 1 means a line is reported, and exit 2 means a read error.
A call still running 5 seconds after the time limit and a SIGTERM also exit 2.
With `--json`, the findings are one JSON line with `schema_version` 1.
Lean 4 and Temporal Logic of Actions check the line numbers, the accepted site package keys and the exit status.
`zig build comparator` checks the 5 theorems of `CheckConfig` and the 18 theorems of `EnvRuleLine`, `Explain` and `GuardLaunch`.
