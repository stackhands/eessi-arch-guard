---- MODULE CpuFlagsTail ----
\* Models readCpuFlags in zig/guard.zig.
EXTENDS Naturals, Sequences

CONSTANTS Max, KeepCutTail, DropComplete, TreatExactAsCut

NL == "N"

CutFile == <<"F", NL, "W", "X", NL>>

ExactFile == <<"W", "W", "W", "W">>

VARIABLES phase, buf, saw, parsed

vars == <<phase, buf, saw, parsed>>

Init ==
    /\ Max = 4
    /\ Len(CutFile) = Max + 1
    /\ Len(ExactFile) = Max
    /\ phase = "read_cut"
    /\ buf = << >>
    /\ saw = FALSE
    /\ parsed = {}

ReadOf(file) ==
    IF Len(file) > Max THEN SubSeq(file, 1, Max) ELSE SubSeq(file, 1, Len(file))

SawOf(file) ==
    \/ Len(file) > Max
    \/ (TreatExactAsCut /\ file = ExactFile /\ Len(file) = Max)

EndsNl(s) ==
    Len(s) > 0 /\ s[Len(s)] = NL

TrimOf(raw, past) ==
    IF KeepCutTail \/ ~past \/ EndsNl(raw) THEN raw
    ELSE IF \E i \in 1..Len(raw) : raw[i] = NL
         THEN LET i == CHOOSE i \in 1..Len(raw) :
                        raw[i] = NL /\ \A j \in (i+1)..Len(raw) : raw[j] # NL
              IN SubSeq(raw, 1, i)
         ELSE << >>

LineId(file, line) ==
    IF file = ExactFile THEN "exact"
    ELSE IF Len(line) > 0 /\ line[1] = "F" THEN "complete"
    ELSE IF Len(line) > 0 /\ line[1] = "W" THEN "tail"
    ELSE "other"

LinesOf(s) ==
    IF s = << >> THEN << >>
    ELSE IF ~ \E i \in 1..Len(s) : s[i] = NL THEN << s >>
    ELSE LET i == CHOOSE i \in 1..Len(s) :
                    s[i] = NL /\ \A j \in 1..(i-1) : s[j] # NL
             head == IF i = 1 THEN << >> ELSE SubSeq(s, 1, i - 1)
             rest == IF i = Len(s) THEN << >> ELSE SubSeq(s, i + 1, Len(s))
         IN IF rest = << >> THEN << head >>
            ELSE IF ~ \E k \in 1..Len(rest) : rest[k] = NL THEN << head, rest >>
            ELSE LET k == CHOOSE k \in 1..Len(rest) :
                            rest[k] = NL /\ \A j \in 1..(k-1) : rest[j] # NL
                     head2 == IF k = 1 THEN << >> ELSE SubSeq(rest, 1, k - 1)
                 IN << head, head2 >>

IdsOf(file, raw, past) ==
    LET trimmed == TrimOf(raw, past)
        lines == LinesOf(trimmed)
        ids == { LineId(file, lines[i]) : i \in 1..Len(lines) }
    IN IF DropComplete /\ file = CutFile THEN ids \ {"complete"} ELSE ids

ReadCut ==
    /\ phase = "read_cut"
    /\ buf' = ReadOf(CutFile)
    /\ saw' = SawOf(CutFile)
    /\ phase' = "take_cut"
    /\ UNCHANGED parsed

TakeCut ==
    /\ phase = "take_cut"
    /\ parsed' = parsed \union IdsOf(CutFile, buf, saw)
    /\ phase' = "read_exact"
    /\ UNCHANGED <<buf, saw>>

ReadExact ==
    /\ phase = "read_exact"
    /\ buf' = ReadOf(ExactFile)
    /\ saw' = SawOf(ExactFile)
    /\ phase' = "take_exact"
    /\ UNCHANGED parsed

TakeExact ==
    /\ phase = "take_exact"
    /\ parsed' = parsed \union IdsOf(ExactFile, buf, saw)
    /\ phase' = "done"
    /\ UNCHANGED <<buf, saw>>

Done ==
    /\ phase = "done"
    /\ UNCHANGED vars

Next == ReadCut \/ TakeCut \/ ReadExact \/ TakeExact \/ Done

Spec == Init /\ [][Next]_vars

TailDropped == phase = "done" => "tail" \notin parsed

CompleteKept == phase = "done" => "complete" \in parsed

ExactKept == phase = "done" => "exact" \in parsed
====
