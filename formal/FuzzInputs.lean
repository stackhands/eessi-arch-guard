/-
  Data invariants for the fuzz step, the Debug lane and the parsers they check.
  fuzzMode, fuzzLimit and debugLane model the fuzz and unit-debug steps in build.zig.
  confine models confinedDir and cgroupCpusFrom in zig/guard.zig.
  parseIds models parseCpuSpec in zig/guard.zig.
  parseTimeout models parseTimeout in zig/main.zig.
  lastValue models parseArgs in zig/main.zig.
  flatKeys models parseConfigBytes in zig/main.zig.
  render and parseTarget model formatTarget and parseTarget in zig/syslog.zig.
  parsePen models parsePen in zig/syslog.zig.
  compact and commas model compactJsonLine and pythonJsonCommas in zig/jsonline.zig.
  fromEnvp models fromEnvp in zig/envmap.zig.
  splitLines models splitLines in zig/text.zig.
  lowerAscii models lower in zig/pylower.zig.
-/

import ComparatorChallenges.Model

theorem fuzz_step_is_safe : fuzzMode = .safe := by
  decide

theorem fuzz_step_is_bounded : 0 < fuzzLimit ∧ fuzzLimit ≤ 1000000 := by
  decide

theorem debug_lane_keeps_traces : keepsTraces debugLane = true := by
  decide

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

theorem timeout_in_range (v w : Nat) :
    parseTimeout v = some w → 0 < w ∧ w ≤ timeoutMax := by
  have witness : parseTimeout 0 = none := by decide
  clear witness
  intro h
  unfold parseTimeout at h
  split at h
  · rename_i hv; cases h; exact hv
  · cases h

theorem args_last_value_wins (acc : Option Nat) (pre : List Nat) (v : Nat) :
    lastValue acc (pre ++ [v]) = some v := by
  have witness : lastValue none [1, 2] = some 2 := by decide
  clear witness
  induction pre generalizing acc with
  | nil => rfl
  | cons x r ih => simp [lastValue]; exact ih _

theorem config_stops_at_section (pre post : List CfgLine) :
    flatKeys (pre ++ .section :: post) = flatKeys (pre ++ [.section]) := by
  have witness : flatKeys [.key 1, .section, .key 2] = [1] := by decide
  clear witness
  induction pre with
  | nil => rfl
  | cons x r ih =>
    cases x with
    | key k => simp [flatKeys, ih]
    | comment => simp [flatKeys, ih]
    | _ => rfl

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

theorem compact_idempotent (xs : List J) : compact (compact xs) = compact xs := by
  have witness : compact [.space, .comma] = [.comma] := by decide
  clear witness
  have go : ∀ (s : Bool) (ys : List J), compactGo s (compactGo s ys) = compactGo s ys := by
    intro s ys
    induction ys generalizing s with
    | nil => rfl
    | cons y r ih =>
      cases s <;> cases y <;> simp [compactGo, ih]
  exact go false xs

theorem commas_then_compact (xs : List J) : compact (commas (compact xs)) = compact xs := by
  have witness : commas [.comma] = [.comma, .space] := by decide
  clear witness
  have go : ∀ (s : Bool) (ys : List J), compactGo s (commasGo s (compactGo s ys)) = compactGo s ys := by
    intro s ys
    induction ys generalizing s with
    | nil => rfl
    | cons y r ih =>
      cases s <;> cases y <;> simp [compactGo, commasGo, ih]
  exact go false xs

theorem env_first_wins (k v : Nat) (rest : List Entry) :
    lookup k (fromEnvp ((k, v) :: rest)) = some v := by
  have witness : lookup 1 (fromEnvp [(1, 1), (1, 2)]) = some 1 := by decide
  clear witness
  simp [fromEnvp, lookup]

theorem lines_have_no_end (xs : List L) :
    ∀ line ∈ splitLines xs, ∀ c ∈ line, isEnd c = false := by
  have witness : splitLines [.ch 1, .cr, .lf, .ch 2] = [[.ch 1], [.ch 2]] := by decide
  clear witness
  have go : ∀ (ys cur : List L) (afterCr : Bool), (∀ c ∈ cur, isEnd c = false) →
      ∀ line ∈ splitGo ys cur afterCr, ∀ c ∈ line, isEnd c = false := by
    intro ys
    induction ys with
    | nil =>
      intro cur afterCr hc line hl c hcl
      simp [splitGo] at hl
      rcases hl with ⟨_, hl⟩
      subst hl
      exact hc c (List.mem_reverse.mp hcl)
    | cons y r ih =>
      intro cur afterCr hc line hl c hcl
      cases y with
      | ch y =>
        simp [splitGo] at hl
        refine ih _ _ ?_ line hl c hcl
        intro x hx
        rcases List.mem_cons.mp hx with hx | hx
        · subst hx; rfl
        · exact hc x hx
      | lf =>
        cases afterCr with
        | true =>
          simp [splitGo] at hl
          exact ih _ _ hc line hl c hcl
        | false =>
          simp [splitGo] at hl
          rcases hl with hl | hl
          · subst hl; exact hc c (List.mem_reverse.mp hcl)
          · exact ih _ _ (by simp) line hl c hcl
      | cr =>
        simp [splitGo] at hl
        rcases hl with hl | hl
        · subst hl; exact hc c (List.mem_reverse.mp hcl)
        · exact ih _ _ (by simp) line hl c hcl
  exact go xs [] false (by simp)

theorem lower_idempotent (bs : List Nat) : lowerAscii (lowerAscii bs) = lowerAscii bs := by
  have witness : lowerAscii [65, 90] = [97, 122] := by decide
  clear witness
  have one : ∀ b, lowerByte (lowerByte b) = lowerByte b := by
    intro b
    unfold lowerByte
    split
    · rename_i hb
      split
      · rename_i hb2; omega
      · rfl
    · rfl
  simp [lowerAscii, List.map_map, Function.comp_def, one]
