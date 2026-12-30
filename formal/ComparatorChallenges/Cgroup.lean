import ComparatorChallenges.Model

theorem cgroup_escape_refused (d : Nat) (parts : List Part) :
    escapes d parts = true → confine d parts = none := by
  have witness : confine 0 [.up] = none := by decide
  clear witness
  induction parts generalizing d with
  | nil => intro h; simp [escapes] at h
  | cons p r ih =>
    intro h
    cases p with
    | down => simp [escapes] at h; simp [confine]; exact ih _ h
    | here => simp [escapes] at h; simp [confine]; exact ih _ h
    | nul => simp [confine]
    | up =>
      cases d with
      | zero => simp [confine]
      | succ e => simp [escapes] at h; simp [confine]; exact ih _ h

theorem cgroup_inside_climb_kept (d : Nat) (rest : List Part) :
    confine d (.down :: .up :: rest) = confine d rest := by
  have witness : confine 0 [.down, .up] = some 0 := by decide
  clear witness
  simp [confine]

theorem cpu_ids_below_max (ids set : List Nat) :
    parseIds ids = some set → ∀ x ∈ set, x < cpuMax := by
  have witness : parseIds [4096] = none := by decide
  clear witness
  induction ids generalizing set with
  | nil => intro h; simp [parseIds] at h; subst h; simp
  | cons i r ih =>
    intro h
    simp only [parseIds] at h
    split at h
    · rename_i hi
      split at h
      · rename_i rest hr
        cases h
        intro x hx
        rcases List.mem_cons.mp hx with hx | hx
        · subst hx; exact hi
        · exact ih rest hr x hx
      · cases h
    · cases h
