---- MODULE FuzzInputs ----
\* Models the fuzz and unit-debug steps in build.zig and the parsers the fuzz tests check.
EXTENDS Naturals, Sequences, FiniteSets

CONSTANTS Mode, Limit, DebugStrip, CgroupEscape, CgroupClimb, CpuOver, TimeoutZero, ArgsFirst, ConfigPast, SyslogDrop, PenZero, JsonSpace, EnvLast, LineKept, LowerKept, TypeBroken

VARIABLES phase, mode, limit, lane, kind, input, output

vars == <<phase, mode, limit, lane, kind, input, output>>

UpTo(n, S) == UNION {[1..k -> S] : k \in 0..n}

\* cgroup directories
Parts == {"down", "up", "here", "nul"}
Paths == UpTo(3, Parts)

RECURSIVE Escapes(_, _)
Escapes(depth, parts) ==
    IF parts = <<>> THEN FALSE
    ELSE LET p == Head(parts) r == Tail(parts) IN
         IF p = "nul" THEN TRUE
         ELSE IF p = "up" THEN IF depth = 0 THEN TRUE ELSE Escapes(depth - 1, r)
         ELSE IF p = "down" THEN Escapes(depth + 1, r)
         ELSE Escapes(depth, r)

RECURSIVE Confine(_, _)
Confine(depth, parts) ==
    IF parts = <<>> THEN [ok |-> TRUE, depth |-> depth]
    ELSE LET p == Head(parts) r == Tail(parts) IN
         IF p = "nul" THEN
             IF CgroupEscape THEN Confine(depth, r) ELSE [ok |-> FALSE, depth |-> 0]
         ELSE IF p = "up" THEN
             IF depth = 0 THEN
                 IF CgroupEscape THEN Confine(depth, r) ELSE [ok |-> FALSE, depth |-> 0]
             ELSE IF CgroupClimb THEN [ok |-> FALSE, depth |-> 0]
             ELSE Confine(depth - 1, r)
         ELSE IF p = "down" THEN Confine(depth + 1, r)
         ELSE Confine(depth, r)

DepthText(n) == CASE n = 0 -> "0" [] n = 1 -> "1" [] n = 2 -> "2" [] n = 3 -> "3"
ConfineOut(parts) ==
    LET c == Confine(0, parts) IN
    IF c.ok THEN <<"ok", DepthText(c.depth)>> ELSE <<"refused", "0">>

\* cpu ids
CpuMax == 4096
CpuIds == {0, 7, 4095, 4096}
CpuLists == (UpTo(2, CpuIds) \ {<<>>})
CpuOk(ids) == \A i \in 1..Len(ids) : ids[i] < CpuMax
ParseCpu(ids) == IF CpuOver THEN TRUE ELSE CpuOk(ids)

\* timeout
TimeoutMax == 8
Timeouts == {0, 1, 3, 8, 9}
TimeoutOk(v) == (v > 0) /\ (v =< TimeoutMax)
ParseTimeout(v) == IF TimeoutZero /\ v = 0 THEN TRUE ELSE TimeoutOk(v)

\* arguments
ArgValues == {1, 2}
ArgLists == (UpTo(3, ArgValues) \ {<<>>})
RECURSIVE LastOf(_)
LastOf(xs) == IF Len(xs) = 1 THEN Head(xs) ELSE LastOf(Tail(xs))
ChosenArg(xs) == IF ArgsFirst THEN Head(xs) ELSE LastOf(xs)

\* configuration
CfgLines == {"k1", "k2", "comment", "section"}
Configs == UpTo(3, CfgLines)
RECURSIVE FlatKeys(_)
FlatKeys(xs) ==
    IF xs = <<>> THEN <<>>
    ELSE LET x == Head(xs) r == Tail(xs) IN
         IF x = "section" THEN IF ConfigPast THEN FlatKeys(r) ELSE <<>>
         ELSE IF x = "comment" THEN FlatKeys(r)
         ELSE <<x>> \o FlatKeys(r)
RECURSIVE KeysBeforeSection(_)
KeysBeforeSection(xs) ==
    IF xs = <<>> THEN <<>>
    ELSE LET x == Head(xs) r == Tail(xs) IN
         IF x = "section" THEN <<>>
         ELSE IF x = "comment" THEN KeysBeforeSection(r)
         ELSE <<x>> \o KeysBeforeSection(r)

\* syslog targets
Schemes == {"unix", "journal", "udp", "tcp"}
Hosts == {1, 2}
Ports == {0, 514, 65535, 65536}
Targets == [scheme : Schemes, host : Hosts, port : Ports]
ValidTarget(t) ==
    IF t.scheme \in {"unix", "journal"} THEN t.port = 0
    ELSE (t.port > 0) /\ (t.port =< 65535)
Render(t) == IF SyslogDrop THEN <<t.scheme, t.host>> ELSE <<t.scheme, t.host, t.port>>
ParseTarget(toks) ==
    IF Len(toks) # 3 THEN [ok |-> FALSE, scheme |-> "unix", host |-> 1, port |-> 0]
    ELSE LET t == [scheme |-> toks[1], host |-> toks[2], port |-> toks[3]] IN
         IF ValidTarget(t) THEN [ok |-> TRUE, scheme |-> t.scheme, host |-> t.host, port |-> t.port]
         ELSE [ok |-> FALSE, scheme |-> "unix", host |-> 1, port |-> 0]

\* PEN
Digits == {0, 1, 2}
Pens == (UpTo(3, Digits) \ {<<>>})
RECURSIVE DropZeros(_)
DropZeros(xs) ==
    IF xs = <<>> THEN <<>>
    ELSE IF Head(xs) = 0 THEN DropZeros(Tail(xs))
    ELSE xs
ParsePen(xs) == IF PenZero THEN xs ELSE DropZeros(xs)

\* JSON
JToks == {"space", "comma", "colon", "str", "strspace"}
Jsons == UpTo(3, JToks)
RECURSIVE Compact(_)
Compact(xs) ==
    IF xs = <<>> THEN <<>>
    ELSE LET x == Head(xs) r == Tail(xs) IN
         IF x = "space" /\ ~JsonSpace THEN Compact(r)
         ELSE <<x>> \o Compact(r)
RECURSIVE Commas(_)
Commas(xs) ==
    IF xs = <<>> THEN <<>>
    ELSE LET x == Head(xs) r == Tail(xs) IN
         IF x \in {"comma", "colon"} THEN <<x, "space">> \o Commas(r)
         ELSE <<x>> \o Commas(r)

\* environment
EnvKeys == {1, 2}
EnvVals == {1, 2}
EnvEntries == [key : EnvKeys, val : EnvVals]
Envs == (UpTo(3, EnvEntries) \ {<<>>})
RECURSIVE Lookup(_, _)
Lookup(k, xs) ==
    IF xs = <<>> THEN 0
    ELSE IF Head(xs).key = k THEN
        IF EnvLast THEN
            LET later == Lookup(k, Tail(xs)) IN IF later = 0 THEN Head(xs).val ELSE later
        ELSE Head(xs).val
    ELSE Lookup(k, Tail(xs))
RECURSIVE FirstLookup(_, _)
FirstLookup(k, xs) ==
    IF xs = <<>> THEN 0
    ELSE IF Head(xs).key = k THEN Head(xs).val
    ELSE FirstLookup(k, Tail(xs))

\* lines
LToks == {"ch", "lf", "cr"}
Texts == UpTo(3, LToks)
IsEnd(x) == x \in {"lf", "cr"}
RECURSIVE SplitGo(_, _, _)
SplitGo(xs, cur, afterCr) ==
    IF xs = <<>> THEN IF cur = <<>> THEN <<>> ELSE <<cur>>
    ELSE LET x == Head(xs) r == Tail(xs) IN
         IF IsEnd(x) /\ ~LineKept THEN
             IF x = "lf" /\ afterCr THEN SplitGo(r, <<>>, FALSE)
             ELSE <<cur>> \o SplitGo(r, <<>>, x = "cr")
         ELSE SplitGo(r, Append(cur, x), FALSE)
SplitLines(xs) == SplitGo(xs, <<>>, FALSE)
NoEnds(lines) == \A i \in 1..Len(lines) : \A j \in 1..Len(lines[i]) : ~IsEnd(lines[i][j])

\* lower
Bytes == {48, 65, 90, 97}
ByteLists == UpTo(2, Bytes)
LowerByte(b) ==
    IF b >= 65 /\ b <= 90 THEN IF LowerKept THEN b ELSE b + 32
    ELSE b
Lower(xs) == [i \in 1..Len(xs) |-> LowerByte(xs[i])]
UpperLeft(xs) == \E i \in 1..Len(xs) : xs[i] >= 65 /\ xs[i] <= 90

\* fuzz limit requests
Requests == {0, 1, 1000, 1000000, 1000001}
AcceptLimit(v) ==
    IF Limit = 0 THEN (v =< 1000000)
    ELSE (v > 0) /\ (v =< 1000000)

Init ==
    /\ phase = IF TypeBroken THEN "lost" ELSE "start"
    /\ mode = Mode
    /\ limit = Limit
    /\ lane = IF DebugStrip THEN "stripped" ELSE "traced"
    /\ kind = "none"
    /\ input = <<>>
    /\ output = <<>>

Probe(k, i, o) ==
    /\ phase = "start"
    /\ phase' = "done"
    /\ kind' = k
    /\ input' = i
    /\ output' = o
    /\ UNCHANGED <<mode, limit, lane>>

Cgroup == \E parts \in Paths : Probe("cgroup", parts, ConfineOut(parts))
Cpu == \E ids \in CpuLists : Probe("cpu", ids, <<IF ParseCpu(ids) THEN "accepted" ELSE "refused">>)
Timeout == \E v \in Timeouts : Probe("timeout", <<v>>, <<IF ParseTimeout(v) THEN "accepted" ELSE "refused">>)
Args == \E xs \in ArgLists : Probe("args", xs, <<ChosenArg(xs)>>)
Config == \E xs \in Configs : Probe("config", xs, FlatKeys(xs))
Syslog == \E t \in Targets :
    LET p == ParseTarget(Render(t)) IN
    Probe("syslog", <<t.scheme, t.host, t.port>>,
          IF p.ok THEN <<"ok", p.scheme, p.host, p.port>> ELSE <<"refused">>)
Pen == \E xs \in Pens : Probe("pen", xs, ParsePen(xs))
Json == \E xs \in Jsons :
    Probe("json", xs, <<Compact(Compact(xs)), Compact(xs), Compact(Commas(Compact(xs)))>>)
Env == \E xs \in Envs : Probe("env", xs, <<Lookup(Head(xs).key, xs)>>)
Lines == \E xs \in Texts : Probe("lines", xs, SplitLines(xs))
LowerA == \E xs \in ByteLists : Probe("lower", xs, <<Lower(Lower(xs)), Lower(xs)>>)
LimitProbe == \E v \in Requests : Probe("limit", <<v>>, <<IF AcceptLimit(v) THEN "accepted" ELSE "refused">>)

Done ==
    /\ phase \in {"done", "lost"}
    /\ UNCHANGED vars

Next == Cgroup \/ Cpu \/ Timeout \/ Args \/ Config \/ Syslog \/ Pen \/ Json \/ Env \/ Lines \/ LowerA \/ LimitProbe \/ Done

Spec == Init /\ [][Next]_vars

Kinds == {"none", "cgroup", "cpu", "timeout", "args", "config", "syslog", "pen", "json", "env", "lines", "lower", "limit"}

TypeOK ==
    /\ phase \in {"start", "done"}
    /\ mode \in {"debug", "safe", "fast", "small"}
    /\ limit \in Nat
    /\ lane \in {"traced", "stripped"}
    /\ kind \in Kinds
    /\ (phase = "start" => kind = "none" /\ input = <<>> /\ output = <<>>)
    /\ (phase = "done" => kind # "none")

FuzzUsesSafe == mode = "safe"

FuzzBounded ==
    /\ (limit > 0) /\ (limit =< 1000000)
    /\ (kind = "limit" /\ output[1] = "accepted" => (input[1] > 0) /\ (input[1] =< 1000000))

DebugLaneTraced == lane = "traced"

CgroupStaysInside ==
    kind = "cgroup" => (Escapes(0, input) => output[1] = "refused")

CgroupClimbKept ==
    kind = "cgroup" =>
        /\ (~Escapes(0, input) => output[1] = "ok")
        /\ (Len(input) >= 2 /\ input[1] = "down" /\ input[2] = "up" =>
                output = ConfineOut(SubSeq(input, 3, Len(input))))

CpuIdsBounded ==
    kind = "cpu" =>
        /\ (output[1] = "accepted" => CpuOk(input))
        /\ (CpuOk(input) => output[1] = "accepted")

TimeoutPositive ==
    kind = "timeout" =>
        /\ (output[1] = "accepted" => TimeoutOk(input[1]))
        /\ (TimeoutOk(input[1]) => output[1] = "accepted")

ArgsLastWins ==
    kind = "args" => output[1] = input[Len(input)]

ConfigStops ==
    kind = "config" => output = KeysBeforeSection(input)

SyslogRoundTrips ==
    kind = "syslog" =>
        LET t == [scheme |-> input[1], host |-> input[2], port |-> input[3]] IN
        ValidTarget(t) => output = <<"ok", t.scheme, t.host, t.port>>

PenCanonical ==
    kind = "pen" =>
        /\ (output # <<>> => output[1] # 0)
        /\ (output = <<>> => \A i \in 1..Len(input) : input[i] = 0)

JsonCompact ==
    kind = "json" =>
        /\ output[1] = output[2]
        /\ output[3] = output[2]

EnvFirstWins ==
    kind = "env" => output[1] = FirstLookup(Head(input).key, input)

LinesSplit ==
    kind = "lines" => NoEnds(output)

LowerMaps ==
    kind = "lower" =>
        /\ output[1] = output[2]
        /\ ~UpperLeft(output[2])
====
