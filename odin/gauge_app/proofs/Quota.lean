import Std

namespace Quota
-- Seconds use the same clock for both observations. On a tie the
-- dedicated provider response wins. 0 = neither, 1 = cache, 2 = log.
def pick (cache log : Option Int) (now : Int) : Nat :=
  let usable := fun t : Int => decide (t ≤ now + 60)
  match cache.filter usable, log.filter usable with
  | none, none => 0
  | some _, none => 1
  | none, some _ => 2
  | some c, some l => if c < l then 2 else 1

theorem newest (c l now : Int) (hc : c ≤ now + 60) (hl : l ≤ now + 60) :
    pick (some c) (some l) now = 2 ↔ c < l := by
  simp [pick, Option.filter, hc, hl]

theorem tie (t now : Int) (h : t ≤ now + 60) :
    pick (some t) (some t) now = 1 := by
  simp [pick, Option.filter, h]

theorem future (c : Option Int) (l now : Int) (h : now + 60 < l) :
    pick c (some l) now = pick c none now := by
  have neg : ¬ l ≤ now + 60 := by omega
  simp [pick, Option.filter, neg]

theorem cleared (now : Int) : pick none none now = 0 := by rfl

-- The log winner is the maximum of the eligible rows only: filtering comes
-- before reduction, so a future row cannot hide an earlier usable one.
def later (now : Int) (best : Option Int) (t : Int) : Option Int :=
  if t ≤ now + 60 then
    match best with
    | none => some t
    | some b => some (if b ≤ t then t else b)
  else best

def newestEligible (now : Int) (rows : List Int) : Option Int :=
  rows.foldl (later now) none

theorem later_future (now t : Int) (best : Option Int) (h : now + 60 < t) :
    later now best t = best := by
  have neg : ¬ t ≤ now + 60 := by omega
  simp [later, neg]

theorem newest_future (now t : Int) (rows : List Int) (h : now + 60 < t) :
    newestEligible now (rows ++ [t]) = newestEligible now rows := by
  simp [newestEligible, List.foldl_append, later_future now t _ h]

private theorem foldl_eligible_max (now : Int) (rows : List Int) :
    ∀ (best : Option Int) (w : Int),
      (∀ b, best = some b → b ≤ now + 60) →
      rows.foldl (later now) best = some w →
      w ≤ now + 60 ∧ (w ∈ rows ∨ best = some w) ∧
      (∀ b, best = some b → b ≤ w) ∧
      (∀ t ∈ rows, t ≤ now + 60 → t ≤ w) := by
  induction rows with
  | nil =>
    intro best w hb h
    simp at h
    refine ⟨hb w h, Or.inr h, ?_, by simp⟩
    intro b e
    rw [h] at e
    injection e with e
    omega
  | cons x xs ih =>
    intro best w hb h
    simp only [List.foldl_cons] at h
    by_cases hx : x ≤ now + 60
    · have step : ∃ m, later now best x = some m ∧ x ≤ m ∧ (m = x ∨ best = some m) ∧
          (∀ b, best = some b → b ≤ m) ∧ m ≤ now + 60 := by
        cases best with
        | none => exact ⟨x, by simp [later, hx], by omega, Or.inl rfl, by simp, hx⟩
        | some b =>
          have hbn := hb b rfl
          by_cases hbx : b ≤ x
          · exact ⟨x, by simp [later, hx, hbx], by omega, Or.inl rfl,
              by intro c e; injection e with e; omega, hx⟩
          · exact ⟨b, by simp [later, hx, hbx], by omega, Or.inr rfl,
              by intro c e; injection e with e; omega, hbn⟩
      obtain ⟨m, hm, hxm, hfrom, hge, hmn⟩ := step
      rw [hm] at h
      have r := ih (some m) w (by intro b e; injection e with e; omega) h
      obtain ⟨hw, hmem, hbest, hall⟩ := r
      have hmw : m ≤ w := hbest m rfl
      refine ⟨hw, ?_, ?_, ?_⟩
      · cases hmem with
        | inl inxs => exact Or.inl (List.mem_cons_of_mem _ inxs)
        | inr e =>
          injection e with e
          cases hfrom with
          | inl mx => left; rw [← e, mx]; simp
          | inr bm => right; rw [bm, e]
      · intro b e
        have := hge b e
        omega
      · intro t ht htn
        cases List.mem_cons.mp ht with
        | inl tx => omega
        | inr inxs => exact hall t inxs htn
    · have skip : later now best x = best := later_future now x best (by omega)
      rw [skip] at h
      obtain ⟨hw, hmem, hbest, hall⟩ := ih best w hb h
      refine ⟨hw, ?_, hbest, ?_⟩
      · cases hmem with
        | inl inxs => exact Or.inl (List.mem_cons_of_mem _ inxs)
        | inr e => exact Or.inr e
      · intro t ht htn
        cases List.mem_cons.mp ht with
        | inl tx => omega
        | inr inxs => exact hall t inxs htn

theorem eligible_maximum (now w : Int) (rows : List Int) (h : newestEligible now rows = some w) :
    w ∈ rows ∧ w ≤ now + 60 ∧ ∀ t ∈ rows, t ≤ now + 60 → t ≤ w := by
  obtain ⟨hw, hmem, _, hall⟩ :=
    foldl_eligible_max now rows none w (by simp) h
  refine ⟨?_, hw, hall⟩
  cases hmem with
  | inl m => exact m
  | inr e => simp at e

-- A retained component is its observation time and optional valid reset.
-- Instants are nanoseconds so reset equality is exact; age is whole seconds.
structure Component where
  observed : Int
  reset : Option Int

def expired (nowSecs nowNanos : Int) (c : Component) : Bool :=
  decide (300 < nowSecs - c.observed) ||
    match c.reset with
    | some r => decide (r ≤ nowSecs * 1000000000 + nowNanos)
    | none => false

def stale (nowSecs nowNanos : Int) (retained : List Component) : Bool :=
  retained.any (expired nowSecs nowNanos)

theorem stale_iff_retained (s n : Int) (retained : List Component) :
    stale s n retained = true ↔ ∃ c ∈ retained, expired s n c = true := by
  simp [stale]

theorem current_at_300 (t n : Int) :
    stale (t + 300) n [⟨t, none⟩] = false := by
  have neg : ¬ (300 : Int) < t + 300 - t := by omega
  simp [stale, expired, neg]

theorem stale_at_301 (t n : Int) :
    stale (t + 301) n [⟨t, none⟩] = true := by
  have pos : (300 : Int) < t + 301 - t := by omega
  simp [stale, expired, pos]

theorem reset_boundary (s n r : Int) :
    stale s n [⟨s, some r⟩] = true ↔ r ≤ s * 1000000000 + n := by
  simp [stale, expired]
-- Production launches. The fixture-only switch is outside this model.
def worker (automatic hasFile : Bool) : Bool := hasFile || automatic

theorem fresh_launch : worker true false = true := rfl
theorem explicit_without_file : worker false false = false := rfl

-- A partial refresh updates only the providers with usable observations.
def refresh {α : Type} (old incoming : Fin 5 → Option α) (i : Fin 5) : Option α :=
  match incoming i with
  | some v => some v
  | none => old i

theorem first_measurement {α : Type} (incoming : Fin 5 → Option α) :
    refresh (fun _ => none) incoming = incoming := by
  funext i
  simp [refresh]
  cases incoming i <;> rfl

theorem retain_missing {α : Type} (old incoming : Fin 5 → Option α) (i : Fin 5)
    (missing : incoming i = none) : refresh old incoming i = old i := by
  simp [refresh, missing]

theorem replace_observed {α : Type} (old incoming : Fin 5 → Option α) (i : Fin 5)
    (v : α) (seen : incoming i = some v) : refresh old incoming i = some v := by
  simp [refresh, seen]

end Quota
