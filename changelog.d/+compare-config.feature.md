`--compare-config FILE` evaluates the guard decision under the configuration in use and under `FILE`.
It prints each decision field whose value differs.
The comparison writes no cache and no state.
Exit 0 means the decisions agree, exit 1 means a field differs, and exit 2 means a usage or read error.
With `--json`, the comparison is one JSON line with `schema_version` 1.
Lean 4 proves that identical configurations produce no differing field.
It also proves that identical fields produce no differing field for every list of fields.
The Temporal Logic of Actions model states that the comparison writes no cache and no state, and that identical decisions produce no differing field.
A call that does not return during the comparison exits 2 and writes nothing.
A SIGTERM during the comparison writes nothing and exits 2.
The Temporal Logic of Actions model also states that a comparison a SIGTERM stopped reports no differing field.
An environment variable is compared by its stored change, so a rule that sets it to unset differs from a rule that removes it.
A removal is still written as unset.
