/-
  Data invariants for bashNumber, bashReleaseIn, hostBashRelease and hostShlvlAfter in zig/guard.zig.
-/

import ComparatorChallenges.BashNumberModel

theorem bash52_rejects_trailing_newline :
    bashNumber .bash52 (withTail [10]) = none ∧ bashNumber .bash52 (withTail [32, 9]) = some 5 := by
  decide

theorem bash53_skips_trailing_space :
    bashNumber .bash53 (withTail [10]) = some 5 ∧ bashNumber .bash53 (withTail [13, 11, 12]) = some 5 := by
  decide

theorem trailing_word_is_unreadable :
    bashNumber .bash52 (withTail [10, 120]) = none ∧ bashNumber .bash53 (withTail [10, 120]) = none := by
  decide

theorem release_follows_version :
    releaseOf 5 2 = .bash52 ∧ releaseOf 5 3 = .bash53 ∧ releaseOf 6 0 = .bash53 ∧ releaseOf 4 4 = .bash52 := by
  decide

theorem unknown_host_is_bash52 :
    hostRelease none = .bash52 ∧ hostNumber none (withTail [10]) = none := by
  decide

theorem host_read_only_on_difference :
    readsHost five = false ∧ readsHost (withTail [32]) = false ∧ readsHost (withTail [10]) = true ∧
      chosen (some (5, 3)) (withTail [10]) = some 5 ∧ chosen (some (5, 2)) (withTail [10]) = none := by
  decide
