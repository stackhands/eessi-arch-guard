---- MODULE CheckConfig ----
\* Models checkConfigBytes, knownKey and exitStatus in zig/checkconfig.zig,
\* and runCheckConfig in zig/main.zig.
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS ShiftLine, ReportClean, RefuseSite, DropBad, ExitZero, WriteState, TypeBroken

Kinds == {"clean", "site", "bad"}

Reported(k) ==
    CASE k = "bad" -> ~DropBad
      [] k = "site" -> RefuseSite
      [] OTHER -> ReportClean

RECURSIVE Scan(_, _)
Scan(lines, n) ==
    IF n > Len(lines) THEN <<>>
    ELSE IF Reported(lines[n])
         THEN <<IF ShiftLine THEN n + Len(lines) ELSE n>> \o Scan(lines, n + 1)
         ELSE Scan(lines, n + 1)

Status(found) == IF Len(found) = 0 \/ ExitZero THEN 0 ELSE 1

Files == {<<a>> : a \in Kinds}
         \cup {<<a, b>> : a \in Kinds, b \in Kinds}
         \cup {<<a, b, c>> : a \in Kinds, b \in Kinds, c \in Kinds}

VARIABLES phase, input, found, status, wrote

vars == <<phase, input, found, status, wrote>>

Init ==
    /\ phase = IF TypeBroken THEN "lost" ELSE "start"
    /\ input = <<>>
    /\ found = <<>>
    /\ status = 0
    /\ wrote = FALSE

Check(f) ==
    /\ phase = "start"
    /\ phase' = "done"
    /\ input' = f
    /\ found' = Scan(f, 1)
    /\ status' = Status(Scan(f, 1))
    /\ wrote' = WriteState

Done ==
    /\ phase \in {"done", "lost"}
    /\ UNCHANGED vars

Next == (\E f \in Files : Check(f)) \/ Done

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in {"start", "done"}
    /\ status \in {0, 1}
    /\ wrote \in BOOLEAN
    /\ \A i \in 1..Len(input) : input[i] \in Kinds
    /\ \A i \in 1..Len(found) : found[i] \in Nat

RealLines ==
    phase = "done" => \A i \in 1..Len(found) : found[i] \in 1..Len(input)

CleanHasNone ==
    phase = "done" /\ (\A i \in 1..Len(input) : input[i] = "clean") => found = <<>>

SiteAccepted ==
    phase = "done" /\ (\A i \in 1..Len(input) : input[i] = "site") => found = <<>>

BadReported ==
    phase = "done" => Len(found) >= Cardinality({i \in 1..Len(input) : input[i] = "bad"})

ExitFollowsFindings ==
    phase = "done" => status = (IF Len(found) = 0 THEN 0 ELSE 1)

NoStateWrite == ~wrote
====
