/-
  Data invariant for splitHostPort and formatTarget in zig/syslog.zig.
  acceptHost models the host parseTarget returns.
  A host that contains both ':' and ']' is refused.
  formatTarget would wrap that host in brackets, and the first ']' would end it.
-/

import ComparatorChallenges.Model

theorem reversible_host (h : Host) :
    acceptHost h = true ↔ h ≠ .both := by
  have witness : acceptHost .both = false := by decide
  clear witness
  cases h <;> decide
