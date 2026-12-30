---- MODULE Explain ----
\* Models explainAction, guardAction and explainExit in zig/explain.zig.
\* The explanation writes no cache and no state.
EXTENDS Naturals

CONSTANTS WritesDuringExplain, FlipExplain, WrongStrictExit, RunShell, RunDry, RunSubmit

VARIABLES phase, wrote, same, restoreReady, guard, explained, strict, exitCode, shellOut, dryReport, submitRan

vars == <<phase, wrote, same, restoreReady, guard, explained, strict, exitCode, shellOut, dryReport, submitRan>>

GuardOf(s, r) == IF s \/ ~r THEN "keep" ELSE "reload"

ExplainOf(s, r) ==
    IF FlipExplain
    THEN IF GuardOf(s, r) = "keep" THEN "reload" ELSE "keep"
    ELSE GuardOf(s, r)

StatusOf(s, r, st) ==
    IF WrongStrictExit THEN 0
    ELSE IF ~s /\ ~r /\ st THEN 78 ELSE 0

Init ==
    /\ phase = "start"
    /\ wrote = FALSE
    /\ same = FALSE
    /\ restoreReady = FALSE
    /\ guard = "keep"
    /\ explained = "keep"
    /\ strict = FALSE
    /\ exitCode = 0
    /\ shellOut = FALSE
    /\ dryReport = FALSE
    /\ submitRan = FALSE

Explain ==
    /\ phase = "start"
    /\ \E s, r, st \in BOOLEAN :
        /\ same' = s
        /\ restoreReady' = r
        /\ strict' = st
        /\ guard' = GuardOf(s, r)
        /\ explained' = ExplainOf(s, r)
        /\ exitCode' = StatusOf(s, r, st)
    /\ wrote' = WritesDuringExplain
    /\ shellOut' = RunShell
    /\ dryReport' = RunDry
    /\ submitRan' = RunSubmit
    /\ phase' = "explained"

Done ==
    /\ phase = "explained"
    /\ UNCHANGED vars

Next == Explain \/ Done

Spec == Init /\ [][Next]_vars

WritesNoState == ~wrote

ExplainedIsGuard == phase = "explained" => explained = guard

StrictFailedIs78 ==
    phase = "explained" => exitCode = (IF ~same /\ ~restoreReady /\ strict THEN 78 ELSE 0)

ExplainReplacesModes ==
    phase = "explained" => ~shellOut /\ ~dryReport /\ ~submitRan

====
