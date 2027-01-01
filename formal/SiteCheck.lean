/-
  Data invariants for gate and countFits in zig/sitetools.zig.
-/

import ComparatorChallenges.SiteCheckModel

theorem countFits_absent : countFits none = true :=
  rfl

theorem countFits_iff (n : Nat) : countFits (some n) = true ↔ n ≤ i64Max := by
  simp [countFits]

theorem countFits_bound : countFits (some i64Max) = true := by
  decide

theorem countFits_past (n : Nat) (h : i64Max < n) : countFits (some n) = false := by
  simp [countFits]
  omega

theorem missing_revision_is_invalid (minimum : Option Nat) :
    gate none minimum = Gate.invalid :=
  rfl

theorem older_revision_is_behind (f m : Nat) (h : f < m) :
    gate (some f) (some m) = Gate.behind := by
  simp [gate, h]

theorem current_revision_is_ok (f m : Nat) (h : m ≤ f) :
    gate (some f) (some m) = Gate.ok := by
  simp [gate]
  omega

theorem found_without_minimum_is_ok (f : Nat) :
    gate (some f) none = Gate.ok :=
  rfl

theorem exit_codes :
    exitOf Gate.ok = 0 ∧ exitOf Gate.behind = 1 ∧ exitOf Gate.invalid = 2 := by
  decide
