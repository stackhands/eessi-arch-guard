---- MODULE StatxWait ----
\* Covers recvFd, takeStatx, collectPipes, waitRanBound and runTermOnStat in tests/native_cases.zig.
\* queued is the POLLIN notification. A receive runs only while that notification is waiting.
\* A listener that reports HUP, ERR or NVAL without POLLIN is dropped and is not read.
\* The listener is closed once the watched statx has sent SIGTERM.
EXTENDS Naturals

CONSTANTS Bound, Max, Handoff, Reap, RecvWhenIdle, IgnoreDeadline, SkipSignal, CompareAsSignal, PlainAsExit, SignalOther, IgnoreHandoff, IgnoreReap, ReadHangup, KeepAfterSignal, CorruptType

VARIABLES t, mode, queued, signaled, blocked, child, sawWatch, phase, h, r, listener, readHang

vars == <<t, mode, queued, signaled, blocked, child, sawWatch, phase, h, r, listener, readHang>>

Mode == {"compare", "plain"}

Init ==
    /\ t = 0
    /\ mode \in Mode
    /\ queued = "none"
    /\ signaled = FALSE
    /\ blocked = FALSE
    /\ child = "run"
    /\ sawWatch = FALSE
    /\ phase = "handoff"
    /\ h = 0
    /\ r = 0
    /\ listener = "wait"
    /\ readHang = FALSE

Watched(q) ==
    \/ /\ mode = "plain"
       /\ q # "none"
    \/ /\ mode = "compare"
       /\ q = "match"

Fire ==
    /\ ~SkipSignal
    /\ \/ Watched(queued)
       \/ /\ SignalOther
          /\ mode = "compare"
          /\ queued = "other"

Death ==
    IF mode = "compare"
    THEN IF CompareAsSignal THEN "sigterm" ELSE "exit2"
    ELSE IF PlainAsExit THEN "exit2" ELSE "sigterm"

HandoffTick ==
    /\ phase = "handoff"
    /\ listener = "wait"
    /\ h < Max
    /\ (\/ h < Handoff
        \/ IgnoreHandoff)
    /\ h' = h + 1
    /\ UNCHANGED <<t, mode, queued, signaled, blocked, child, sawWatch, phase, r, listener, readHang>>

HandoffFd ==
    /\ phase = "handoff"
    /\ listener = "wait"
    /\ listener' = "up"
    /\ phase' = "collect"
    /\ UNCHANGED <<t, mode, queued, signaled, blocked, child, sawWatch, h, r, readHang>>

HandoffTimeout ==
    /\ phase = "handoff"
    /\ listener = "wait"
    /\ h >= Handoff
    /\ listener' = "down"
    /\ phase' = "collect"
    /\ UNCHANGED <<t, mode, queued, signaled, blocked, child, sawWatch, h, r, readHang>>

Hang ==
    /\ phase = "collect"
    /\ listener = "up"
    /\ listener' = "down"
    /\ readHang' = (IF ReadHangup THEN TRUE ELSE readHang)
    /\ UNCHANGED <<t, mode, queued, signaled, blocked, child, sawWatch, phase, h, r>>

Issue(k) ==
    /\ phase = "collect"
    /\ child = "run"
    /\ ~blocked
    /\ queued = "none"
    /\ k \in {"other", "match"}
    /\ queued' = k
    /\ UNCHANGED <<t, mode, signaled, blocked, child, sawWatch, phase, h, r, listener, readHang>>

Recv ==
    /\ phase = "collect"
    /\ listener = "up"
    /\ ~blocked
    /\ child = "run"
    /\ (\/ queued # "none"
        \/ RecvWhenIdle)
    /\ IF queued = "none" THEN
         /\ blocked' = TRUE
         /\ listener' = listener
         /\ UNCHANGED <<t, mode, queued, signaled, child, sawWatch>>
       ELSE
         /\ blocked' = FALSE
         /\ queued' = "none"
         /\ sawWatch' = (sawWatch \/ Watched(queued))
         /\ signaled' = (signaled \/ Fire)
         /\ child' = (IF Fire THEN Death ELSE child)
         /\ listener' = (IF (Fire /\ ~KeepAfterSignal) THEN "down" ELSE listener)
         /\ UNCHANGED <<t, mode>>
    /\ UNCHANGED <<phase, h, r, readHang>>

Tick ==
    /\ phase = "collect"
    /\ ~blocked
    /\ child = "run"
    /\ t < Max
    /\ (\/ t < Bound
        \/ IgnoreDeadline)
    /\ t' = t + 1
    /\ UNCHANGED <<mode, queued, signaled, blocked, child, sawWatch, phase, h, r, listener, readHang>>

Kill ==
    /\ phase = "collect"
    /\ ~IgnoreDeadline
    /\ ~blocked
    /\ child = "run"
    /\ t >= Bound
    /\ child' = "killed"
    /\ queued' = "none"
    /\ UNCHANGED <<t, mode, signaled, blocked, sawWatch, phase, h, r, listener, readHang>>

\* A dropped listener cannot be read. The child keeps running until Kill.
\* With the deadline ignored, that wait stays put instead of deadlocking.
DroppedWaits ==
    /\ phase = "collect"
    /\ listener = "down"
    /\ child = "run"
    /\ UNCHANGED vars

CollectEnd ==
    /\ phase = "collect"
    /\ child \in {"exit2", "sigterm", "killed"}
    /\ phase' = "reap"
    /\ UNCHANGED <<t, mode, queued, signaled, blocked, child, sawWatch, h, r, listener, readHang>>

ReapTick ==
    /\ phase = "reap"
    /\ r < Max
    /\ (\/ r < Reap
        \/ IgnoreReap)
    /\ r' = r + 1
    /\ UNCHANGED <<t, mode, queued, signaled, blocked, child, sawWatch, phase, h, listener, readHang>>

ReapEnd ==
    /\ phase = "reap"
    /\ phase' = "done"
    /\ UNCHANGED <<t, mode, queued, signaled, blocked, child, sawWatch, h, r, listener, readHang>>

Done ==
    /\ \/ phase = "done"
       \/ blocked
    /\ UNCHANGED vars

Corrupt ==
    /\ CorruptType
    /\ ~signaled
    /\ listener' = "bad"
    /\ phase' = "done"
    /\ UNCHANGED <<t, mode, queued, signaled, blocked, child, sawWatch, h, r, readHang>>

Next ==
    \/ HandoffTick
    \/ HandoffFd
    \/ HandoffTimeout
    \/ Hang
    \/ Issue("other")
    \/ Issue("match")
    \/ Recv
    \/ Tick
    \/ Kill
    \/ DroppedWaits
    \/ CollectEnd
    \/ ReapTick
    \/ ReapEnd
    \/ Done
    \/ Corrupt

Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ t \in 0..Max
    /\ h \in 0..Max
    /\ r \in 0..Max
    /\ mode \in Mode
    /\ queued \in {"none", "other", "match"}
    /\ signaled \in BOOLEAN
    /\ blocked \in BOOLEAN
    /\ child \in {"run", "exit2", "sigterm", "killed"}
    /\ sawWatch \in BOOLEAN
    /\ phase \in {"handoff", "collect", "reap", "done"}
    /\ listener \in {"wait", "up", "down"}
    /\ readHang \in BOOLEAN

RecvOnlyWhenReady == blocked = FALSE

WaitBounded == t <= Bound

WatchedStatSignals == sawWatch => signaled

CompareExits2 == (mode = "compare" /\ signaled) => child = "exit2"

PlainDiesByTerm == (mode = "plain" /\ signaled) => child = "sigterm"

UnmatchedStaysQuiet == (mode = "compare" /\ ~sawWatch) => ~signaled

HandoffBounded == h <= Handoff

ReapBounded == r <= Reap

HangDropsListener == readHang = FALSE

ClosedAfterSignal == signaled => listener = "down"
====
