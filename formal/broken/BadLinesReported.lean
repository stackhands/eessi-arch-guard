inductive Key where
  | guard
  | hideToolchains
  | warnAccelMismatch
  | usageTracking
  | other
  deriving DecidableEq, Repr

def knownKey : Key → Bool
  | .other => false
  | _ => true

inductive Line where
  | blank
  | noEquals
  | setting (key : Key) (valueOk : Bool)
  | envVar (valid : Bool) (protectedVar : Bool)
  deriving DecidableEq, Repr

def reported : Line → Bool
  | .blank => false
  | .noEquals => true
  | .setting key valueOk => !(knownKey key && valueOk)
  | .envVar valid _ => !valid

def scan : Nat → List Line → List Nat
  | _, [] => []
  | n, line :: rest =>
    if reported line then n :: scan (n + 1) rest else scan (n + 1) rest

def checkConfig (lines : List Line) : List Nat := scan 1 lines

def exitStatus (findings : List Nat) : Nat :=
  if findings.isEmpty then 0 else 1

def cleanFile : List Line :=
  [.blank, .setting .guard true, .setting .hideToolchains true,
    .setting .warnAccelMismatch true, .setting .usageTracking true, .envVar true false]

def mixedFile : List Line :=
  [.blank, .noEquals, .setting .other true, .setting .guard false, .envVar true true]

theorem bad_lines_are_reported :
    reported .noEquals = true ∧ reported (.setting .other true) = true ∧
      reported (.setting .guard false) = true ∧ reported (.envVar false false) = true ∧
      reported (.envVar true true) = true := by
  decide
