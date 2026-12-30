/-
  Wait bounds for recvFd, takeStatx, collectPipes, waitRanBound and runTermOnStat in tests/native_cases.zig.
-/

import ComparatorChallenges.StatxWaitModel

theorem recv_blocks_when_idle : kernelRecv false = .blocked ∧ harnessRecv .none = .skipped := by
  decide

theorem hung_listener_drops : harnessRecv .hup = .skipped ∧ harnessRecv .err = .skipped ∧ harnessRecv .nval = .skipped := by
  decide

theorem ready_receives : harnessRecv .pollin = .took ∧ kernelRecv true = .took := by
  decide

theorem wait_stays_in_bound : capWait (collectS + 3) collectS = collectS := by
  decide

theorem handoff_ends_without_fd : handoffDone handoffS false = true ∧ handoffDone (handoffS - 1) false = false := by
  decide

theorem reap_ends_after_kill : reapDone (reapS + 100) false = reapS + killS ∧ reapDone (reapS + 100) true = reapS := by
  decide

theorem watched_stat_signals : signaled .compare .matched = true := by
  decide

theorem compare_match_exits_two : termStatus .compare .matched = 2 := by
  decide

theorem plain_other_dies_by_term : termStatus .plain .other = 15 := by
  decide

theorem compare_other_stays_quiet : termStatus .compare .other = 0 := by
  decide

theorem watched_closes_listener : listenerHeld true = false ∧ listenerHeld false = true := by
  decide

theorem missing_listener_is_already_killed : collectKillsLive .missing (collectS + 5) = false ∧ collectKillsLive .watched (collectS + 5) = true := by
  decide
