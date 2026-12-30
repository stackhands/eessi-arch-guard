---- MODULE EnvRuleLine ----
\* Models applyEnvRules in zig/main.zig and render in zig/envmap.zig.
\* Max stands for the Slurm 17.11 read of 4094 bytes.
EXTENDS Naturals, Sequences

CONSTANTS Max, RefuseAtLimit, DropEarlier, AcceptOver

Lines == <<1, Max, Max + 1>>

Fits(n) ==
    IF AcceptOver THEN TRUE
    ELSE IF RefuseAtLimit THEN n < Max
    ELSE n <= Max

VARIABLES idx, published

vars == <<idx, published>>

Init ==
    /\ idx = 1
    /\ published = << >>

Apply ==
    /\ idx \in 1..Len(Lines)
    /\ LET n == Lines[idx]
       IN published' =
            IF DropEarlier /\ n > Max
            THEN SelectSeq(published, LAMBDA x : x # 1)
            ELSE IF Fits(n) THEN Append(published, n)
            ELSE published
    /\ idx' = idx + 1

Done ==
    /\ idx = Len(Lines) + 1
    /\ UNCHANGED vars

Next == Apply \/ Done

Spec == Init /\ [][Next]_vars

ExactKept == idx = Len(Lines) + 1 => \E i \in 1..Len(published) : published[i] = Max

OverSkipped == idx = Len(Lines) + 1 => ~ \E i \in 1..Len(published) : published[i] = Max + 1

EarlierStays == idx = Len(Lines) + 1 => \E i \in 1..Len(published) : published[i] = 1
====
