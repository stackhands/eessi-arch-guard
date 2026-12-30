---- MODULE CompareConfig ----
\* Models diffDecision, envSame and terminated in zig/compare.zig, and loadCompareFile and runCompare in zig/main.zig.
EXTENDS Naturals

CONSTANTS WriteState, ReportSame, AcceptSymlink, AcceptNonRegular, AcceptMissing, AcceptNone, ReportTerminated, CompareRendered

VARIABLES phase, wroteCache, wroteState, same, diffs, kind, status, terminated, envLeft, envRight, envDiff

vars == <<phase, wroteCache, wroteState, same, diffs, kind, status, terminated, envLeft, envRight, envDiff>>

Kind == {"none", "missing", "symlink", "other", "regular"}

EnvChange == {"absent", "removed", "unset", "other"}

EnvRender(c) ==
    CASE c = "absent" -> "none"
      [] c = "removed" -> "unset"
      [] OTHER -> c

EnvSame(a, b) ==
    IF CompareRendered THEN EnvRender(a) = EnvRender(b) ELSE a = b

Refused ==
    \/ kind = "none" /\ ~AcceptNone
    \/ kind = "missing" /\ ~AcceptMissing
    \/ kind = "symlink" /\ ~AcceptSymlink
    \/ kind = "other" /\ ~AcceptNonRegular

Stopped == terminated /\ ~ReportTerminated

Init ==
    /\ phase = "start"
    /\ wroteCache = FALSE
    /\ wroteState = FALSE
    /\ same \in BOOLEAN
    /\ diffs = 0
    /\ kind \in Kind
    /\ status = "pending"
    /\ terminated \in BOOLEAN
    /\ envLeft \in EnvChange
    /\ envRight \in EnvChange
    /\ envDiff = FALSE

Compare ==
    /\ phase = "start"
    /\ phase' = "compared"
    /\ wroteCache' = IF WriteState THEN TRUE ELSE FALSE
    /\ wroteState' = IF WriteState THEN TRUE ELSE FALSE
    /\ status' = IF Refused \/ Stopped THEN "usage" ELSE "compared"
    /\ diffs' = IF Refused \/ Stopped THEN 0 ELSE IF same /\ ~ReportSame THEN 0 ELSE 1
    /\ envDiff' = IF Refused \/ Stopped THEN FALSE ELSE ~EnvSame(envLeft, envRight)
    /\ UNCHANGED <<same, kind, terminated, envLeft, envRight>>

Done ==
    /\ phase = "compared"
    /\ UNCHANGED vars

Next == Compare \/ Done

Spec == Init /\ [][Next]_vars

NoStateWrite == phase = "compared" => wroteCache = FALSE /\ wroteState = FALSE

IdenticalNoDiff == (phase = "compared" /\ status = "compared" /\ same) => diffs = 0

NoFileIsUsage == (phase = "compared" /\ kind = "none") => status = "usage"

MissingIsUsage == (phase = "compared" /\ kind = "missing") => status = "usage"

SymlinkRefused == (phase = "compared" /\ kind = "symlink") => status = "usage"

NonRegularRefused == (phase = "compared" /\ kind = "other") => status = "usage"

TerminatedIsUsage == (phase = "compared" /\ terminated) => status = "usage" /\ diffs = 0

StoredEnvCompared ==
    /\ EnvRender("removed") = "unset"
    /\ ((phase = "compared" /\ status = "compared") => envDiff = (envLeft # envRight))
====
