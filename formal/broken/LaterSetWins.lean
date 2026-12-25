structure Change where
  name : Nat
  value : Option Nat
  deriving DecidableEq, Repr

abbrev Env := List (Nat × Nat)

def lookup (env : Env) (name : Nat) : Option Nat :=
  match env.find? (fun pair => pair.1 == name) with
  | some pair => some pair.2
  | none => none

def dropName (env : Env) (name : Nat) : Env :=
  env.filter (fun pair => pair.1 != name)

def applyOne (env : Env) (change : Change) : Env :=
  match change.value with
  | some value => dropName env change.name ++ [(change.name, value)]
  | none => dropName env change.name

def applyChanges (env : Env) (changes : List Change) : Env :=
  changes.reverse.foldl applyOne env

def start : Env := [(1, 10), (2, 20)]

theorem later_set_wins :
    lookup (applyChanges start [⟨1, some 11⟩, ⟨1, some 12⟩]) 1 = some 12 := by
  decide
