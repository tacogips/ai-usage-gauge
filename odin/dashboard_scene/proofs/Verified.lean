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

/-! ### Trailing ranges: the exclusive end is never displayed -/

/-- Day `d` is in the trailing range of `n` days ending (exclusively) at `e`. -/
def trailing (n e d : Nat) : Prop := e - n ≤ d ∧ d < e

theorem trailing_excludes_end (n e : Nat) : ¬ trailing n e e := by
  unfold trailing
  omega

theorem trailing_includes_last (n e : Nat) (hn : 0 < n) (he : 0 < e) :
    trailing n e (e - 1) := by
  unfold trailing
  omega

theorem trailing_mono (m n e d : Nat) (h : m ≤ n) : trailing m e d → trailing n e d := by
  intro hm
  unfold trailing at hm ⊢
  omega

/-! ### Decimal order by cross-multiplication -/

theorem decLe_refl (a sa : Nat) : decLe a sa a sa := by
  unfold decLe
  exact Nat.le_refl _

/-- Any two decimals are comparable by cross-products. -/
theorem decLe_total (a sa b sb : Nat) : decLe a sa b sb ∨ decLe b sb a sa := by
  unfold decLe
  exact Nat.le_total _ _

theorem pow10_pos (k : Nat) : 0 < 10 ^ k := by
  induction k with
  | zero => simp
  | succ k ih =>
    rw [Nat.pow_succ]
    omega

/-- Scale normalization: giving both operands `k` more fractional digits (and
multiplying the magnitudes by `10^k`) never changes the rational order. -/
theorem decLe_scale (a sa b sb k : Nat) :
    decLe a sa b sb ↔ decLe (a * 10 ^ k) (sa + k) (b * 10 ^ k) (sb + k) := by
  have hp : 0 < 10 ^ k * 10 ^ k := Nat.mul_pos (pow10_pos k) (pow10_pos k)
  have e1 : a * 10 ^ k * 10 ^ (sb + k) = a * 10 ^ sb * (10 ^ k * 10 ^ k) := by
    rw [Nat.pow_add]
    simp only [Nat.mul_assoc, Nat.mul_left_comm, Nat.mul_comm]
  have e2 : b * 10 ^ k * 10 ^ (sa + k) = b * 10 ^ sa * (10 ^ k * 10 ^ k) := by
    rw [Nat.pow_add]
    simp only [Nat.mul_assoc, Nat.mul_left_comm, Nat.mul_comm]
  unfold decLe
  rw [e1, e2]
  constructor
  · intro h
    exact Nat.mul_le_mul_right _ h
  · intro h
    exact Nat.le_of_mul_le_mul_right h hp

/-! ### Two-dimensional clipping and pixel centers at 1x and 2x -/

/-- A pixel inside two clipped rectangles is exactly a pixel inside their
intersection, per axis, with half-open intervals. -/
theorem clip2d_intersect (px py ax bx ay by_ cx dx cy dy : Nat) :
    (((ax ≤ px ∧ px < bx) ∧ (ay ≤ py ∧ py < by_)) ∧
      ((cx ≤ px ∧ px < dx) ∧ (cy ≤ py ∧ py < dy))) ↔
    ((max ax cx ≤ px ∧ px < min bx dx) ∧ (max ay cy ≤ py ∧ py < min by_ dy)) := by
  omega

/-- At 2x, physical pixel `px` has its center inside the logical interval
`[l, l + w)` exactly when its logical cell `px / 2` is inside it. -/
theorem scale2_member (px l w : Nat) :
    (2 * l ≤ px ∧ px < 2 * (l + w)) ↔ (l ≤ px / 2 ∧ px / 2 < l + w) := by
  omega

theorem scale1_member (px l w : Nat) :
    (1 * l ≤ px ∧ px < 1 * (l + w)) ↔ (l ≤ px / 1 ∧ px / 1 < l + w) := by
  omega

/-! ### Scroll limits: outward deltas leave a fixed point -/

/-- Pushing further past the start leaves offset and residue at zero. -/
theorem scrollAxis_outward_low (q mx : Int) (hq : 0 ≤ q) (hm : 0 ≤ mx) :
    (scrollAxis 0 0 q mx).1 = 0 ∧ (scrollAxis 0 0 q mx).2 = 0 := by
  unfold scrollAxis trunc256
  dsimp only
  repeat' split
  all_goals omega

/-- Pushing further past the end leaves the maximum offset and zero residue. -/
theorem scrollAxis_outward_high (q mx : Int) (hq : q ≤ 0) (hm : 0 ≤ mx) :
    (scrollAxis mx 0 q mx).1 = mx ∧ (scrollAxis mx 0 q mx).2 = 0 := by
  unfold scrollAxis trunc256
  dsimp only
  repeat' split
  all_goals omega

end DashboardScene
