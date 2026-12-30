import ComparatorChallenges.Model

theorem reversible_host (h : Host) :
    acceptHost h = true ↔ h ≠ .both := by
  have witness : acceptHost .both = false := by decide
  clear witness
  cases h <;> decide
