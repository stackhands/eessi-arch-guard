/-
  Data invariants for diffDecision, envSame and terminated in zig/compare.zig and loadCompareFile and runCompare in zig/main.zig.
-/

def fieldCount : Nat := 2

def configKey (timeout rule : Nat) : Nat :=
  timeout * fieldCount + rule

def leftTimeout : Nat := 60

def leftRule : Nat := 1

def rightTimeout : Nat := 60

def rightRule : Nat := 1

def differs (a b : Nat) : Bool :=
  a != b

def differing : List Nat :=
  let a := configKey leftTimeout leftRule
  let b := configKey rightTimeout rightRule
  if differs a b then [0] else []

structure Field where
  name : Nat
  inUse : Nat
  file : Nat
  deriving DecidableEq

def diffFields (fields : List Field) : List Nat :=
  fields.filterMap fun f => if differs f.inUse f.file then some f.name else none

inductive FileKind where
  | regular
  | symlink
  | other
  | missing
  | none
  deriving DecidableEq

def fileStatus (k : FileKind) : Nat :=
  match k with
  | .regular => 0
  | .symlink => 2
  | .other => 2
  | .missing => 2
  | .none => 2

inductive EnvChange where
  | absent
  | removed
  | value (v : Nat)
  deriving DecidableEq

def unsetWord : Nat := 0

def envRender (c : EnvChange) : Option Nat :=
  match c with
  | .absent => none
  | .removed => some unsetWord
  | .value v => some v

def envSame (a b : EnvChange) : Bool :=
  decide (a = b)

def compareStatus (refused stopped : Bool) : Nat :=
  if refused || stopped then 2 else 0

def compareDiffs (refused stopped same : Bool) : Nat :=
  if refused || stopped then 0 else if same then 0 else 1
