import ComparatorChallenges.Model

theorem syslog_round_trip (t : Target) :
    valid t = true → parseTarget (render t) = some t := by
  have witness : parseTarget (render ⟨.udp, 1, 514⟩) = some ⟨.udp, 1, 514⟩ := by decide
  clear witness
  intro h
  cases t with
  | mk s host port =>
    cases s <;> simp [valid, render, parseTarget] at h ⊢ <;> simp [h]

theorem pen_is_canonical (digits out : List Nat) :
    parsePen digits = some out → out ≠ [] ∧ out.head? ≠ some 0 := by
  have witness : parsePen [0, 0] = none := by decide
  clear witness
  intro h
  unfold parsePen at h
  by_cases hlen : digits.length ≤ 20
  · by_cases hempty : digits.dropWhile (· == 0) = []
    · simp [hlen, hempty] at h
    · simp [hlen, hempty] at h
      cases h
      refine ⟨hempty, ?_⟩
      induction digits with
      | nil => simp at hempty
      | cons x r ih =>
        by_cases hx : x = 0
        · subst hx
          simp [List.dropWhile] at hempty ⊢
          have hr : r.length ≤ 20 := by
            simp [List.length] at hlen
            omega
          exact ih hr hempty
        · have hb : (x == 0) = false := by
            cases x with
            | zero => exact absurd rfl hx
            | succ _ => rfl
          simp [List.dropWhile, hb]
          exact hx
  · simp [hlen] at h
