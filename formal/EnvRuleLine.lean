/-
  Data invariants for applyEnvRules in zig/main.zig and render in zig/envmap.zig.
-/

import ComparatorChallenges.EnvRuleLineModel

theorem exact_export_kept : exportFits nameLen exactValue = true := by
  decide

theorem over_export_skipped : exportFits nameLen (exactValue + 1) = false := by
  decide

theorem exact_unset_kept : unsetFits exactUnset = true := by
  decide

theorem over_unset_skipped : unsetFits (exactUnset + 1) = false := by
  decide

theorem earlier_and_exact_stay : ruled = [1, prologMax] := by
  decide
