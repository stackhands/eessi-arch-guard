---- MODULE GuardLaunch ----
\* Models runArchdetect and applyLmod in zig/guard.zig.
EXTENDS Naturals

CONSTANTS BashForExecutable, DirectForPlain, BashLmod, ApplyScript

VARIABLES phase, executable, archMode, lmodMode, applied

vars == <<phase, executable, archMode, lmodMode, applied>>

Init ==
    /\ phase = "start"
    /\ executable \in BOOLEAN
    /\ archMode = "none"
    /\ lmodMode = "none"
    /\ applied = FALSE

Archdetect ==
    /\ phase = "start"
    /\ archMode' = IF executable THEN (IF BashForExecutable THEN "bash" ELSE "direct")
                   ELSE (IF DirectForPlain THEN "direct" ELSE "bash")
    /\ phase' = "archdetect"
    /\ UNCHANGED <<executable, lmodMode, applied>>

Purge ==
    /\ phase = "archdetect"
    /\ lmodMode' = IF BashLmod THEN "bash" ELSE "python"
    /\ applied' = ApplyScript
    /\ phase' = "purge"
    /\ UNCHANGED <<executable, archMode>>

Load ==
    /\ phase = "purge"
    /\ phase' = "load"
    /\ UNCHANGED <<executable, archMode, lmodMode, applied>>

Done ==
    /\ phase = "load"
    /\ UNCHANGED vars

Next == Archdetect \/ Purge \/ Load \/ Done

Spec == Init /\ [][Next]_vars

ExecutableArchdetectIsDirect == ~executable \/ archMode # "bash"

PlainArchdetectGoesToBash == executable \/ archMode # "direct"

LmodIsPython == lmodMode # "bash"

NoApplyScript == ~applied

====
