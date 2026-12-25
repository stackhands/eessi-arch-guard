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

theorem identical_configs_no_diff : differing = [] := by
  decide

structure Field where
  name : Nat
  inUse : Nat
  file : Nat
  deriving DecidableEq

def diffFields (fields : List Field) : List Nat :=
  fields.filterMap fun f => if differs f.inUse f.file then some f.name else none

theorem identical_fields_no_diff (fields : List Field)
    (same : ∀ f ∈ fields, f.inUse = f.file) :
    diffFields fields = [] := by
  unfold diffFields
  rw [List.filterMap_eq_nil_iff]
  intro f hf
  have h := same f hf
  simp [differs, h]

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

theorem symlink_refused : fileStatus .symlink = 2 := by
  decide

theorem nonregular_refused : fileStatus .other = 2 := by
  decide

theorem missing_file_usage : fileStatus .missing = 2 := by
  decide

theorem compare_needs_file : fileStatus .none = 2 := by
  decide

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

theorem unset_value_differs_from_removal :
    envSame (.value unsetWord) .removed = false := by
  decide

theorem removal_differs_from_unset_value :
    envSame .removed (.value unsetWord) = false := by
  decide

theorem unset_value_agrees :
    envSame (.value unsetWord) (.value unsetWord) = true := by
  decide

theorem removal_agrees :
    envSame .removed .removed = true := by
  decide

theorem removal_renders_unset :
    envRender .removed = some unsetWord := by
  decide

def compareStatus (refused stopped : Bool) : Nat :=
  if refused || stopped then 2 else 0

def compareDiffs (refused stopped same : Bool) : Nat :=
  if refused || stopped then 0 else if same then 0 else 1

theorem terminated_is_usage :
    compareStatus false true = 2 := by
  decide

theorem terminated_no_diff :
    compareDiffs false true false = 0 := by
  decide
