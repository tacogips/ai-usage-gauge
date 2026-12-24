/-
  Bounds for the last level of the usage fold plan (`pack_folded` in
  gauge_app/app/dir_cache.odin). Level 4 drops directory and effort, renames
  every model to "other" and every machine to "(all machines)", so a cell is
  identified by its time slot and source alone.

  Preconditions, enforced when the cache is loaded and filled:
  source < 3, daily slots inside the 30-day window, and sub-day buckets that
  are multiples of 900 seconds inside at most 7 days.
-/

namespace GaugeFoldPlan

theorem length_le_filter_ne (n : Nat) :
    ∀ l : List Nat, l.Nodup → l.length ≤ (l.filter (fun x => x != n)).length + 1
  | [], _ => by simp
  | a :: t, h => by
    rw [List.nodup_cons] at h
    by_cases ha : a = n
    · subst ha
      have ht : t.filter (fun x => x != a) = t :=
        List.filter_eq_self.2 (fun x hx => by
          have hne : x ≠ a := fun e => h.1 (e ▸ hx)
          simpa using hne)
      simp [List.filter_cons, ht]
    · have ih := length_le_filter_ne n t h.2
      simp [List.filter_cons, ha]
      omega

theorem nodup_bounded_length (n : Nat) :
    ∀ l : List Nat, l.Nodup → (∀ x ∈ l, x < n) → l.length ≤ n := by
  induction n with
  | zero =>
    intro l _ hl
    cases l with
    | nil => simp
    | cons a t => exact absurd (hl a (by simp)) (Nat.not_lt_zero a)
  | succ n ih =>
    intro l hn hl
    have hf : (l.filter (fun x => x != n)).length ≤ n := by
      apply ih
      · exact List.Pairwise.filter _ hn
      · intro x hx
        rw [List.mem_filter] at hx
        have h1 := hl x hx.1
        have h2 : x ≠ n := by simpa using hx.2
        omega
    have hs := length_le_filter_ne n l hn
    omega

theorem nodup_map_on {α : Type} (f : α → Nat) :
    ∀ l : List α, l.Nodup → (∀ a ∈ l, ∀ b ∈ l, f a = f b → a = b) → (l.map f).Nodup
  | [], _, _ => by simp
  | a :: t, h, hinj => by
    rw [List.nodup_cons] at h
    rw [List.map_cons, List.nodup_cons]
    refine ⟨?_, nodup_map_on f t h.2 (fun x hx y hy e =>
      hinj x (List.mem_cons_of_mem _ hx) y (List.mem_cons_of_mem _ hy) e)⟩
    intro hm
    rcases List.mem_map.1 hm with ⟨b, hb, e⟩
    have hba : b = a := hinj b (List.mem_cons_of_mem _ hb) a (by simp) e
    exact h.1 (hba ▸ hb)

-- Distinct (slot, source) cells with a bounded slot and source < 3.
theorem level4_bound (slots : Nat) (keys : List (Nat × Nat)) (hn : keys.Nodup)
    (hk : ∀ k ∈ keys, k.1 < slots ∧ k.2 < 3) : keys.length ≤ slots * 3 := by
  have inj : ∀ a ∈ keys, ∀ b ∈ keys, a.1 * 3 + a.2 = b.1 * 3 + b.2 → a = b := by
    intro a ha b hb e
    have h1 := (hk a ha).2
    have h2 := (hk b hb).2
    have h3 : a.1 = b.1 := by omega
    have h4 : a.2 = b.2 := by omega
    exact Prod.ext h3 h4
  have h := nodup_bounded_length (slots * 3) (keys.map (fun k => k.1 * 3 + k.2))
    (nodup_map_on _ keys hn inj)
    (fun x hx => by
      rcases List.mem_map.1 hx with ⟨k, hkm, rfl⟩
      have hb := hk k hkm
      show k.1 * 3 + k.2 < slots * 3
      omega)
  simpa using h

-- 30 days give at most 90 daily cells (MAX_CELLS is 1024).
theorem daily_cells_bound (keys : List (Nat × Nat)) (hn : keys.Nodup)
    (hk : ∀ k ∈ keys, k.1 < 30 ∧ k.2 < 3) : keys.length ≤ 90 :=
  level4_bound 30 keys hn hk

-- 7 days of aligned 15-minute buckets give at most 2016 cells
-- (MAX_SUBDAY_CELLS is 2048).
theorem subday_cells_bound (keys : List (Nat × Nat)) (hn : keys.Nodup)
    (hk : ∀ k ∈ keys, k.1 % 900 = 0 ∧ k.1 < 604800 ∧ k.2 < 3) : keys.length ≤ 2016 := by
  have inj : ∀ a ∈ keys, ∀ b ∈ keys, a.1 / 900 * 3 + a.2 = b.1 / 900 * 3 + b.2 → a = b := by
    intro a ha b hb e
    have h1 := hk a ha
    have h2 := hk b hb
    have h3 : a.1 = b.1 := by omega
    have h4 : a.2 = b.2 := by omega
    exact Prod.ext h3 h4
  have h := nodup_bounded_length 2016 (keys.map (fun k => k.1 / 900 * 3 + k.2))
    (nodup_map_on _ keys hn inj)
    (fun x hx => by
      rcases List.mem_map.1 hx with ⟨k, hkm, rfl⟩
      have hb := hk k hkm
      show k.1 / 900 * 3 + k.2 < 2016
      omega)
  simpa using h

-- Every string a level 4 projection can intern fits in 41 bytes.
theorem level4_pool_bytes :
    "(all machines)".length + "other".length + "claude".length + "codex".length +
      "antigravity".length = 41 := by
  rfl

-- Folding merges values under a remapped key.
def add {K : Type} [DecidableEq K] (k : K) (v : Nat) : List (K × Nat) → List (K × Nat)
  | [] => [(k, v)]
  | (k', v') :: t => if k = k' then (k', v' + v) :: t else (k', v') :: add k v t

def fold {K : Type} [DecidableEq K] (f : K → K) : List (K × Nat) → List (K × Nat)
  | [] => []
  | (k, v) :: t => add (f k) v (fold f t)

def total {K : Type} : List (K × Nat) → Nat
  | [] => 0
  | (_, v) :: t => v + total t

theorem total_add {K : Type} [DecidableEq K] (k : K) (v : Nat) (m : List (K × Nat)) :
    total (add k v m) = total m + v := by
  induction m with
  | nil => simp [add, total]
  | cons h t ih =>
    obtain ⟨k', v'⟩ := h
    by_cases hk : k = k' <;> simp [add, total, hk, ih] <;> omega

-- Remapping keys never changes a sum, whatever the fold level.
theorem fold_preserves_total {K : Type} [DecidableEq K] (f : K → K) (rows : List (K × Nat)) :
    total (fold f rows) = total rows := by
  induction rows with
  | nil => rfl
  | cons h t ih =>
    obtain ⟨k, v⟩ := h
    simp [fold, total, total_add, ih]
    omega

end GaugeFoldPlan
