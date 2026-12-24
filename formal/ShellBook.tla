---- MODULE ShellBook ----
\* Models the SHLVL and PWD bookkeeping of applyLmod, adjustLevel and namesWorkingDirectory in zig/guard.zig.
EXTENDS Integers

CONSTANTS WrongUntouched, WrongSourced, WrongCap, WrongPwd, WrongCleared, WrongLogical, WrongCwd, WrongNamedSet, WrongNamedClear

VARIABLES phase, scenario, shlvl, pwd

vars == <<phase, scenario, shlvl, pwd>>

Scenarios == {"untouched", "sourced", "capped", "wrapped", "pwd_set", "pwd_clear", "pwd_cwd", "pwd_logical",
              "pwd_set_named", "pwd_clear_named"}

\* The old PWD names the working directory in these scenarios.
Named == {"pwd_logical", "pwd_set_named", "pwd_clear_named"}

\* A level is [n |-> integer, min |-> boolean].
\* min = TRUE stands for 2147483648, whose low 32 bits are the most negative signed 32-bit integer.
\* Bash adjust_shell_level: the low 32 bits plus delta wrap at 32 bits.
\* A negative sum becomes 0, and a sum of 1000 or more becomes 1.
Level(n) == [n |-> n, min |-> FALSE]
Adjust(level, delta) ==
    LET sum == IF level.min THEN (IF delta = -1 THEN 1000 ELSE -1) ELSE level.n + delta
    IN Level(IF sum < 0 THEN 0
             ELSE IF sum >= 1000 /\ ~WrongCap THEN 1
             ELSE sum)

Init ==
    /\ phase = "start"
    /\ scenario \in Scenarios
    /\ shlvl = Level(5)
    /\ pwd = IF scenario \in Named THEN "logical" ELSE "old"

Startup ==
    /\ phase = "start"
    /\ shlvl' = IF scenario = "untouched" /\ WrongUntouched THEN shlvl ELSE Adjust(shlvl, 1)
    /\ phase' = "startup"
    /\ UNCHANGED <<scenario, pwd>>

Source ==
    /\ phase = "startup"
    /\ shlvl' = CASE scenario = "sourced" -> Level(7)
                  [] scenario = "capped" -> Level(1001)
                  [] scenario = "wrapped" -> [n |-> 0, min |-> TRUE]
                  [] OTHER -> shlvl
    /\ pwd' = IF scenario \in {"pwd_set", "pwd_set_named"} THEN "set"
              ELSE IF scenario \in {"pwd_clear", "pwd_clear_named"} THEN "absent"
              ELSE pwd
    /\ phase' = "source"
    /\ UNCHANGED scenario

Exec ==
    /\ phase = "source"
    /\ shlvl' = IF scenario = "sourced" /\ WrongSourced THEN shlvl ELSE Adjust(shlvl, -1)
    /\ phase' = "exec"
    /\ UNCHANGED <<scenario, pwd>>

WorkingDirectory ==
    /\ phase = "exec"
    /\ pwd' = CASE scenario = "pwd_set" -> IF WrongPwd THEN "cwd" ELSE pwd
                [] scenario = "pwd_clear" -> IF WrongCleared THEN "cwd" ELSE pwd
                [] scenario = "pwd_set_named" -> IF WrongNamedSet THEN "logical" ELSE pwd
                [] scenario = "pwd_clear_named" -> IF WrongNamedClear THEN "logical" ELSE pwd
                [] scenario = "pwd_logical" -> IF WrongLogical THEN "cwd" ELSE pwd
                [] scenario = "pwd_cwd" -> IF WrongCwd THEN pwd ELSE "cwd"
                [] OTHER -> "cwd"
    /\ phase' = "done"
    /\ UNCHANGED <<scenario, shlvl>>

Done ==
    /\ phase = "done"
    /\ UNCHANGED vars

Next == Startup \/ Source \/ Exec \/ WorkingDirectory \/ Done

Spec == Init /\ [][Next]_vars

UntouchedLevelReturns == scenario # "untouched" \/ phase # "done" \/ shlvl = Level(5)

SourcedLevelDrops == scenario # "sourced" \/ phase # "done" \/ shlvl = Level(6)

HighLevelResets == (scenario # "capped" /\ scenario # "wrapped") \/ phase # "done" \/ shlvl = Level(1)

SetPwdStays ==
    /\ scenario # "pwd_set" \/ phase # "done" \/ pwd = "set"
    /\ scenario # "pwd_set_named" \/ phase # "done" \/ pwd = "set"

ClearedPwdAbsent ==
    /\ scenario # "pwd_clear" \/ phase # "done" \/ pwd = "absent"
    /\ scenario # "pwd_clear_named" \/ phase # "done" \/ pwd = "absent"

PwdBecomesCwd ==
    /\ scenario # "pwd_cwd" \/ phase # "done" \/ pwd = "cwd"
    /\ scenario # "pwd_logical" \/ phase # "done" \/ pwd = "logical"

====
