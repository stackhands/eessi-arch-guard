import ComparatorChallenges.Model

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
