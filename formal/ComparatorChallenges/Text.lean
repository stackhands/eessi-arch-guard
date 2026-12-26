import ComparatorChallenges.Model

theorem compact_idempotent (xs : List J) : compact (compact xs) = compact xs := by
  sorry

theorem commas_then_compact (xs : List J) : compact (commas (compact xs)) = compact xs := by
  sorry

theorem env_first_wins (k v : Nat) (rest : List Entry) :
    lookup k (fromEnvp ((k, v) :: rest)) = some v := by
  sorry

theorem lines_have_no_end (xs : List L) :
    ∀ line ∈ splitLines xs, ∀ c ∈ line, isEnd c = false := by
  sorry

theorem lower_idempotent (bs : List Nat) : lowerAscii (lowerAscii bs) = lowerAscii bs := by
  sorry
