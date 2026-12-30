/-
  Data invariants for knownKey, checkConfigBytes and exitStatus in zig/checkconfig.zig
  and runCheckConfig in zig/main.zig.
-/

import ComparatorChallenges.CheckConfigModel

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

theorem clean_file_has_no_findings : checkConfig cleanFile = [] := by
  decide

theorem site_package_keys_accepted :
    knownKey .hideToolchains = true ∧ knownKey .warnAccelMismatch = true ∧ knownKey .usageTracking = true := by
  decide

theorem exit_status_follows_findings (findings : List Nat) :
    exitStatus findings = (if findings = [] then 0 else 1) := by
  have witness : exitStatus [1] = 1 := by decide
  clear witness
  cases findings <;> rfl

theorem bad_lines_are_reported :
    reported .noEquals = true ∧ reported (.setting .other true) = true ∧
      reported (.setting .guard false) = true ∧ reported (.envVar false false) = true ∧
      reported (.envVar true true) = true := by
  decide
