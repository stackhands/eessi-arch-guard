---- MODULE BashNumber ----
\* Models bashNumber, bashReleaseIn, hostBashRelease and hostShlvlAfter in zig/guard.zig.
EXTENDS Naturals

CONSTANTS OldSkipsAll, NewSkipsBlanks, KeepWord, EarlyRelease, UnknownIsNew, IgnoreHost, TypeBroken

Hosts == {"bash52", "bash53", "unknown"}
Tails == {"none", "blank", "newline", "word"}

Release(h) ==
    CASE h = "bash53" -> "bash53"
      [] h = "bash52" -> IF EarlyRelease THEN "bash53" ELSE "bash52"
      [] OTHER -> IF UnknownIsNew THEN "bash53" ELSE "bash52"

Skips(r, t) ==
    CASE t = "none" -> TRUE
      [] t = "blank" -> TRUE
      [] t = "newline" -> IF r = "bash53" THEN ~NewSkipsBlanks ELSE OldSkipsAll
      [] OTHER -> KeepWord

\* 0 stands for an unreadable level.
Number(r, t) == IF Skips(r, t) THEN 5 ELSE 0

Differs(t) == Number("bash52", t) # Number("bash53", t)

VARIABLES phase, host, tail, release, read, level

vars == <<phase, host, tail, release, read, level>>

Init ==
    /\ phase = IF TypeBroken THEN "lost" ELSE "start"
    /\ host \in Hosts
    /\ tail \in Tails
    /\ release = "bash52"
    /\ read = FALSE
    /\ level = 0

Inspect ==
    /\ phase = "start"
    /\ phase' = "inspected"
    /\ read' = (Differs(tail) /\ ~IgnoreHost)
    /\ release' = IF Differs(tail) /\ ~IgnoreHost THEN Release(host) ELSE "bash52"
    /\ UNCHANGED <<host, tail, level>>

Parse ==
    /\ phase = "inspected"
    /\ phase' = "done"
    /\ level' = Number(release, tail)
    /\ UNCHANGED <<host, tail, release, read>>

Done ==
    /\ phase \in {"done", "lost"}
    /\ UNCHANGED vars

Next == Inspect \/ Parse \/ Done

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in {"start", "inspected", "done"}
    /\ host \in Hosts
    /\ tail \in Tails
    /\ release \in {"bash52", "bash53"}
    /\ read \in BOOLEAN
    /\ level \in {0, 5}

OldRejectsNewline ==
    phase = "done" /\ host = "bash52" /\ tail = "newline" => level = 0

NewSkipsNewline ==
    phase = "done" /\ host = "bash53" /\ tail = "newline" => level = 5

WordUnreadable ==
    phase = "done" /\ tail = "word" => level = 0

ReleaseFollowsHost ==
    read => release = (IF host = "bash53" THEN "bash53" ELSE "bash52")

UnknownHostIsOld ==
    phase = "done" /\ host = "unknown" /\ tail = "newline" => level = 0

ReadOnlyOnDifference ==
    phase # "start" => read = (tail = "newline")
====
