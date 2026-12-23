/-!
Independent mathematical contracts and proofs for `odin/dashboard_surface`.

Everything below is stated over inductive enums, mathematical naturals, and
finite lists using Lean 4 stdlib only, with zero `sorry`, zero postulates,
zero custom axioms, and no Odin runtime imports.

The theorems establish the formal obligations of `odin/dashboard_surface/design.md`:

1. Pure surface transition policy (`decide`, `allowed`, `alphaOf`):
   - Exact acceptance biconditional: `(decide prev s p).ok = true ↔ allowed prev.last s = true`.
   - Rejection identity: any rejected step preserves `previous` state and emits
     the zero alpha sentinel (`alphaPct = 0`).
   - Invalid sample rejection: `.Invalid` is rejected from every state without
     resetting live state.
   - Exact alpha values and bounds: accepted plans produce exact `alphaOf s p`
     within `[44, 100]`; transmitting (`alphaPct < 100`) iff entering or staying
     in `.Blur` (`44` for Dashboard, `44` for Settings); solid rows produce `100`.
   - Page independence: `Page` affects RGB/alpha selection only, never
     acceptance or `next` state.
   - Idempotence of repetition for any accepted sample.
2. Arbitrary-history induction, sticky solid latch, and fresh open reset:
   - Once in a solid state (`.Reduced` or `.Unsupported`), every subsequent step
     and every arbitrary finite history leaves state unchanged, and every
     accepted step in that history keeps `alphaPct = 100` and the same cause.
   - Any downgrade to `.Reduced` latches `.Reduced` across all later steps.
   - Rank monotonicity across arbitrary histories.
   - Multi-step page independence over arbitrary sample histories.
   - Fresh attempt reset (`initState` / `.reopen`) clears any latched state so
     `.Blur` is reachable again on reopen.
3. Gekko `Appearance` decoder and `window/backdrop.{resolve, refresh}` soundness:
   - Named-field 3-row whitelist decoder rejects unverified zero tuples,
     `.Transparent`, mismatched titlebar flags, and mismatched fallback causes.
   - Every Gekko `resolve` output for `{surface = .Blurred, transparent_titlebar = false}`
     is accepted initially, and every arbitrary finite sequence of Gekko
     `refresh` ticks is accepted by `decide`.
4. Ideal integer source-over composition algebra:
   - Bounds, monotonicity, exact endpoint difference, strict endpoint separation
     for any transmitting alpha (`a < d`, `bgLo < bgHi`), and backing
     independence for opaque alpha (`a = d`), over arbitrary positive
     denominators `d` as well as exact and floor 8-bit premultiplied byte
     composition (`C ≤ A ≤ 255`).
   - Direct link from `decide` plans to transmitting endpoint separation and
     solid backing independence.
5. Complete 32-case differential universe (`allCases`) for exhaustive Lean-vs-Odin
   comparison.

Scope note: these proofs certify the pure surface decision policy, Gekko
backdrop resolution/refresh correspondence, and ideal integer source-over
arithmetic. Floating-point `[4]f32` conversion, GPU/Metal premultiplication,
native AppKit sampling, offscreen pixel readback, and Odin object lifetimes lie
outside the Lean proof.

Run with:
  `mise exec -- .raven/raven lean prove odin/dashboard_surface/proofs/Verified.lean`
-/

namespace DashboardSurface

/-! ### 1. Pure Surface Policy Types and Transitions -/

inductive Page where
  | Dashboard
  | Settings
  deriving DecidableEq, Repr, Inhabited

inductive Sample where
  | Invalid
  | Blur
  | Reduced
  | Unsupported
  deriving DecidableEq, Repr, Inhabited

structure State where
  last : Sample := .Invalid
  deriving DecidableEq, Repr, Inhabited

def initState : State := { last := .Invalid }

structure Plan where
  ok       : Bool
  next     : State
  page     : Page
  alphaPct : Nat
  deriving DecidableEq, Repr, Inhabited

/-- Exact permitted transition table from `design.md`. -/
def allowed : Sample → Sample → Bool
  | .Invalid,     .Blur        => true
  | .Invalid,     .Reduced     => true
  | .Invalid,     .Unsupported => true
  | .Blur,        .Blur        => true
  | .Blur,        .Reduced     => true
  | .Reduced,     .Reduced     => true
  | .Unsupported, .Unsupported => true
  | _,            _            => false

/-- Exact integer straight-alpha percentage (0..100) for each sample and page. -/
def alphaOf : Sample → Page → Nat
  | .Blur,        .Dashboard => 44
  | .Blur,        .Settings  => 44
  | .Reduced,     _          => 100
  | .Unsupported, _          => 100
  | .Invalid,     _          => 0

/-- Pure candidate decision matching `odin/dashboard_surface.decide`. -/
def decide (previous : State) (sample : Sample) (page : Page) : Plan :=
  if allowed previous.last sample then
    { ok := true, next := { last := sample }, page := page, alphaPct := alphaOf sample page }
  else
    { ok := false, next := previous, page := page, alphaPct := 0 }

def isSolidSample (s : Sample) : Prop :=
  s = .Reduced ∨ s = .Unsupported

def isSolid (st : State) : Prop :=
  isSolidSample st.last

theorem decide_ok_iff (prev : State) (s : Sample) (p : Page) :
    (decide prev s p).ok = true ↔ allowed prev.last s = true := by
  unfold decide
  cases h : allowed prev.last s <;> simp

theorem decide_reject_identity (prev : State) (s : Sample) (p : Page)
    (h : (decide prev s p).ok = false) :
    (decide prev s p).next = prev ∧
    (decide prev s p).page = p ∧
    (decide prev s p).alphaPct = 0 := by
  unfold decide at h ⊢
  cases ha : allowed prev.last s
  · simp
  · simp [ha] at h

theorem decide_invalid_always_rejects (prev : State) (p : Page) :
    (decide prev .Invalid p).ok = false ∧
    (decide prev .Invalid p).next = prev ∧
    (decide prev .Invalid p).alphaPct = 0 := by
  rcases prev with ⟨last⟩
  cases last <;> simp [decide, allowed]

theorem decide_accept_records_sample (prev : State) (s : Sample) (p : Page)
    (h : (decide prev s p).ok = true) :
    (decide prev s p).next = { last := s } ∧
    (decide prev s p).page = p ∧
    s ≠ .Invalid := by
  rcases prev with ⟨last⟩
  cases last <;> cases s <;> simp [decide, allowed] at h ⊢

theorem decide_accept_alpha_exact (prev : State) (s : Sample) (p : Page)
    (h : (decide prev s p).ok = true) :
    (decide prev s p).alphaPct = alphaOf s p := by
  unfold decide at h ⊢
  cases ha : allowed prev.last s
  · simp [ha] at h
  · simp

theorem decide_alpha_bounds (prev : State) (s : Sample) (p : Page) :
    (decide prev s p).alphaPct ≤ 100 ∧
    ((decide prev s p).ok = true → 44 ≤ (decide prev s p).alphaPct ∧ (decide prev s p).alphaPct ≤ 100) ∧
    ((decide prev s p).ok = false → (decide prev s p).alphaPct = 0) := by
  rcases prev with ⟨last⟩
  cases last <;> cases s <;> cases p <;> simp [decide, allowed, alphaOf]

theorem decide_transmitting_iff (prev : State) (s : Sample) (p : Page) :
    ((decide prev s p).ok = true ∧ (decide prev s p).alphaPct < 100) ↔
    ((prev.last = .Invalid ∨ prev.last = .Blur) ∧ s = .Blur) := by
  rcases prev with ⟨last⟩
  cases last <;> cases s <;> cases p <;> simp [decide, allowed, alphaOf]

theorem page_preserves_alpha (prev : State) (s : Sample) :
    (decide prev s .Dashboard).alphaPct = (decide prev s .Settings).alphaPct := by
  cases prev with
  | mk last => cases last <;> cases s <;> decide

theorem decide_blur_alphas (prev : State) (hprev : prev.last = .Invalid ∨ prev.last = .Blur) :
    (decide prev .Blur .Dashboard).ok = true ∧
    (decide prev .Blur .Dashboard).alphaPct = 44 ∧
    (decide prev .Blur .Settings).ok = true ∧
    (decide prev .Blur .Settings).alphaPct = 44 := by
  rcases prev with ⟨last⟩
  rcases hprev with rfl | rfl <;> simp [decide, allowed, alphaOf]

theorem decide_solid_alpha_100 (prev : State) (s : Sample) (p : Page)
    (h : (decide prev s p).ok = true) (hsolid : isSolidSample s) :
    (decide prev s p).alphaPct = 100 := by
  rcases hsolid with rfl | rfl <;>
    rw [decide_accept_alpha_exact prev _ p h] <;> rfl

theorem decide_page_independence (prev : State) (s : Sample) (p1 p2 : Page) :
    (decide prev s p1).ok = (decide prev s p2).ok ∧
    (decide prev s p1).next = (decide prev s p2).next := by
  unfold decide
  cases allowed prev.last s <;> simp

theorem decide_idempotent (prev : State) (s : Sample) (p1 p2 : Page)
    (h : (decide prev s p1).ok = true) :
    let r1 := decide prev s p1
    let r2 := decide r1.next s p2
    r2.ok = true ∧ r2.next = r1.next ∧ r2.alphaPct = alphaOf s p2 := by
  rcases prev with ⟨last⟩
  cases last <;> cases s <;> cases p1 <;> cases p2 <;> simp [decide, allowed, alphaOf] at h ⊢

theorem decide_first_sample_accepts_noninvalid (s : Sample) (p : Page) (hs : s ≠ .Invalid) :
    (decide initState s p).ok = true ∧
    (decide initState s p).next = { last := s } ∧
    (decide initState s p).alphaPct = alphaOf s p := by
  cases s with
  | Invalid => exact absurd rfl hs
  | Blur => simp [decide, initState, allowed]
  | Reduced => simp [decide, initState, allowed]
  | Unsupported => simp [decide, initState, allowed]

theorem decide_blur_allows_downgrade (p : Page) :
    (decide { last := .Blur } .Reduced p).ok = true ∧
    (decide { last := .Blur } .Reduced p).next = { last := .Reduced } ∧
    (decide { last := .Blur } .Reduced p).alphaPct = 100 := by
  cases p <;> simp [decide, allowed, alphaOf]

theorem decide_blur_rejects_unsupported (p : Page) :
    (decide { last := .Blur } .Unsupported p).ok = false ∧
    (decide { last := .Blur } .Unsupported p).next = { last := .Blur } ∧
    (decide { last := .Blur } .Unsupported p).alphaPct = 0 := by
  simp [decide, allowed]

theorem decide_no_upgrade_or_cause_change_from_solid (s1 s2 : Sample) (p : Page)
    (hs1 : isSolidSample s1) (hne : s2 ≠ s1) :
    (decide { last := s1 } s2 p).ok = false ∧
    (decide { last := s1 } s2 p).next = { last := s1 } ∧
    (decide { last := s1 } s2 p).alphaPct = 0 := by
  rcases hs1 with rfl | rfl <;> cases s2 <;> simp [decide, allowed] at hne ⊢

/-! ### 2. Multi-Step History Induction, Sticky Solid Latch, and Fresh Open Reset -/

/-- State evolution across an arbitrary list of `(sample, page)` draw decisions. -/
def runHistory (st : State) : List (Sample × Page) → State
  | [] => st
  | (s, p) :: rest => runHistory (decide st s p).next rest

/-- Predicate holding when every step in a history is accepted by `decide`. -/
def allAccepted (st : State) : List (Sample × Page) → Prop
  | [] => True
  | (s, p) :: rest => (decide st s p).ok = true ∧ allAccepted (decide st s p).next rest

/-- Single-step sticky solid property: a solid state never leaves its cause,
    and any accepted step keeps alpha = 100. -/
theorem sticky_solid_step (st : State) (s : Sample) (p : Page) (hsolid : isSolid st) :
    (decide st s p).next = st ∧
    ((decide st s p).ok = true → s = st.last ∧ (decide st s p).alphaPct = 100) := by
  rcases st with ⟨last⟩
  unfold isSolid isSolidSample at hsolid
  rcases hsolid with rfl | rfl <;> cases s <;> cases p <;> simp [decide, allowed, alphaOf]

/-- Inductive sticky solid theorem: over any finite history (accepted or mixed
    with rejected samples), a solid state stays fixed on its latched cause. -/
theorem sticky_solid_history (st : State) (hist : List (Sample × Page)) (hsolid : isSolid st) :
    runHistory st hist = st := by
  induction hist generalizing st with
  | nil => rfl
  | cons ev rest ih =>
    rcases ev with ⟨s, p⟩
    have hstep := (sticky_solid_step st s p hsolid).1
    simp only [runHistory, hstep]
    exact ih st hsolid

/-- Over any accepted history starting from a solid state, every draw sample
    matches the latched cause and submits alpha 100. -/
theorem sticky_solid_accepted_history (st : State) (hist : List (Sample × Page))
    (hsolid : isSolid st) (hacc : allAccepted st hist) :
    ∀ ev ∈ hist, ev.1 = st.last ∧ (decide st ev.1 ev.2).alphaPct = 100 := by
  induction hist with
  | nil =>
    intro ev hmem
    cases hmem
  | cons hd tl ih =>
    rcases hd with ⟨s, p⟩
    rcases hacc with ⟨hok, htl⟩
    have ⟨hnext, hs_alpha⟩ := sticky_solid_step st s p hsolid
    rw [hnext] at htl
    intro ev hmem
    rcases List.mem_cons.mp hmem with rfl | hmemTl
    · exact hs_alpha hok
    · exact ih htl ev hmemTl

/-- Once a downgrade to `.Reduced` succeeds, no later history within the attempt
    can ever restore `.Blur` or switch to `.Unsupported`. -/
theorem downgrade_latches_forever (st : State) (p : Page) (hist : List (Sample × Page))
    (hok : (decide st .Reduced p).ok = true) :
    runHistory (decide st .Reduced p).next hist = { last := .Reduced } := by
  have hnext := (decide_accept_records_sample st .Reduced p hok).1
  rw [hnext]
  exact sticky_solid_history { last := .Reduced } hist (Or.inl rfl)

/-- Monotonicity rank: `Invalid (0) → Blur (1) → Solid (2)`. -/
def stateRank : Sample → Nat
  | .Invalid     => 0
  | .Blur        => 1
  | .Reduced     => 2
  | .Unsupported => 2

theorem decide_rank_monotone (st : State) (s : Sample) (p : Page) :
    stateRank st.last ≤ stateRank (decide st s p).next.last := by
  rcases st with ⟨last⟩
  cases last <;> cases s <;> simp [decide, allowed, stateRank]

theorem history_rank_monotone (st : State) (hist : List (Sample × Page)) :
    stateRank st.last ≤ stateRank (runHistory st hist).last := by
  induction hist generalizing st with
  | nil => exact Nat.le_refl _
  | cons ev rest ih =>
    rcases ev with ⟨s, p⟩
    exact Nat.le_trans (decide_rank_monotone st s p) (ih (decide st s p).next)

/-- Page choices never affect state evolution across arbitrary sample histories. -/
theorem history_page_independence (st : State) (xs : List Sample) (ps1 ps2 : List Page)
    (h1 : ps1.length = xs.length) (h2 : ps2.length = xs.length) :
    runHistory st (xs.zip ps1) = runHistory st (xs.zip ps2) := by
  induction xs generalizing st ps1 ps2 with
  | nil =>
    cases ps1 <;> cases ps2 <;> simp at h1 h2 ⊢
  | cons x rest ih =>
    cases ps1 with
    | nil => simp at h1
    | cons p1 r1 =>
      cases ps2 with
      | nil => simp at h2
      | cons p2 r2 =>
        simp only [List.length_cons, Nat.succ.injEq] at h1 h2
        simp only [List.zip_cons_cons, runHistory]
        have heq := (decide_page_independence st x p1 p2).2
        rw [heq]
        exact ih (decide st x p2).next r1 r2 h1 h2

/-- Attempt-level operations: draw under current attempt or close & reopen a fresh attempt. -/
inductive AttemptOp where
  | draw (sample : Sample) (page : Page)
  | reopen
  deriving DecidableEq, Repr

def attemptStep (st : State) : AttemptOp → State
  | .draw s p => (decide st s p).next
  | .reopen   => initState

/-- Closing and reopening resets any state (including a latched solid state) to
    `initState`, allowing `.Blur` again on the fresh attempt. -/
theorem fresh_open_resets_any_state (st : State) (s : Sample) (p : Page) (hs : s ≠ .Invalid) :
    let fresh := attemptStep st .reopen
    fresh = initState ∧
    (decide fresh s p).ok = true ∧
    (decide fresh s p).next = { last := s } ∧
    (decide fresh s p).alphaPct = alphaOf s p := by
  refine ⟨rfl, ?_⟩
  exact decide_first_sample_accepts_noninvalid s p hs

theorem reopen_after_latched_solid_allows_blur (st : State) (hist : List (Sample × Page))
    (p : Page) :
    let after := attemptStep (runHistory st hist) .reopen
    (decide after .Blur p).ok = true ∧
    (decide after .Blur p).next = { last := .Blur } ∧
    (decide after .Blur p).alphaPct = alphaOf .Blur p := by
  exact (fresh_open_resets_any_state (runHistory st hist) .Blur p (by decide)).2

/-! ### 3. Gekko Appearance Decoder and Backdrop Contract Soundness -/

inductive GekkoSurface where
  | Opaque
  | Transparent
  | Blurred
  deriving DecidableEq, Repr, Inhabited

inductive GekkoFallback where
  | None
  | ReducedTransparency
  | UnsupportedMaterial
  deriving DecidableEq, Repr, Inhabited

structure GekkoAppearance where
  valid               : Bool := false
  surface             : GekkoSurface := .Opaque
  transparentTitlebar : Bool := false
  fallback            : GekkoFallback := .None
  deriving DecidableEq, Repr, Inhabited

/-- Resident named-field decoder matching `design.md` table. -/
def decodeResident (a : GekkoAppearance) : Sample :=
  if !a.valid then
    .Invalid
  else
    match a.surface, a.transparentTitlebar, a.fallback with
    | .Blurred, false, .None                => .Blur
    | .Opaque,  false, .ReducedTransparency => .Reduced
    | .Opaque,  false, .UnsupportedMaterial => .Unsupported
    | _,        _,     _                    => .Invalid

theorem decodeResident_spec (a : GekkoAppearance) :
    decodeResident a ≠ .Invalid ↔
    a.valid = true ∧
    ((a.surface = .Blurred ∧ a.transparentTitlebar = false ∧ a.fallback = .None) ∨
     (a.surface = .Opaque ∧ a.transparentTitlebar = false ∧ a.fallback = .ReducedTransparency) ∨
     (a.surface = .Opaque ∧ a.transparentTitlebar = false ∧ a.fallback = .UnsupportedMaterial)) := by
  rcases a with ⟨v, surf, tb, fb⟩
  cases v <;> cases surf <;> cases tb <;> cases fb <;> simp [decodeResident]

theorem decodeResident_invalid_unverified (a : GekkoAppearance) (hv : a.valid = false) :
    decodeResident a = .Invalid := by
  simp [decodeResident, hv]

theorem decodeResident_rejects_transparent (a : GekkoAppearance) (hs : a.surface = .Transparent) :
    decodeResident a = .Invalid := by
  rcases a with ⟨v, surf, tb, fb⟩
  subst hs
  cases v <;> cases tb <;> cases fb <;> rfl

/-- Gekko `window/backdrop.resolve` instantiated at `dashboard_request = (.Blurred, false)`. -/
def gekkoResolveBlur (reduced supported : Bool) : GekkoAppearance :=
  if reduced then
    { valid := true, surface := .Opaque, transparentTitlebar := false, fallback := .ReducedTransparency }
  else if !supported then
    { valid := true, surface := .Opaque, transparentTitlebar := false, fallback := .UnsupportedMaterial }
  else
    { valid := true, surface := .Blurred, transparentTitlebar := false, fallback := .None }

/-- Gekko `window/backdrop.refresh` matching `vendor/gekko/window/backdrop/backdrop.odin`. -/
def gekkoRefresh (prev : GekkoAppearance) (reduced : Bool) : GekkoAppearance :=
  if reduced && prev.surface != .Opaque then
    { valid := prev.valid, surface := .Opaque, transparentTitlebar := false, fallback := .ReducedTransparency }
  else
    prev

theorem gekko_resolve_always_accepted_initial (reduced supported : Bool) (p : Page) :
    (decide initState (decodeResident (gekkoResolveBlur reduced supported)) p).ok = true := by
  cases reduced <;> cases supported <;> cases p <;> rfl

theorem gekko_refresh_single_accepted (a : GekkoAppearance) (reduced : Bool) (p : Page)
    (hvalid : decodeResident a ≠ .Invalid) :
    let s0 := decodeResident a
    let a1 := gekkoRefresh a reduced
    let s1 := decodeResident a1
    s1 ≠ .Invalid ∧ (decide { last := s0 } s1 p).ok = true := by
  rcases a with ⟨v, surf, tb, fb⟩
  cases v <;> cases surf <;> cases tb <;> cases fb <;> cases reduced <;> cases p <;>
    simp [decodeResident, gekkoRefresh, decide, allowed] at hvalid ⊢

/-- Any finite sequence of Gekko `refresh` ticks and page switches starting from
    any resolved resident dashboard appearance is accepted at every step by `decide`. -/
def gekkoStream (a : GekkoAppearance) : List (Bool × Page) → List (Sample × Page)
  | [] => []
  | (red, p) :: rest =>
    let a' := gekkoRefresh a red
    (decodeResident a', p) :: gekkoStream a' rest

theorem gekko_stream_always_accepted_from (a : GekkoAppearance) (ticks : List (Bool × Page))
    (hvalid : decodeResident a ≠ .Invalid) :
    allAccepted { last := decodeResident a } (gekkoStream a ticks) := by
  induction ticks generalizing a with
  | nil => trivial
  | cons hd tl ih =>
    rcases hd with ⟨red, p⟩
    have ⟨hvalid', hok⟩ := gekko_refresh_single_accepted a red p hvalid
    have hnext := (decide_accept_records_sample { last := decodeResident a }
                    (decodeResident (gekkoRefresh a red)) p hok).1
    simp only [gekkoStream, allAccepted]
    refine ⟨hok, ?_⟩
    rw [hnext]
    exact ih (gekkoRefresh a red) hvalid'

theorem gekko_attempt_always_accepted (reduced0 supported : Bool) (p0 : Page)
    (ticks : List (Bool × Page)) :
    let a0 := gekkoResolveBlur reduced0 supported
    allAccepted initState ((decodeResident a0, p0) :: gekkoStream a0 ticks) := by
  intro a0
  have h0 : (decide initState (decodeResident a0) p0).ok = true :=
    gekko_resolve_always_accepted_initial reduced0 supported p0
  have ⟨hnext, _, hne⟩ := decide_accept_records_sample initState (decodeResident a0) p0 h0
  simp only [allAccepted]
  refine ⟨h0, ?_⟩
  rw [hnext]
  exact gekko_stream_always_accepted_from a0 ticks hne

/-! ### 4. Ideal Integer Source-Over Composition Algebra -/

/-- Exact integer numerator of straight source-over composition over denominator `d`:
    `(c * a + (d - a) * bg) / d`. -/
def compose (d c a bg : Nat) : Nat :=
  c * a + (d - a) * bg

theorem compose_bounds (d c a bg M : Nat) (hc : c ≤ M) (hbg : bg ≤ M) (ha : a ≤ d) :
    compose d c a bg ≤ M * d := by
  unfold compose
  calc
    c * a + (d - a) * bg ≤ M * a + (d - a) * M :=
      Nat.add_le_add (Nat.mul_le_mul_right a hc) (Nat.mul_le_mul_left (d - a) hbg)
    _ = M * a + M * (d - a) := by rw [Nat.mul_comm (d - a) M]
    _ = M * (a + (d - a)) := by rw [← Nat.mul_add]
    _ = M * d := by rw [Nat.add_sub_of_le ha]

theorem compose_opaque_value (d c bg : Nat) :
    compose d c d bg = c * d := by
  simp [compose]

/-- Opaque independence: at full alpha (`a = d`), composited output is identical
    across all backings `bg1`, `bg2`. -/
theorem compose_opaque_independent (d c bg1 bg2 : Nat) :
    compose d c d bg1 = compose d c d bg2 := by
  simp [compose]

theorem compose_transparent_value (d c bg : Nat) :
    compose d c 0 bg = d * bg := by
  simp [compose]

theorem compose_monotone_backing (d c a bg1 bg2 : Nat) (h : bg1 ≤ bg2) :
    compose d c a bg1 ≤ compose d c a bg2 := by
  unfold compose
  exact Nat.add_le_add_left (Nat.mul_le_mul_left (d - a) h) _

/-- Exact separation between two backings `bgLo` and `bgHi` equals `(d - a) * (bgHi - bgLo)`. -/
theorem compose_endpoint_difference (d c a bgLo bgHi : Nat) :
    compose d c a bgHi - compose d c a bgLo = (d - a) * (bgHi - bgLo) := by
  unfold compose
  rw [Nat.add_sub_add_left, ← Nat.mul_sub_left_distrib]

/-- Strict endpoint separation: for any transmitting alpha (`a < d`) and any
    distinct backings (`bgLo < bgHi`), the composited results strictly separate. -/
theorem compose_endpoint_strict_separation (d c a bgLo bgHi : Nat)
    (ha : a < d) (hbg : bgLo < bgHi) :
    compose d c a bgLo < compose d c a bgHi := by
  unfold compose
  have hda : 0 < d - a := Nat.sub_pos_of_lt ha
  have hmul : (d - a) * bgLo < (d - a) * bgHi := Nat.mul_lt_mul_of_pos_left hbg hda
  exact Nat.add_lt_add_left hmul _

theorem compose_black_white_gap (d c a M : Nat) :
    compose d c a M - compose d c a 0 = (d - a) * M := by
  simpa [Nat.sub_zero] using compose_endpoint_difference d c a 0 M

/-- Premultiplied 8-bit integer source-over formula used in S2:
    `C + floor((255 - A) * backing / 255)` for premultiplied channel `C` and alpha `A`. -/
def byteComposeFloor (C A backing : Nat) : Nat :=
  C + ((255 - A) * backing) / 255

theorem byteComposeFloor_opaque_independent (C b1 b2 : Nat) :
    byteComposeFloor C 255 b1 = C ∧
    byteComposeFloor C 255 b1 = byteComposeFloor C 255 b2 := by
  simp [byteComposeFloor]

theorem byteComposeFloor_black_white_diff (C A : Nat) :
    byteComposeFloor C A 255 - byteComposeFloor C A 0 = 255 - A := by
  unfold byteComposeFloor
  have hdiv : (255 - A) * 255 / 255 = 255 - A :=
    Nat.mul_div_cancel (255 - A) (by decide)
  simp [hdiv]

theorem byteComposeFloor_endpoint_strict_separation (C A : Nat) (hA : A < 255) :
    byteComposeFloor C A 0 < byteComposeFloor C A 255 := by
  unfold byteComposeFloor
  have hdiv : (255 - A) * 255 / 255 = 255 - A :=
    Nat.mul_div_cancel (255 - A) (by decide)
  have hpos : 0 < 255 - A := Nat.sub_pos_of_lt hA
  simp only [Nat.mul_zero, Nat.zero_div, Nat.add_zero, hdiv]
  omega

/-- Valid premultiplied bytes (`C ≤ A ≤ 255`) composed over any backing `≤ 255`
    never exceed 255. -/
theorem byteComposeFloor_bound (C A backing : Nat)
    (hCA : C ≤ A) (hA : A ≤ 255) (hbg : backing ≤ 255) :
    byteComposeFloor C A backing ≤ 255 := by
  unfold byteComposeFloor
  have hmul : (255 - A) * backing ≤ (255 - A) * 255 :=
    Nat.mul_le_mul_left (255 - A) hbg
  have hdiv : (255 - A) * backing / 255 ≤ 255 - A := by
    calc
      (255 - A) * backing / 255 ≤ (255 - A) * 255 / 255 :=
        Nat.div_le_div_right hmul
      _ = 255 - A := Nat.mul_div_cancel (255 - A) (by decide)
  omega

/-- Direct bridge from `decide` to ideal integer composition:
    any accepted transmitting plan strictly separates black (`0`) and white (`255`) backings. -/
theorem transmitting_plan_separates_endpoints (prev : State) (s : Sample) (p : Page) (c : Nat)
    (hok : (decide prev s p).ok = true) (hblur : s = .Blur) :
    compose 100 c (decide prev s p).alphaPct 0 < compose 100 c (decide prev s p).alphaPct 255 := by
  subst hblur
  rw [decide_accept_alpha_exact prev .Blur p hok]
  have hlt : alphaOf .Blur p < 100 := by cases p <;> decide
  exact compose_endpoint_strict_separation 100 c (alphaOf .Blur p) 0 255 hlt (by decide)

/-- Direct bridge from `decide` to ideal integer composition:
    any accepted solid fallback plan is completely independent of the backing. -/
theorem solid_plan_backing_independent (prev : State) (s : Sample) (p : Page) (c b1 b2 : Nat)
    (hok : (decide prev s p).ok = true) (hsolid : isSolidSample s) :
    compose 100 c (decide prev s p).alphaPct b1 = compose 100 c (decide prev s p).alphaPct b2 := by
  rw [decide_solid_alpha_100 prev s p hok hsolid]
  exact compose_opaque_independent 100 c b1 b2

/-! ### 5. Exhaustive Differential Domain (4 × 4 × 2 = 32 Combinations) -/

def allSamples : List Sample := [.Invalid, .Blur, .Reduced, .Unsupported]
def allPages   : List Page   := [.Dashboard, .Settings]

def allCases : List (State × Sample × Page) :=
  allSamples.flatMap fun prev =>
    allSamples.flatMap fun s =>
      allPages.map fun p => ({ last := prev }, s, p)

theorem allCases_length : allCases.length = 32 := by decide

theorem allCases_complete (prev : State) (s : Sample) (p : Page) :
    (prev, s, p) ∈ allCases := by
  rcases prev with ⟨last⟩
  cases last <;> cases s <;> cases p <;> decide

end DashboardSurface
