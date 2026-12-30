/-
  Data invariants for diffDecision, envSame and terminated in zig/compare.zig and loadCompareFile and runCompare in zig/main.zig.
-/

import ComparatorChallenges.CompareConfigModel

theorem identical_configs_no_diff : differing = [] := by
  decide

theorem identical_fields_no_diff (fields : List Field)
    (same : ∀ f ∈ fields, f.inUse = f.file) :
    diffFields fields = [] := by
  unfold diffFields
  rw [List.filterMap_eq_nil_iff]
  intro f hf
  have h := same f hf
  simp [differs, h]

theorem symlink_refused : fileStatus .symlink = 2 := by
  decide

theorem nonregular_refused : fileStatus .other = 2 := by
  decide

theorem missing_file_usage : fileStatus .missing = 2 := by
  decide

theorem compare_needs_file : fileStatus .none = 2 := by
  decide

theorem unset_value_differs_from_removal :
    envSame (.value unsetWord) .removed = false := by
  decide

theorem removal_differs_from_unset_value :
    envSame .removed (.value unsetWord) = false := by
  decide

theorem unset_value_agrees :
    envSame (.value unsetWord) (.value unsetWord) = true := by
  decide

theorem removal_agrees :
    envSame .removed .removed = true := by
  decide

theorem removal_renders_unset :
    envRender .removed = some unsetWord := by
  decide

theorem terminated_is_usage :
    compareStatus false true = 2 := by
  decide

theorem terminated_no_diff :
    compareDiffs false true false = 0 := by
  decide
