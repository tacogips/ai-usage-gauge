import Std

namespace DashboardPanels

inductive Panel where
  | overview | subscription | charts | detail | system
  deriving DecidableEq

inductive Gesture where
  | idle | held (source : Panel) | moving (source : Panel)

def release (g : Gesture) (dst : Option Panel) : Option (Panel × Panel) :=
  match g, dst with
  | .moving p, some q => if p = q then none else some (p, q)
  | _, _ => none

theorem no_drag_no_move (p : Panel) (d : Option Panel) :
    release (.held p) d = none := by cases d <;> rfl

theorem cancelled_no_move (d : Option Panel) : release .idle d = none := by
  cases d <;> rfl

theorem outside_no_move (g : Gesture) : release g none = none := by
  cases g <;> rfl

theorem same_no_move (p : Panel) : release (.moving p) (some p) = none := by
  simp [release]

theorem accepted (p q : Panel) (h : p ≠ q) :
    release (.moving p) (some q) = some (p, q) := by simp [release, h]

-- Order preservation is proved for the real reducer in namespace PanelOrder
-- (drop_items_perm), replacing the earlier adjacent-swap abstraction.
end DashboardPanels

namespace DashboardQuota
-- -1 denotes missing. Exhaustion (zero) must win over any larger quota.
def primary (w h : Int) : Int :=
  if w < 0 then h else if h < 0 then w else min w h

theorem bounds (w h : Int) (hw : -1 ≤ w ∧ w ≤ 100) (hh : -1 ≤ h ∧ h ≤ 100) :
    -1 ≤ primary w h ∧ primary w h ≤ 100 ∧
    (primary w h = -1 ↔ w = -1 ∧ h = -1) := by
  unfold primary
  split <;> first | omega | (split <;> omega)

theorem tightest (w h : Int) (hw : 0 ≤ w) (hh : 0 ≤ h) :
    primary w h = min w h := by
  unfold primary
  split <;> first | omega | (split <;> omega)
end DashboardQuota

namespace DashboardPanels
def code : Panel → Nat
  | .overview => 49
  | .subscription => 50
  | .charts => 51
  | .detail => 52
  | .system => 53

def parseCode : Nat → Option Panel
  | 49 => some .overview
  | 50 => some .subscription
  | 51 => some .charts
  | 52 => some .detail
  | 53 => some .system
  | _ => none

theorem code_roundtrip (p : Panel) : parseCode (code p) = some p := by
  cases p <;> rfl

theorem order_roundtrip (xs : List Panel) :
    (xs.map code).map parseCode = xs.map some := by
  induction xs with
  | nil => rfl
  | cons x xs ih => simp [List.map_cons, code_roundtrip, ih]
end DashboardPanels

namespace DashboardPanels
-- Moving one tile to a row boundary or alongside an unpaired tile
-- is insertion in a split of the remaining sequence.
theorem insert_perm (p : Panel) (a b : List Panel) :
    (a ++ p :: b).Perm (p :: (a ++ b)) := by
  induction a with
  | nil => exact .refl _
  | cons x xs ih => exact (ih.cons x).trans (List.Perm.swap p x (xs ++ b))

theorem drop_preserves (p : Panel) (a b c d : List Panel)
    (same : a ++ b = c ++ d) :
    (a ++ p :: b).Perm (c ++ p :: d) := by
  apply (insert_perm p a b).trans
  rw [same]
  exact (insert_perm p c d).symm

theorem two_columns (width : Nat) (fits : 588 ≤ width) :
    255 ≤ (width - 12) / 2 - 32 ∧
    255 ≤ width - 12 - (width - 12) / 2 - 32 := by omega

def tileCode (p : Panel) (left : Bool) := code p + if left then 16 else 0
theorem tile_roundtrip (p : Panel) (left : Bool) :
    let n := tileCode p left
    (parseCode (if n ≥ 65 then n - 16 else n), decide (n ≥ 65)) = (some p, left) := by
  cases p <;> cases left <;> rfl
end DashboardPanels

namespace DashboardPanels
-- Widths in logical points. A paired row reserves a 12pt gutter.
def panelWidth (w : Nat) :=
  let row := if w < 740 then w - 32 else w - 282
  if 588 ≤ row then (row - 12) / 2 else row

def tileWidth (panel : Nat) :=
  let inside := panel - 32
  if inside < 512 then inside else (inside - 12) / 2

theorem ring_space (w panel : Nat) (valid : 320 ≤ w)
    (placed : panelWidth w ≤ panel) : 250 ≤ tileWidth panel := by
  unfold panelWidth at placed
  unfold tileWidth
  simp only at placed ⊢
  split at placed <;> split at placed <;> split <;> omega
end DashboardPanels

namespace DashboardPanels
-- The screen-space pointer stays put while the document moves underneath.
-- The release must use the new document coordinate, even without another drag.
def afterZone (y scroll top height : Nat) : Prop :=
  top ≤ y + scroll ∧ y + scroll < top + height ∧
    78 * height < 100 * (y + scroll - top)

theorem scroll_into_after (y scroll top height : Nat)
    (inside : top ≤ y + scroll) (below : y + scroll < top + height)
    (bottom : 100 * top + 78 * height < 100 * (y + scroll)) :
    afterZone y scroll top height := by
  unfold afterZone
  omega

theorem scroll_fixture :
    ¬ afterZone 370 0 328 382 ∧ afterZone 370 300 328 382 := by
  unfold afterZone
  omega
end DashboardPanels

namespace DashboardPanels
-- Resident fixture at 960 x 720. The header is 42 points high.
theorem header_to_before (x down up : Nat)
    (hx : 266 ≤ x ∧ x < 944) (hd : 330 ≤ down ∧ down < 372)
    (hu : 74 ≤ up ∧ up < 127) :
    x - 266 < 678 ∧ down - 330 < 42 ∧
    100 * (up - 74) < 22 * 240 ∧
    release (.moving .subscription) (some .overview) = some (.subscription, .overview) := by
  exact ⟨by omega, by omega, by omega, accepted _ _ (by decide)⟩

-- Budget plus the five provider annuli, including the third provider row.
def centers (moved : Bool) : List (Nat × Nat) :=
  let y := if moved then 176 else 432
  [(647,if moved then 566 else 168),(318,y),(647,y),(318,y+112),(647,y+112),(318,y+224)]

theorem all_rings_fit (moved : Bool) :
    (centers moved).length = 6 ∧ (centers moved).Nodup ∧
    (centers moved).all (fun c => decide (24 ≤ c.1 ∧ c.1 + 24 ≤ 960 ∧
      24 ≤ c.2 ∧ c.2 + 24 ≤ 720)) = true := by
  cases moved <;> decide
end DashboardPanels

namespace DashboardPanels
-- The summary ends at 60 and the first row starts at 74. Only an
-- existing drag can use the intervening space as a drop target.
def insertion (top gap y : Nat) (down : Bool) : Option Panel :=
  if !down && decide (y + gap ≥ top ∧ y < top) then some .overview else none

theorem top_gap (y : Nat) (h : 60 ≤ y ∧ y < 74) :
    release (.moving .subscription) (insertion 74 14 y false) =
      some (.subscription, .overview) := by
  have hy : y + 14 ≥ 74 := by omega
  simp [insertion, hy, h.2, release]

theorem header_protected (y : Nat) (h : y < 60) :
    insertion 74 14 y false = none := by
  have hy : ¬ (y + 14 ≥ 74) := by omega
  simp [insertion, hy]

theorem gap_no_grab (top gap y : Nat) : insertion top gap y true = none := by
  simp [insertion]
end DashboardPanels

namespace DashboardPanels
-- An activating click on a header may precede the focus notification.
-- Gaining focus cannot discard it. Resigning focus cancels even mid-drag.
def onFocus (g : Gesture) (active : Bool) : Gesture :=
  if active then g else .idle

def beginDrag (g : Gesture) : Gesture :=
  match g with
  | .held p => .moving p
  | other => other

theorem activation_order (g : Gesture) (active : Bool) :
    beginDrag (onFocus g active) = onFocus (beginDrag g) active := by
  cases active <;> rfl

theorem first_drag (p q : Panel) (h : p ≠ q) :
    release (beginDrag (onFocus (.held p) true)) (some q) = some (p,q) :=
  accepted p q h

theorem blur_cancels (g : Gesture) (d : Option Panel) :
    release (onFocus g false) d = none := cancelled_no_move d
end DashboardPanels

namespace DashboardPanels
-- In a vertical stack a header takes the source's old side of the target
-- out of consideration. A downward drag must cross the target row.
def afterHeader (source target y : Nat) : Bool :=
  decide (source < target ∧ target ≤ y ∧ y < target + 42)

theorem header_swap (a b : Panel) (distinct : a ≠ b) (top next y : Nat)
    (below : top < next) (hit : next ≤ y ∧ y < next + 42) :
    (if afterHeader top next y then [b,a] else [a,b]) = [b,a] ∧
    release (.moving a) (some b) = some (a,b) := by
  simp [afterHeader, below, hit.1, hit.2, release, distinct]

theorem upper_header_before (source target y : Nat) (above : target < source) :
    afterHeader source target y = false := by
  simp [afterHeader, Nat.not_lt.mpr (Nat.le_of_lt above)]
end DashboardPanels

namespace DashboardPanels

def exitView (g : Gesture) (_preview : Option Panel) : Gesture × Option Panel :=
  (g, none)

theorem exit_clears_only_preview (g : Gesture) (preview : Option Panel) :
    (exitView g preview).2 = none ∧ release (exitView g preview).1 none = none := by
  cases g <;> simp [exitView, release]

theorem reentry_uses_release_target (p q : Panel) (h : p ≠ q) (preview : Option Panel) :
    release (exitView (.moving p) preview).1 (some q) = some (p,q) :=
  accepted p q h
end DashboardPanels

namespace PanelOrder
open DashboardPanels

-- The reducer in order.odin, over lists. `items` is the row-major order,
-- `left` holds the panels whose next item shares their row, and `vis` is the
-- visibility mask layout_compute uses. A drop detaches the source, keeps every
-- other pair by identity, then inserts it before or after the target's row.
inductive Side where
  | before | after | left | right
  deriving DecidableEq

abbrev Vis := Panel → Bool

structure Ord where
  items : List Panel
  left : List Panel
  deriving DecidableEq

def allVisible : Vis := fun _ => true

-- Items i and i+1 share a visible row (both among the first `live` items).
def paired (items left : List Panel) (vis : Vis) (live i : Nat) : Bool :=
  decide (i + 1 < live) &&
    match items[i]?, items[i+1]? with
    | some a, some b => left.contains a && vis a && vis b
    | _, _ => false

def detachLeft (o : Ord) (src : Panel) : List Panel :=
  let si := o.items.idxOf src
  o.left.filter fun p => p != src && (si == 0 || o.items[si-1]? != some p)

def anchor1 (o : Ord) (src target : Panel) : Nat :=
  if o.items.idxOf src < o.items.idxOf target then o.items.idxOf target - 1 else o.items.idxOf target

def anchor2 (o : Ord) (vis : Vis) (src target : Panel) : Nat :=
  if 0 < anchor1 o src target &&
     paired (o.items.erase src) (detachLeft o src) vis 4 (anchor1 o src target - 1)
  then anchor1 o src target - 1 else anchor1 o src target

def isFull (o : Ord) (vis : Vis) (src target : Panel) : Bool :=
  paired (o.items.erase src) (detachLeft o src) vis 4 (anchor2 o vis src target)

def anchor3 (o : Ord) (vis : Vis) (src target : Panel) (side : Side) : Nat :=
  if side == .after || side == .right
  then anchor2 o vis src target + (if isFull o vis src target then 2 else 1)
  else anchor2 o vis src target

def drop (o : Ord) (vis : Vis) (src target : Panel) (side : Side) : Ord :=
  let items0 := o.items.erase src
  let left1 := detachLeft o src
  let a2 := anchor2 o vis src target
  let left2 :=
    if isFull o vis src target then left1
    else
      let cleared := left1.filter fun p =>
        some p != items0[a2]? && (a2 == 0 || some p != items0[a2-1]?)
      match side with
      | .left => src :: cleared
      | .right => target :: cleared
      | _ => cleared
  ⟨items0.insertIdx (anchor3 o vis src target side) src, left2⟩

theorem paired_lt {items left : List Panel} {vis : Vis} {live i : Nat}
    (h : paired items left vis live i = true) : i + 1 < live := by
  unfold paired at h
  simp only [Bool.and_eq_true, decide_eq_true_eq] at h
  exact h.1

theorem idx_ne (xs : List Panel) (a b : Panel) (ha : a ∈ xs) (hb : b ∈ xs) (h : a ≠ b) :
    xs.idxOf a ≠ xs.idxOf b := by
  intro e
  have h1 := List.getElem_idxOf (List.idxOf_lt_length_iff.mpr ha)
  have h2 := List.getElem_idxOf (List.idxOf_lt_length_iff.mpr hb)
  have : xs[xs.idxOf a]'(List.idxOf_lt_length_iff.mpr ha) = xs[xs.idxOf b]'(List.idxOf_lt_length_iff.mpr hb) := by
    simp [e]
  rw [h1, h2] at this
  exact h this

theorem anchor1_le (o : Ord) (src target : Panel)
    (len : o.items.length = 5) (hs : src ∈ o.items) (ht : target ∈ o.items) (ne : src ≠ target) :
    anchor1 o src target ≤ 3 := by
  have hsl := List.idxOf_lt_length_iff.mpr hs
  have htl := List.idxOf_lt_length_iff.mpr ht
  have hne := idx_ne o.items src target hs ht ne
  unfold anchor1
  split <;> omega

theorem anchor2_le (o : Ord) (vis : Vis) (src target : Panel)
    (len : o.items.length = 5) (hs : src ∈ o.items) (ht : target ∈ o.items) (ne : src ≠ target) :
    anchor2 o vis src target ≤ 3 := by
  have := anchor1_le o src target len hs ht ne
  unfold anchor2
  split <;> omega

theorem anchor3_le (o : Ord) (vis : Vis) (src target : Panel) (side : Side)
    (len : o.items.length = 5) (hs : src ∈ o.items) (ht : target ∈ o.items) (ne : src ≠ target) :
    anchor3 o vis src target side ≤ 4 := by
  have h2 := anchor2_le o vis src target len hs ht ne
  have hf : isFull o vis src target = true → anchor2 o vis src target + 1 < 4 :=
    fun h => paired_lt h
  unfold anchor3
  cases hfull : isFull o vis src target
  · split <;> simp <;> omega
  · have := hf hfull
    split <;> simp <;> omega

theorem drop_items_perm (o : Ord) (vis : Vis) (src target : Panel) (side : Side)
    (len : o.items.length = 5) (hs : src ∈ o.items) (ht : target ∈ o.items) (ne : src ≠ target) :
    (drop o vis src target side).items.Perm o.items := by
  have h0 : (o.items.erase src).length = 4 := by rw [List.length_erase_of_mem hs]; omega
  have hb := anchor3_le o vis src target side len hs ht ne
  unfold drop
  simp only
  exact (List.perm_insertIdx src _ (by omega)).trans (List.perm_cons_erase hs).symm

theorem drop_nodup (o : Ord) (vis : Vis) (src target : Panel) (side : Side)
    (len : o.items.length = 5) (hs : src ∈ o.items) (ht : target ∈ o.items) (ne : src ≠ target)
    (nd : o.items.Nodup) : (drop o vis src target side).items.Nodup :=
  (drop_items_perm o vis src target side len hs ht ne).nodup_iff.mpr nd

theorem drop_length (o : Ord) (vis : Vis) (src target : Panel) (side : Side)
    (len : o.items.length = 5) (hs : src ∈ o.items) (ht : target ∈ o.items) (ne : src ≠ target) :
    (drop o vis src target side).items.length = 5 := by
  rw [(drop_items_perm o vis src target side len hs ht ne).length_eq, len]

-- A pair bit appears only on the moved panel or the target; every other
-- pair of the original order is the same pair of identities.
theorem mem_detachLeft {o : Ord} {src p : Panel} (h : p ∈ detachLeft o src) : p ∈ o.left := by
  unfold detachLeft at h
  exact (List.mem_filter.mp h).1

theorem drop_left_sound (o : Ord) (vis : Vis) (src target p : Panel) (side : Side)
    (h : p ∈ (drop o vis src target side).left) : p = src ∨ p = target ∨ p ∈ o.left := by
  unfold drop at h
  simp only at h
  split at h
  · exact Or.inr (Or.inr (mem_detachLeft h))
  · have key : ∀ q : Panel, q ∈ (detachLeft o src).filter (fun p =>
        some p != (o.items.erase src)[anchor2 o vis src target]? &&
        (anchor2 o vis src target == 0 || some p != (o.items.erase src)[anchor2 o vis src target - 1]?)) →
        q ∈ o.left := fun q hq => mem_detachLeft (List.mem_filter.mp hq).1
    cases side
    · exact Or.inr (Or.inr (key p h))
    · exact Or.inr (Or.inr (key p h))
    · rcases List.mem_cons.mp h with h | h
      · exact Or.inl h
      · exact Or.inr (Or.inr (key p h))
    · rcases List.mem_cons.mp h with h | h
      · exact Or.inr (Or.inl h)
      · exact Or.inr (Or.inr (key p h))

theorem drop_full_keeps (o : Ord) (vis : Vis) (src target p : Panel) (side : Side)
    (full : isFull o vis src target = true) (hp : p ∈ detachLeft o src) :
    p ∈ (drop o vis src target side).left := by
  unfold drop
  simp [full, hp]

theorem detach_keeps (o : Ord) (src p : Panel) (hp : p ∈ o.left) (hne : p ≠ src)
    (hpred : o.items[o.items.idxOf src - 1]? ≠ some p ∨ o.items.idxOf src = 0) :
    p ∈ detachLeft o src := by
  unfold detachLeft
  rw [List.mem_filter]
  refine ⟨hp, ?_⟩
  rcases hpred with h | h
  · simp [hne, h]
  · simp [hne, h]

open Panel in
def hideSub : Vis := fun p => p != subscription

open Panel in
def pairedOS : Ord := ⟨[overview, subscription, charts, detail, system], [overview]⟩

open Panel in
-- B-08: with the Subscription panel hidden, dropping Charts on Overview's
-- left must not inherit the stale (Overview, Subscription) pair.
theorem hidden_pair_ignored :
    drop pairedOS hideSub charts overview .left =
      ⟨[charts, overview, subscription, detail, system], [charts]⟩ := by decide

open Panel in
-- The same gesture with every panel visible sees a full row and inserts before it.
theorem visible_pair_is_full :
    drop pairedOS allVisible charts overview .left =
      ⟨[charts, overview, subscription, detail, system], [overview]⟩ := by decide

open Panel in
theorem visibility_matters :
    drop pairedOS hideSub charts overview .left ≠ drop pairedOS allVisible charts overview .left := by
  decide

open Panel in
-- Dropping after a half-hidden pair does not separate Overview from Subscription
-- in a way the layout would show: the visible row is just Overview.
theorem hidden_pair_after :
    drop pairedOS hideSub charts overview .after =
      ⟨[overview, charts, subscription, detail, system], []⟩ := by decide

open Panel in
-- An unrelated pair (Charts, Detail) survives a move of Subscription.
theorem unrelated_pair_kept :
    (drop ⟨[overview, subscription, charts, detail, system], [charts]⟩ allVisible subscription overview .before).left
      = [charts] := by decide

open Panel in
theorem hidden_unrelated_pair_kept :
    (drop ⟨[overview, subscription, charts, detail, system], [charts]⟩ hideSub overview detail .after).left
      = [charts] := by
  decide

-- Hidden panels never pair, for any mask.
theorem hidden_never_pairs (items left : List Panel) (vis : Vis) (live i : Nat) (p : Panel)
    (hp : vis p = false) (h : items[i]? = some p ∨ items[i+1]? = some p) :
    paired items left vis live i = false := by
  unfold paired
  rcases h with h | h
  · simp only [h]
    cases items[i+1]? <;> simp [hp]
  · simp only [h]
    cases items[i]? <;> simp [hp]

end PanelOrder

namespace PanelLayout
open DashboardPanels

-- Document space (before scroll). Panels stack from `top`; each occupies
-- [y, y+h) and a 16 point gap separates it from the next. Nothing is
-- clipped to the viewport height: sections below it are reached by scrolling.
def stack (top : Int) : List Int → List (Int × Int)
  | [] => []
  | h :: hs => (top, h) :: stack (top + h + 16) hs

def stackEnd (top : Int) : List Int → Int
  | [] => top
  | h :: hs => stackEnd (top + h + 16) hs

theorem stack_lower (hs : List Int) (top : Int) (ok : ∀ h ∈ hs, 0 ≤ h) :
    ∀ r ∈ stack top hs, top ≤ r.1 := by
  induction hs generalizing top with
  | nil => simp [stack]
  | cons h t ih =>
    intro r hr
    have h0 : 0 ≤ h := ok h (by simp)
    simp only [stack, List.mem_cons] at hr
    rcases hr with hr | hr
    · subst hr; simp
    · have := ih (top + h + 16) (fun x hx => ok x (by simp [hx])) r hr
      omega

theorem end_ge (hs : List Int) (top : Int) (ok : ∀ h ∈ hs, 0 ≤ h) :
    top ≤ stackEnd top hs := by
  induction hs generalizing top with
  | nil => simp [stackEnd]
  | cons h t ih =>
    have h0 : 0 ≤ h := ok h (by simp)
    have := ih (top + h + 16) (fun x hx => ok x (by simp [hx]))
    simp only [stackEnd]
    omega

-- Every section ends inside the document extent [0, content height).
theorem stack_upper (hs : List Int) (top : Int) (ok : ∀ h ∈ hs, 0 ≤ h) :
    ∀ r ∈ stack top hs, r.1 + r.2 ≤ stackEnd top hs := by
  induction hs generalizing top with
  | nil => simp [stack]
  | cons h t ih =>
    intro r hr
    have h0 : 0 ≤ h := ok h (by simp)
    simp only [stack, stackEnd, List.mem_cons] at hr ⊢
    rcases hr with hr | hr
    · subst hr
      have := end_ge t (top + h + 16) (fun x hx => ok x (by simp [hx]))
      simp only
      omega
    · exact ih (top + h + 16) (fun x hx => ok x (by simp [hx])) r hr

-- Sections are pairwise disjoint in document space.
theorem stack_disjoint (hs : List Int) (top : Int) (ok : ∀ h ∈ hs, 0 ≤ h) :
    (stack top hs).Pairwise (fun a b => a.1 + a.2 < b.1) := by
  induction hs generalizing top with
  | nil => simp [stack]
  | cons h t ih =>
    have h0 : 0 ≤ h := ok h (by simp)
    simp only [stack]
    refine List.Pairwise.cons ?_ (ih (top + h + 16) (fun x hx => ok x (by simp [hx])))
    intro b hb
    have := stack_lower t (top + h + 16) (fun x hx => ok x (by simp [hx])) b hb
    simp
    omega

-- Compact resident layout (w < 740): panels start below the provider list.
def docTop (w providers : Int) : Int := if w < 740 then 206 + providers * 36 + 28 else 74

-- 320 x 200 with no providers: the first section starts at y = 234, below
-- the 200 point viewport. It is a legal document-space section; scrolling
-- by 100 and pointing at viewport y = 134 reaches its header.
theorem off_viewport_legal : docTop 320 0 = 234 ∧ 200 ≤ docTop 320 0 := by decide

theorem scrolled_doc_coordinate : (134 : Int) + 100 = docTop 320 0 := by decide

-- Mouse-down hits the 42 point header only; the body and the gutter
-- above a section are inert. A drag in the 16 point gutter (never above
-- the 60 point toolbar) means "insert before".
inductive Hit where
  | none | before
  deriving DecidableEq

def downHit (ry : Int) (y : Int) : Hit :=
  if ry ≤ y ∧ y < ry + 42 then .before else .none

def dragGutter (ry y : Int) (hasSource : Bool) : Hit :=
  if y < ry && hasSource && max 60 (ry - 16) ≤ y then .before else .none

theorem header_down (ry y : Int) (h : ry ≤ y) (h2 : y < ry + 42) : downHit ry y = .before := by
  unfold downHit; simp [h, h2]

theorem body_inert (ry y : Int) (h : ry + 42 ≤ y) : downHit ry y = .none := by
  unfold downHit; simp; omega

theorem gutter_inert_on_down (ry y : Int) (h : y < ry) : downHit ry y = .none := by
  unfold downHit; simp; omega

theorem gutter_drag_before (ry y : Int) (h1 : y < ry) (h2 : max 60 (ry - 16) ≤ y) :
    dragGutter ry y true = .before := by
  unfold dragGutter; simp [h1, h2]

theorem gutter_needs_source (ry y : Int) : dragGutter ry y false = .none := by
  unfold dragGutter; simp

theorem toolbar_protected (ry y : Int) (h : y < 60) : dragGutter ry y true = .none := by
  unfold dragGutter; simp; omega

-- Witness: the gutter point (r.x + 10, r.y - 1) of the first compact panel.
theorem gutter_witness :
    downHit (docTop 320 0) (docTop 320 0 - 1) = .none ∧
    dragGutter (docTop 320 0) (docTop 320 0 - 1) true = .before := by decide

end PanelLayout

namespace DashboardPanels
-- Four historical wire IDs decode and append the new unpaired panel.
def decodeLegacy (xs : List Nat) : List (Option Panel) := xs.map parseCode ++ [some .system]
theorem legacy4_decodes_with_system :
    decodeLegacy [49, 50, 51, 52] = [some .overview, some .subscription, some .charts, some .detail, some .system] := by rfl
end DashboardPanels
