---- MODULE SiteCheck ----
\* Models runMountImpl and finishMount in zig/sitetools.zig.
EXTENDS Naturals

CONSTANTS JsonLines, MissingStatus, ReadBare

VARIABLES phase, inputs, status, lines

vars == <<phase, inputs, status, lines>>

Init ==
    /\ phase = "start"
    /\ inputs \in {"present", "missing"}
    /\ status = 0
    /\ lines = 0

Usage ==
    /\ phase = "start"
    /\ inputs = "missing"
    /\ phase' = "reported"
    /\ status' = MissingStatus
    /\ lines' = JsonLines
    /\ UNCHANGED inputs

ReadTable ==
    /\ phase = "start"
    /\ \/ inputs = "present"
       \/ ReadBare = 1
    /\ phase' = "table"
    /\ UNCHANGED <<inputs, status, lines>>

ReportMount ==
    /\ phase = "table"
    /\ phase' = "reported"
    /\ status' \in {0, 1}
    /\ lines' = JsonLines
    /\ UNCHANGED inputs

Done ==
    /\ phase = "reported"
    /\ UNCHANGED vars

Next == Usage \/ ReadTable \/ ReportMount \/ Done

Spec == Init /\ [][Next]_vars

OneJsonLine == phase = "reported" => lines = 1

MissingInputIsUsage == inputs = "missing" /\ phase = "reported" => status = 2

TableNeedsInputs == phase = "table" => inputs = "present"
====
