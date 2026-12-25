`--explain` prints the recorded European Environment for Scientific Software Installations (EESSI) target, the target detected on this node, and whether the guard reloads the module stack or keeps it.
The explanation is read-only and writes no cache and no state.
`--json` prints that explanation as one line with `kind` `explain` and `schema_version` 1.
`--explain --strict` exits 78 when the decision is `failed`, and exits 0 otherwise.
`--explain` replaces `--shell`, `--dry-run` and `--check-submit` when they are given together.
Lean 4 accepts `formal/Explain.lean`, which states that the explained decision is the decision the guard reaches for any inputs and that a failed strict decision exits 78.
Lean 4 accepts that an empty recorded field uses the environment and that a non-empty field from the decision is kept.
The Temporal Logic of Actions model `formal/Explain.tla` states that the explanation writes no state, that the explained action is the guard action, that a failed strict decision exits 78, and that `--explain` replaces the other modes.
