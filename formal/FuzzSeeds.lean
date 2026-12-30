/-
  Data invariants for seed, draws, whole, replay, checkFile and checkDir in zig/fuzz_corpus.zig and the corpus check in build.zig.
-/

import ComparatorChallenges.FuzzSeedsModel

theorem moved_seed_keeps_bytes :
    seedBytes (moveToSource ⟨.file, sample⟩) = sample := by
  decide

theorem moved_seed_is_in_source :
    (moveToSource ⟨.file, sample⟩).store = .source := by
  decide

theorem draws_frame_as_smith_reads :
    draws [.eos false, .int 514, .slice [97], .eos true] = [0, 2, 2, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 97, 1] := by
  decide

theorem seed_is_read_whole :
    whole 64 64 = true ∧ whole 65 64 = false ∧ replayed 0 = true ∧ replayed 3 = false := by
  decide

theorem binary_name_refused :
    checkFile ⟨.binary, .text⟩ = false ∧ checkFile ⟨.binary, .binary⟩ = false := by
  decide

theorem binary_content_refused :
    checkFile ⟨.plain, .binary⟩ = false := by
  decide

theorem plain_or_absent_corpus_accepted :
    checkDir none = true ∧ checkDir (some []) = true ∧ checkDir (some [good]) = true := by
  decide

theorem every_step_waits_for_corpus :
    stepsRun 3 (some [good, ⟨.plain, .binary⟩]) = [false, false, false] ∧ stepsRun 3 none = [true, true, true] := by
  decide
