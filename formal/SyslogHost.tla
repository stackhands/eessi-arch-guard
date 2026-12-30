---- MODULE SyslogHost ----
\* Models splitHostPort and formatTarget in zig/syslog.zig.
\* A host that contains both ':' and ']' cannot be written in brackets and parsed back.
EXTENDS Sequences

CONSTANTS KeepBoth, TypeBroken

Hosts == {"plain", "colon", "bracket", "both"}

Outcome(h) ==
    IF h = "both" /\ KeepBoth THEN "accepted"
    ELSE IF h = "both" THEN "refused"
    ELSE "accepted"

VARIABLES phase, kind, input, output

vars == <<phase, kind, input, output>>

Init ==
    /\ phase = IF TypeBroken THEN "lost" ELSE "start"
    /\ kind = "none"
    /\ input = <<>>
    /\ output = <<>>

Probe(h) ==
    /\ phase = "start"
    /\ phase' = "done"
    /\ kind' = "host"
    /\ input' = <<h>>
    /\ output' = <<Outcome(h)>>

Host == \E h \in Hosts : Probe(h)

Done ==
    /\ phase \in {"done", "lost"}
    /\ UNCHANGED vars

Next == Host \/ Done

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in {"start", "done"}
    /\ kind \in {"none", "host"}
    /\ (phase = "start" => kind = "none" /\ input = <<>> /\ output = <<>>)
    /\ (phase = "done" => kind = "host" /\ Len(input) = 1 /\ input[1] \in Hosts /\ Len(output) = 1)

HostReversible ==
    kind = "host" =>
        /\ (input[1] = "both" => output[1] = "refused")
        /\ (input[1] # "both" => output[1] = "accepted")
====
