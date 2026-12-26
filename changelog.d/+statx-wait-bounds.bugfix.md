The native-cases listener-fd handoff ends within five seconds.
A closed handoff socket returns without waiting out that budget.
Collection and reaping of a statx-watched child stay bounded when no listener arrives.
A listener that reports HUP, ERR or NVAL without POLLIN is closed and leaves the poll set.
After the watched statx is continued, the listener is closed so a later receive is not issued.
Lean 4 and Temporal Logic of Actions checks cover the statx listener wait.
