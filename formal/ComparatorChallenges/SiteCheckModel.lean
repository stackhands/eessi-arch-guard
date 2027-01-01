/-
  Data invariants for gate and countFits in zig/sitetools.zig.
-/

def i64Max : Nat := 9223372036854775807

def countFits : Option Nat → Bool
  | none => true
  | some n => decide (n ≤ i64Max)

inductive Gate where
  | ok
  | behind
  | invalid
  deriving DecidableEq, Repr

def gate (found : Option Nat) (minimum : Option Nat) : Gate :=
  match found with
  | none => Gate.invalid
  | some f =>
    match minimum with
    | none => Gate.ok
    | some m => if f < m then Gate.behind else Gate.ok

def exitOf : Gate → Nat
  | Gate.ok => 0
  | Gate.behind => 1
  | Gate.invalid => 2
