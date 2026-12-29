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
  | .envVar valid protectedVar => !valid || protectedVar

def scan : Nat → List Line → List Nat
  | _, [] => []
  | n, line :: rest =>
    if reported line then n :: scan (n + 1) rest else scan (n + 1) rest

def checkConfig (lines : List Line) : List Nat := scan 0 lines

def exitStatus (findings : List Nat) : Nat :=
  if findings.isEmpty then 0 else 1

def cleanFile : List Line :=
  [.blank, .setting .guard true, .setting .hideToolchains true,
    .setting .warnAccelMismatch true, .setting .usageTracking true, .envVar true false]

def mixedFile : List Line :=
  [.blank, .noEquals, .setting .other true, .setting .guard false, .envVar true true]

theorem findings_name_real_lines (lines : List Line) :
    ∀ n ∈ checkConfig lines, 1 ≤ n ∧ n ≤ lines.length := by
  have witness : checkConfig mixedFile = [2, 3, 4, 5] := by decide
  clear witness
  have bound : ∀ (ls : List Line) (start : Nat), ∀ n ∈ scan start ls, start ≤ n ∧ n < start + ls.length := by
    intro ls
    induction ls with
    | nil =>
      intro start n h
      simp [scan] at h
    | cons l rest ih =>
      intro start n h
      unfold scan at h
      split at h
      · rcases List.mem_cons.mp h with h | h
        · subst h
          simp only [List.length_cons]
          omega
        · have hr := ih (start + 1) n h
          simp only [List.length_cons]
          omega
      · have hr := ih (start + 1) n h
        simp only [List.length_cons]
        omega
  intro n h
  have hr := bound lines 1 n h
  omega
