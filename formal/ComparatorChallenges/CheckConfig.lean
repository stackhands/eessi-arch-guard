import ComparatorChallenges.CheckConfigModel

theorem findings_name_real_lines (lines : List Line) :
    ∀ n ∈ checkConfig lines, 1 ≤ n ∧ n ≤ lines.length := by
  sorry

theorem clean_file_has_no_findings : checkConfig cleanFile = [] := by
  sorry

theorem site_package_keys_accepted :
    knownKey .hideToolchains = true ∧ knownKey .warnAccelMismatch = true ∧ knownKey .usageTracking = true := by
  sorry

theorem exit_status_follows_findings (findings : List Nat) :
    exitStatus findings = (if findings = [] then 0 else 1) := by
  sorry

theorem bad_lines_are_reported :
    reported .noEquals = true ∧ reported (.setting .other true) = true ∧
      reported (.setting .guard false) = true ∧ reported (.envVar false false) = true ∧
      reported (.envVar true true) = true := by
  sorry
