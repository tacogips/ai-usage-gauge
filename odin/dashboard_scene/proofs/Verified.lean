/-
Independent specification and proofs for the dashboard scene geometry, bars,
scroll arithmetic, checked addition and partition conservation.

Everything here is stated over unbounded Nat/Int. Nothing mirrors an Odin
procedure by transliteration: the production code is compared against these
definitions by executable vectors (see `Main.lean.in`, concatenated by
check.py), and the theorems are what make those definitions trustworthy.

Run: .raven/raven lean prove odin/dashboard_scene/proofs/Verified.lean
No sorry, no admit, no added axioms.
-/

namespace DashboardScene

/-! ### Columns -/

/-- Left edge of column `i` of `n` over width `w`. -/
def colEdge (i n w : Nat) : Nat := i * w / n

/-- Inset on both sides: 2 only when `5 * n ≤ w`. -/
def inset (n w : Nat) : Nat := if 5 * n ≤ w then 2 else 0

theorem colEdge_zero (n w : Nat) : colEdge 0 n w = 0 := by
  simp [colEdge]

theorem colEdge_last (n w : Nat) (hn : 0 < n) : colEdge n n w = w := by
  unfold colEdge
  exact Nat.mul_div_cancel_left w hn

theorem colEdge_mono (i j n w : Nat) (h : i ≤ j) : colEdge i n w ≤ colEdge j n w := by
  unfold colEdge
  exact Nat.div_le_div_right (Nat.mul_le_mul_right w h)

/-- Adjacent columns share a seam, so the columns partition `[0, w)`: every
column is nonempty before inset once `5 * n ≤ w`, and spans at least five points. -/
theorem column_gap_ge (i n w : Nat) (hn : 0 < n) (hw : 5 * n ≤ w) :
    colEdge i n w + 5 ≤ colEdge (i + 1) n w := by
  unfold colEdge
  have h5 : 5 ≤ w / n := (Nat.le_div_iff_mul_le hn).2 hw
  have hq : i * w / n * n ≤ i * w := Nat.div_mul_le_self (i * w) n
  have hr : w / n * n ≤ w := Nat.div_mul_le_self w n
  have key : (i * w / n + w / n) * n ≤ (i + 1) * w := by
    rw [Nat.add_mul, Nat.add_mul, Nat.one_mul]
    omega
  have step : i * w / n + w / n ≤ (i + 1) * w / n := (Nat.le_div_iff_mul_le hn).2 key
  omega

/-- With the inset, every column keeps a positive width when `5 * n ≤ w`. -/
theorem inset_positive (i n w : Nat) (hn : 0 < n) (hw : 5 * n ≤ w) :
    colEdge i n w + inset n w < colEdge (i + 1) n w - inset n w := by
  have := column_gap_ge i n w hn hw
  simp [inset, hw]
  omega

/-- Without the 5n threshold no inset is applied, so the width never underflows. -/
theorem inset_zero_below (n w : Nat) (hw : ¬ 5 * n ≤ w) : inset n w = 0 := by
  simp [inset, hw]

/-! ### Bars -/

/-- Bar length for a value against a peak at height `h`: zero for no height or
no value, otherwise at least one point. -/
def barLen (h v p : Nat) : Nat :=
  if h = 0 ∨ v = 0 then 0 else max 1 (h * v / p)

theorem barLen_zero_height (v p : Nat) : barLen 0 v p = 0 := by
  simp [barLen]

theorem barLen_zero_value (h p : Nat) : barLen h 0 p = 0 := by
  simp [barLen]

theorem barLen_pos (h v p : Nat) (hh : 0 < h) (hv : 0 < v) : 1 ≤ barLen h v p := by
  unfold barLen
  have h1 : ¬ (h = 0 ∨ v = 0) := by omega
  rw [ite_eq_right h1]
  exact Nat.le_max_left _ _

theorem barLen_le_height (h v p : Nat) (hv : v ≤ p) : barLen h v p ≤ h := by
  unfold barLen
  by_cases hz : h = 0 ∨ v = 0
  · rw [ite_eq_left hz]
    exact Nat.zero_le h
  · rw [ite_eq_right hz]
    have hh : 0 < h := by omega
    have hdiv : h * v / p ≤ h := by
      apply Nat.div_le_of_le_mul
      rw [Nat.mul_comm p h]
      exact Nat.mul_le_mul_left h hv
    omega

theorem barLen_mono (h v1 v2 p : Nat) (hv : v1 ≤ v2) : barLen h v1 p ≤ barLen h v2 p := by
  unfold barLen
  by_cases h1 : h = 0 ∨ v1 = 0
  · rw [ite_eq_left h1]
    exact Nat.zero_le _
  · by_cases h2 : h = 0 ∨ v2 = 0
    · exfalso
      omega
    · rw [ite_eq_right h1, ite_eq_right h2]
      have hd : h * v1 / p ≤ h * v2 / p := Nat.div_le_div_right (Nat.mul_le_mul_left h hv)
      omega

/-- The unclamped result is the largest `k` with `k * p ≤ h * v`. -/
theorem floor_spec (h v p : Nat) (hp : 0 < p) :
    h * v / p * p ≤ h * v ∧ h * v < (h * v / p + 1) * p := by
  constructor
  · exact Nat.div_mul_le_self (h * v) p
  · have e := Nat.div_add_mod (h * v) p
    have hm := Nat.mod_lt (h * v) hp
    rw [Nat.add_mul, Nat.one_mul, Nat.mul_comm (h * v / p) p]
    omega

/-- Decimal bars: value `a / 10^sa` against peak `b / 10^sb`, by exact
cross-multiplication. -/
def barLenDec (h a sa b sb : Nat) : Nat := barLen h (a * 10 ^ sb) (b * 10 ^ sa)

/-- Rational order of two scaled magnitudes. -/
def decLe (a sa b sb : Nat) : Prop := a * 10 ^ sb ≤ b * 10 ^ sa

theorem barLenDec_le_height (h a sa b sb : Nat) (hle : decLe a sa b sb) :
    barLenDec h a sa b sb ≤ h :=
  barLen_le_height h _ _ hle

theorem barLenDec_zero_value (h sa b sb : Nat) : barLenDec h 0 sa b sb = 0 := by
  simp [barLenDec, barLen]

/-! ### Checked u64 arithmetic -/

def U64MAX : Nat := 18446744073709551615

/-- The checked addition guard used by every fold. -/
def addFits (a b : Nat) : Prop := a ≤ U64MAX - b

theorem addFits_iff (a b : Nat) (hb : b ≤ U64MAX) : addFits a b ↔ a + b ≤ U64MAX := by
  unfold addFits
  omega

theorem addFits_exact (a b : Nat) (_ha : a ≤ U64MAX) (hb : b ≤ U64MAX) :
    ¬ addFits a b ↔ U64MAX < a + b := by
  unfold addFits
  omega

/-! ### Partition conservation (I1) -/

/-- Selecting by a predicate and by its complement partitions any sum. This is
the day split and the provider split of the conservation invariant. -/
theorem sum_split {α : Type} (f : α → Nat) (p : α → Bool) (xs : List α) :
    ((xs.filter p).map f).sum + ((xs.filter (fun x => !p x)).map f).sum = (xs.map f).sum := by
  induction xs with
  | nil => simp
  | cons x xs ih =>
    by_cases hx : p x = true
    · simp [List.filter, hx]
      omega
    · have hx' : p x = false := by simpa using hx
      simp [List.filter, hx']
      omega

/-! ### Pixel centers -/

/-- A physical pixel center `(px + 0.5) / s` lies in the half-open logical
interval `[L, L + W)` iff `s*L ≤ px < s*(L+W)`; with `a = s*L` and `b = s*(L+W)`
integers, clearing denominators gives the center condition. -/
theorem center_in_iff (px a b : Nat) :
    (a ≤ px ∧ px < b) ↔ (2 * a ≤ 2 * px + 1 ∧ 2 * px + 1 < 2 * b) := by
  omega

/-- Seam exactness: the last pixel inside is `b - 1` and the first outside is `b`. -/
theorem seam_exact (a b : Nat) (hab : a < b) :
    (a ≤ b - 1 ∧ b - 1 < b) ∧ ¬ (b < b) := by
  omega

/-! ### Scroll -/

/-- Truncation toward zero of `r / 256`, written with linear Int division. -/
def trunc256 (r : Int) : Int := if 0 ≤ r then r / 256 else -((-r) / 256)

/-- One wheel axis: `off` offset, `rem` signed residue in 1/256 pt, `q` the
quantized delta and `mx` the maximum offset. Returns (offset, residue). -/
def scrollAxis (off rem q mx : Int) : Int × Int :=
  let r := rem - q
  let steps := trunc256 r
  let res := r - steps * 256
  let target := off + steps
  let n := max 0 (min target mx)
  let res2 := if n ≠ target then 0 else res
  let res3 := if (n = 0 ∧ res2 < 0) ∨ (n = mx ∧ res2 > 0) then 0 else res2
  (n, res3)

theorem scrollAxis_bounds (off rem q mx : Int) (h : 0 ≤ mx) :
    0 ≤ (scrollAxis off rem q mx).1 ∧ (scrollAxis off rem q mx).1 ≤ mx := by
  unfold scrollAxis
  dsimp only
  omega

theorem trunc256_bound (r : Int) : -256 < r - trunc256 r * 256 ∧ r - trunc256 r * 256 < 256 := by
  unfold trunc256
  split <;> omega

theorem scrollAxis_residue_bound (off rem q mx : Int) :
    -256 < (scrollAxis off rem q mx).2 ∧ (scrollAxis off rem q mx).2 < 256 := by
  have hb := trunc256_bound (rem - q)
  unfold scrollAxis
  dsimp only
  repeat' split
  all_goals omega

/-- At a limit the offset is a fixed point once the residue is zero. -/
theorem scrollAxis_idempotent_at_limit (mx : Int) (h : 0 ≤ mx) :
    (scrollAxis 0 0 0 mx).1 = 0 ∧ (scrollAxis mx 0 0 mx).1 = mx := by
  constructor <;> simp [scrollAxis, trunc256] <;> omega

/-- Restoring an offset clamps it to the new axis; the endpoint anchors
    remain valid for left and newest restoration. -/
theorem restoration_bounds (old mx : Int) (h : 0 ≤ mx) :
    0 ≤ (scrollAxis old 0 0 mx).1 ∧
    (scrollAxis old 0 0 mx).1 ≤ mx ∧
    (scrollAxis 0 0 0 mx).1 = 0 ∧
    (scrollAxis mx 0 0 mx).1 = mx := by
  exact ⟨(scrollAxis_bounds old 0 0 mx h).1,
    (scrollAxis_bounds old 0 0 mx h).2,
    (scrollAxis_idempotent_at_limit mx h).1,
    (scrollAxis_idempotent_at_limit mx h).2⟩

/-! ### Day cursor -/

def cursorLeft (c : Nat) : Nat := c - 1
def cursorRight (c last : Nat) : Nat := min last (c + 1)

theorem cursorLeft_bounded (c last : Nat) (h : c ≤ last) : cursorLeft c ≤ last := by
  unfold cursorLeft; omega

theorem cursorRight_bounded (c last : Nat) (_h : c ≤ last) : cursorRight c last ≤ last := by
  unfold cursorRight; omega

theorem cursorLeft_fixed : cursorLeft 0 = 0 := by
  unfold cursorLeft; omega

theorem cursorRight_fixed (last : Nat) : cursorRight last last = last := by
  unfold cursorRight; omega

/-! ### Pointer vs keyboard focus ring visual stability -/

structure RangeVisual where
  selected      : Nat
  keyboardFocus : Bool
  hasFocus      : Bool
  deriving DecidableEq

def focusRingVisible (v : RangeVisual) : Bool :=
  v.keyboardFocus && v.hasFocus

def pointerClickRange (_ : RangeVisual) (idx : Nat) : RangeVisual :=
  { selected := idx, keyboardFocus := false, hasFocus := true }

def keyboardFocusRange (v : RangeVisual) : RangeVisual :=
  { v with keyboardFocus := true, hasFocus := true }

/-- A pointer click on any range button never displays the keyboard focus ring. -/
theorem pointer_click_hides_focus_ring (v : RangeVisual) (idx : Nat) :
    focusRingVisible (pointerClickRange v idx) = false := by
  rfl

/-- Double-clicking a range button is visually idempotent: selection and focus
    ring visibility after two clicks match a single click. -/
theorem pointer_double_click_range_idempotent (v : RangeVisual) (idx : Nat) :
    pointerClickRange (pointerClickRange v idx) idx = pointerClickRange v idx := by
  rfl

/-- Keyboard navigation shows the focus ring on the focused range control. -/
theorem keyboard_focus_shows_ring (v : RangeVisual) :
    focusRingVisible (keyboardFocusRange v) = true := by
  rfl

/-! ### Resident zero-usage provider visibility and compact slots -/

/-- Mirrors `provider_visible` in `state/reducer.odin`: `0` (All) is always
    visible; in resident mode `p ∈ 1..n` is visible iff `empty p = false`. -/
def providerVisible (resident : Bool) (n : Nat) (empty : Nat → Bool) (p : Nat) : Bool :=
  if p = 0 then true
  else if n < p then false
  else if !resident then true
  else !(empty p)

/-- Mirrors `provider_visual_slot` in `state/reducer.odin`: counts visible
    providers in `1..p` (1-based compact slot index). -/
def visualSlot (resident : Bool) (n : Nat) (empty : Nat → Bool) : Nat → Nat
  | 0 => 0
  | k + 1 =>
      visualSlot resident n empty k +
        (if providerVisible resident n empty (k + 1) then 1 else 0)

/-- `All` (index 0) is always visible regardless of mode or emptiness. -/
theorem provider_all_always_visible (resident : Bool) (n : Nat) (empty : Nat → Bool) :
    providerVisible resident n empty 0 = true := by
  rfl

/-- Out-of-range provider indices are never visible. -/
theorem provider_oob_hidden (resident : Bool) (n : Nat) (empty : Nat → Bool)
    (p : Nat) (hp : n < p) :
    providerVisible resident n empty p = false := by
  unfold providerVisible
  have h0 : p ≠ 0 := by omega
  simp [h0, hp]

/-- In resident mode, an empty provider `p > 0` is hidden. -/
theorem resident_empty_provider_hidden (n : Nat) (empty : Nat → Bool)
    (p : Nat) (hpos : 0 < p) (hle : p ≤ n) (he : empty p = true) :
    providerVisible true n empty p = false := by
  unfold providerVisible
  have h0 : p ≠ 0 := by omega
  have hnot : ¬ (n < p) := by omega
  simp [h0, hnot, he]

/-- Mirrors resident range-switch fallback in `select_filter`: if the selected
    provider becomes hidden in the new range, reset to `0` (All). -/
def fallbackProvider (resident : Bool) (n : Nat) (empty : Nat → Bool) (cur : Nat) : Nat :=
  if providerVisible resident n empty cur then cur else 0

/-- After a range switch, the active provider is always visible. -/
theorem fallback_provider_always_visible (resident : Bool) (n : Nat) (empty : Nat → Bool)
    (cur : Nat) :
    providerVisible resident n empty (fallbackProvider resident n empty cur) = true := by
  unfold fallbackProvider
  cases hv : providerVisible resident n empty cur with
  | false => simp [provider_all_always_visible]
  | true => simp [hv]

/-- Mirrors `select_filter` for `.Provider`: clicking a hidden provider is inert. -/
def selectProvider (resident : Bool) (n : Nat) (empty : Nat → Bool) (cur target : Nat) : Nat :=
  if providerVisible resident n empty target then target else cur

/-- Selecting a hidden provider never changes the current selection. -/
theorem select_hidden_provider_inert (resident : Bool) (n : Nat) (empty : Nat → Bool)
    (cur target : Nat) (hh : providerVisible resident n empty target = false) :
    selectProvider resident n empty cur target = cur := by
  unfold selectProvider
  simp [hh]

/-- Compact visual slot never exceeds the provider index. -/
theorem visualSlot_le (resident : Bool) (n : Nat) (empty : Nat → Bool) (p : Nat) :
    visualSlot resident n empty p ≤ p := by
  induction p with
  | zero => simp [visualSlot]
  | succ k ih =>
    unfold visualSlot
    cases providerVisible resident n empty (k + 1) <;> simp <;> omega

/-- Compact visual slot is monotone. -/
theorem visualSlot_mono (resident : Bool) (n : Nat) (empty : Nat → Bool)
    {a b : Nat} (h : a ≤ b) :
    visualSlot resident n empty a ≤ visualSlot resident n empty b := by
  induction b with
  | zero =>
    have : a = 0 := by omega
    subst this; exact Nat.le_refl _
  | succ k ih =>
    by_cases heq : a = k + 1
    · subst heq; exact Nat.le_refl _
    · have hle : a ≤ k := by omega
      have hk := ih hle
      have hstep : visualSlot resident n empty (k + 1) =
          visualSlot resident n empty k +
            (if providerVisible resident n empty (k + 1) then 1 else 0) := rfl
      rw [hstep]
      cases providerVisible resident n empty (k + 1) <;> simp <;> omega

/-- Any visible provider `q > p` receives a strictly larger compact visual slot
    than `p`, so visible resident providers never collide in sidebar slots. -/
theorem visualSlot_strict_mono_visible (resident : Bool) (n : Nat) (empty : Nat → Bool)
    {p q : Nat} (hlt : p < q) (hv : providerVisible resident n empty q = true) :
    visualSlot resident n empty p < visualSlot resident n empty q := by
  cases q with
  | zero => omega
  | succ k =>
    have hle : p ≤ k := by omega
    have hmono := visualSlot_mono resident n empty hle
    have hstep : visualSlot resident n empty (k + 1) =
        visualSlot resident n empty k +
          (if providerVisible resident n empty (k + 1) then 1 else 0) := rfl
    rw [hstep, hv]
    simp
    omega

/-- Any visible provider `p > 0` receives a 1-based slot in `[1, p]`. -/
theorem visualSlot_pos_of_visible (resident : Bool) (n : Nat) (empty : Nat → Bool)
    {p : Nat} (hpos : 0 < p) (hv : providerVisible resident n empty p = true) :
    1 ≤ visualSlot resident n empty p ∧ visualSlot resident n empty p ≤ p := by
  constructor
  · have hlt := visualSlot_strict_mono_visible resident n empty (p := 0) (q := p) hpos hv
    simp [visualSlot] at hlt
    omega
  · exact visualSlot_le resident n empty p

/-- Mirrors the keyboard skip loop in `apply_key` (`reducer.odin:725-761`):
    starting at `cur` and stepping modularly by `step` across `0..n`, returns the
    first visible provider (falling back to `0` if fuel exhausts). -/
def stepVisibleLoop (resident : Bool) (n : Nat) (empty : Nat → Bool)
    (step : Nat) : Nat → Nat → Nat
  | 0, _ => 0
  | fuel + 1, cur =>
      if providerVisible resident n empty cur then cur
      else stepVisibleLoop resident n empty step fuel ((cur + step) % (n + 1))

/-- Keyboard navigation skipping hidden providers ALWAYS terminates at a visible
    provider (at worst `All = 0`, which is always visible). -/
theorem stepVisibleLoop_always_visible (resident : Bool) (n : Nat) (empty : Nat → Bool)
    (step fuel cur : Nat) :
    providerVisible resident n empty (stepVisibleLoop resident n empty step fuel cur) = true := by
  induction fuel generalizing cur with
  | zero => exact provider_all_always_visible resident n empty
  | succ f ih =>
    unfold stepVisibleLoop
    cases hv : providerVisible resident n empty cur with
    | true => simp [hv]
    | false => simpa [hv] using ih ((cur + step) % (n + 1))

/-! ### Sub-day chart X-axis tick clamping and alignment -/

inductive TickAlign where
  | left | center | right
  deriving DecidableEq

/-- Mirrors `compose_subday_chart` in `build.odin` (44 px tick cell centered at
    `cx`, half-width 22, clamped to `[plotX, plotX + plotW - 44]`). -/
def subdayTickBox (plotX plotW cx : Nat) : Nat × TickAlign :=
  if cx < plotX + 22 then
    (plotX, .left)
  else if cx + 22 > plotX + plotW then
    (plotX + plotW - 44, .right)
  else
    (cx - 22, .center)

/-- At the left edge `cx = plotX` (e.g. `00:00`), the tick is pinned to `plotX`
    with `.left` alignment. -/
theorem subday_tick_left_edge_aligns_left (plotX plotW : Nat) :
    subdayTickBox plotX plotW plotX = (plotX, .left) := by
  unfold subdayTickBox
  have h : plotX < plotX + 22 := by omega
  simp [h]

/-- Near the right edge (`cx + 22 > plotX + plotW`, `plotW ≥ 44`), the tick is
    pinned to `plotX + plotW - 44` with `.right` alignment. -/
theorem subday_tick_right_edge_aligns_right (plotX plotW cx : Nat)
    (hw : 44 ≤ plotW) (hr : plotX + plotW < cx + 22) :
    subdayTickBox plotX plotW cx = (plotX + plotW - 44, .right) := by
  unfold subdayTickBox
  have h1 : ¬ (cx < plotX + 22) := by omega
  simp [h1, hr]

/-- For interior ticks (`plotX + 22 ≤ cx` and `cx + 22 ≤ plotX + plotW`), the
    tick stays centered at `cx - 22` with `.center` alignment. -/
theorem subday_tick_interior_aligns_center (plotX plotW cx : Nat)
    (hl : plotX + 22 ≤ cx) (hr : cx + 22 ≤ plotX + plotW) :
    subdayTickBox plotX plotW cx = (cx - 22, .center) := by
  unfold subdayTickBox
  have h1 : ¬ (cx < plotX + 22) := by omega
  have h2 : ¬ (cx + 22 > plotX + plotW) := by omega
  simp [h1, h2]

/-- Whenever the plot is at least 44 px wide, the clamped tick box
    `[x, x + 44]` lies completely inside `[plotX, plotX + plotW]`. -/
theorem subday_tick_within_plot (plotX plotW cx : Nat) (hw : 44 ≤ plotW) :
    let x := (subdayTickBox plotX plotW cx).1
    plotX ≤ x ∧ x + 44 ≤ plotX + plotW := by
  unfold subdayTickBox
  by_cases h1 : cx < plotX + 22
  · simp [h1]; omega
  · by_cases h2 : cx + 22 > plotX + plotW
    · simp [h1, h2]; omega
    · simp [h1, h2]; omega

end DashboardScene
