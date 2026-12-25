/-!
Independent contracts for the tray_host mapping and routing decisions.

Stated over naturals; they do not import or restate Odin and are not a
refinement proof. `Eval.lean` evaluates these definitions on a corpus that the
compiled Odin oracle must match.-/

namespace TrayHost

/-! ### Row numbering -/

def numericId (i : Nat) : Nat := i + 1

def lookup (id n : Nat) : Option Nat :=
  if id = 0 ∨ n < id then none else some (id - 1)

theorem lookup_numeric (i n : Nat) (h : i < n) : lookup (numericId i) n = some i := by
  unfold lookup numericId
  have h1 : ¬ (i + 1 = 0 ∨ n < i + 1) := by omega
  rw [ite_eq_right h1]
  rfl

theorem lookup_numeric_out (i n : Nat) (h : n ≤ i) : lookup (numericId i) n = none := by
  unfold lookup numericId
  have h1 : (i + 1 = 0 ∨ n < i + 1) := by omega
  rw [ite_eq_left h1]

theorem lookup_zero (n : Nat) : lookup 0 n = none := by
  unfold lookup
  have h1 : (0 = 0 ∨ n < 0) := Or.inl rfl
  rw [ite_eq_left h1]

theorem lookup_some_iff (id n i : Nat) :
    lookup id n = some i ↔ (0 < id ∧ id ≤ n ∧ i = id - 1) := by
  unfold lookup
  by_cases h : id = 0 ∨ n < id
  · rw [ite_eq_left h]
    constructor
    · intro e; cases e
    · intro ⟨a, b, _⟩; exfalso; omega
  · rw [ite_eq_right h]
    constructor
    · intro e
      have e' : id - 1 = i := Option.some.inj e
      omega
    · intro ⟨_, _, c⟩
      rw [c]

theorem numeric_injective (i j : Nat) (h : numericId i = numericId j) : i = j := by
  unfold numericId at h
  omega

/-- Capacity limits: `MAX_ROWS` in `portable/map.odin` (the projection limit
    enforced by `check_view`) and the native `st.MAX_ROWS`. Both are 64. The
    emitted-row bound derived from them is `map_spec_len_le` below. -/
def maxRows : Nat := 64
def nativeRows : Nat := 64

theorem row_capacity_limits : maxRows = 64 ∧ nativeRows = 64 ∧ maxRows ≤ nativeRows := by
  decide

/-! ### Paired media geometry -/

def stripOk (w1 h1 w2 h2 : Nat) : Prop :=
  1 ≤ w1 ∧ w1 ≤ 1841 ∧ h1 = 18 ∧ w2 = 2 * w1 ∧ h2 = 2 * h1

def gaugeOk (w1 h1 w2 h2 : Nat) : Prop :=
  w1 = 110 ∧ h1 = 18 ∧ w2 = 2 * w1 ∧ h2 = 2 * h1

def stride (w : Nat) : Nat := 4 * w
def packedLen (w h : Nat) : Nat := stride w * h

/-- Gekko's physical ceilings 4096 × 512 follow without widening acceptance. -/
theorem strip_fits_gekko (w1 h1 w2 h2 : Nat) (h : stripOk w1 h1 w2 h2) :
    w2 ≤ 4096 ∧ h2 ≤ 512 ∧ w2 ≤ 3682 ∧ h2 = 36 := by
  unfold stripOk at h
  omega

theorem gauge_fits_gekko (w1 h1 w2 h2 : Nat) (h : gaugeOk w1 h1 w2 h2) :
    w2 = 220 ∧ h2 = 36 ∧ w2 ≤ 512 ∧ h2 ≤ 512 := by
  unfold gaugeOk at h
  omega

theorem strip_cost_bound (w1 h1 w2 h2 : Nat) (h : stripOk w1 h1 w2 h2) :
    packedLen w1 h1 + packedLen w2 h2 ≤ 662760 := by
  unfold stripOk at h
  obtain ⟨a, b, c, d, e⟩ := h
  unfold packedLen stride
  subst c; subst d; subst e
  omega

theorem gauge_cost (w1 h1 w2 h2 : Nat) (h : gaugeOk w1 h1 w2 h2) :
    packedLen w1 h1 + packedLen w2 h2 = 39600 := by
  unfold gaugeOk at h
  obtain ⟨a, b, c, d⟩ := h
  subst a; subst b; subst c; subst d
  decide

/-- Total packed cost with nine gauges stays inside Gekko's 16 MiB budget. -/
theorem total_cost_bound : 662760 + 11 * 39600 = 1098360 ∧ 1098360 ≤ 16777216 := by
  decide

/-- Every row of an active image ends inside its buffer. -/
theorem row_end_in_buffer (w h y : Nat) (hy : y < h) :
    y * stride w + stride w ≤ packedLen w h := by
  unfold packedLen
  have h1 : (y + 1) * stride w ≤ h * stride w := Nat.mul_le_mul_right _ hy
  have h2 : (y + 1) * stride w = y * stride w + stride w := by
    rw [Nat.add_mul, Nat.one_mul]
  have h3 : stride w * h = h * stride w := Nat.mul_comm _ _
  rw [h3, ← h2]
  exact h1

/-- The sum of per-bar costs over a list of at most nine gauges. -/
def barsCost : List Unit → Nat
  | [] => 0
  | _ :: t => 39600 + barsCost t

theorem bars_cost_eq (l : List Unit) : barsCost l = 39600 * l.length := by
  induction l with
  | nil => rfl
  | cons _ t ih =>
    show 39600 + barsCost t = 39600 * (t.length + 1)
    rw [ih]
    omega

theorem bars_cost_bound (l : List Unit) (h : l.length ≤ 11) : barsCost l ≤ 435600 := by
  rw [bars_cost_eq]
  omega

/-! ### Publication revisions -/

def maxU64 : Nat := 18446744073709551615

/-- Attach starts at the returned lifetime; replacement succeeds below max. -/
def replace (rev : Nat) : Option Nat :=
  if rev < maxU64 then some (rev + 1) else none

theorem replace_increases (rev r : Nat) (h : replace rev = some r) : rev < r := by
  unfold replace at h
  by_cases c : rev < maxU64
  · rw [ite_eq_left c] at h
    have : rev + 1 = r := Option.some.inj h
    omega
  · rw [ite_eq_right c] at h
    cases h

theorem replace_no_wrap (rev : Nat) (hr : rev ≤ maxU64) (h : replace rev = none) :
    rev = maxU64 := by
  unfold replace at h
  by_cases c : rev < maxU64
  · rw [ite_eq_left c] at h
    cases h
  · omega

/-- A successful replacement never returns to the previous revision, so content
    reversal (A to B to A) cannot revive an earlier route. -/
theorem replace_never_returns (rev r : Nat) (h : replace rev = some r) : r ≠ rev := by
  have := replace_increases rev r h
  omega

/-! ### Routing -/

structure Tok where
  slot : Nat
  lifetime : Nat
  revision : Nat
  inst : Nat
  gen : Nat

inductive Verdict where
  | ok | staleHandle | staleRevision | foreign | staleGen | closed | unknown | disabled | busy
  deriving DecidableEq

/-- `kind`: 0 separator, 1 text, 2 gauge, 3 command, 4 check. `closed`,
    `enabled`, `pending` (an operation is pending) and `published` (the row's id
    reaches the native menu) are zero or nonzero flags. Order matches `route` in
    portable/host.odin: pending first, then token, revision, instance,
    generation, closed, unknown/unpublished, disabled. -/
def route (b : Tok) (evSlot evLife evRev : Nat) (inst gen : Nat) (closed : Nat)
    (count id kind : Nat) (enabled : Nat) (pending published : Nat) : Verdict :=
  if pending ≠ 0 then .busy
  else if evSlot ≠ b.slot ∨ evLife = 0 ∨ evLife ≠ b.lifetime then .staleHandle
  else if evRev = 0 ∨ evRev ≠ b.revision then .staleRevision
  else if inst ≠ b.inst then .foreign
  else if gen ≠ b.gen then .staleGen
  else if closed ≠ 0 then .closed
  else if id = 0 ∨ count < id ∨ kind = 0 ∨ published = 0 then .unknown
  else if (kind ≠ 3 ∧ kind ≠ 4) ∨ enabled = 0 then .disabled
  else .ok

/-- Acceptance exactly when every condition holds. -/
theorem route_ok_iff (b : Tok) (evSlot evLife evRev inst gen : Nat) (closed : Nat)
    (count id kind : Nat) (enabled : Nat) (pending published : Nat) :
    route b evSlot evLife evRev inst gen closed count id kind enabled pending published = .ok ↔
      (evSlot = b.slot ∧ evLife ≠ 0 ∧ evLife = b.lifetime ∧ evRev ≠ 0 ∧
        evRev = b.revision ∧ inst = b.inst ∧ gen = b.gen ∧ closed = 0 ∧
        id ≠ 0 ∧ id ≤ count ∧ (kind = 3 ∨ kind = 4) ∧ enabled ≠ 0 ∧
        pending = 0 ∧ published ≠ 0) := by
  unfold route
  by_cases h0 : (pending ≠ 0)
  · rw [ite_eq_left h0]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h0]
  by_cases h1 : (evSlot ≠ b.slot ∨ evLife = 0 ∨ evLife ≠ b.lifetime)
  · rw [ite_eq_left h1]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h1]
  by_cases h2 : (evRev = 0 ∨ evRev ≠ b.revision)
  · rw [ite_eq_left h2]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h2]
  by_cases h3 : (inst ≠ b.inst)
  · rw [ite_eq_left h3]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h3]
  by_cases h4 : (gen ≠ b.gen)
  · rw [ite_eq_left h4]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h4]
  by_cases h5 : (closed ≠ 0)
  · rw [ite_eq_left h5]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h5]
  by_cases h6 : (id = 0 ∨ count < id ∨ kind = 0 ∨ published = 0)
  · rw [ite_eq_left h6]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h6]
  by_cases h7 : ((kind ≠ 3 ∧ kind ≠ 4) ∨ enabled = 0)
  · rw [ite_eq_left h7]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h7]
  constructor
  · intro _; omega
  · intro _; rfl

/-- A stale revision, instance or generation never yields `ok`. -/
theorem stale_never_ok (b : Tok) (evSlot evLife evRev inst gen : Nat) (closed : Nat)
    (count id kind : Nat) (enabled : Nat) (pending published : Nat)
    (h : evRev ≠ b.revision ∨ inst ≠ b.inst ∨ gen ≠ b.gen) :
    route b evSlot evLife evRev inst gen closed count id kind enabled pending published ≠ .ok := by
  intro e
  have := (route_ok_iff b evSlot evLife evRev inst gen closed count id kind enabled pending published).1 e
  omega

theorem closed_never_ok (b : Tok) (evSlot evLife evRev inst gen : Nat)
    (count id kind : Nat) (enabled : Nat) (pending published : Nat) :
    route b evSlot evLife evRev inst gen 1 count id kind enabled pending published ≠ .ok := by
  intro e
  have := (route_ok_iff b evSlot evLife evRev inst gen 1 count id kind enabled pending published).1 e
  omega

/-- An unknown kind (code ≥ 5), a separator, text or gauge never yields `ok`,
    whatever the enabled flag says (matches `route` in portable/host.odin). -/
theorem non_action_never_ok (b : Tok) (evSlot evLife evRev inst gen : Nat) (closed : Nat)
    (count id kind : Nat) (enabled : Nat) (pending published : Nat) (h : kind ≠ 3 ∧ kind ≠ 4) :
    route b evSlot evLife evRev inst gen closed count id kind enabled pending published ≠ .ok := by
  intro e
  have := (route_ok_iff b evSlot evLife evRev inst gen closed count id kind enabled pending published).1 e
  omega

theorem unknown_kind_never_ok (b : Tok) (evSlot evLife evRev inst gen : Nat) (closed : Nat)
    (count id : Nat) (kind : Nat) (enabled : Nat) (pending published : Nat) (h : 5 ≤ kind) :
    route b evSlot evLife evRev inst gen closed count id kind enabled pending published ≠ .ok :=
  non_action_never_ok b evSlot evLife evRev inst gen closed count id kind enabled pending published
    ⟨by omega, by omega⟩

/-- A pending operation or an unpublished id never yields `ok`. -/
theorem pending_never_ok (b : Tok) (evSlot evLife evRev inst gen : Nat) (closed : Nat)
    (count id kind : Nat) (enabled : Nat) (published : Nat) :
    route b evSlot evLife evRev inst gen closed count id kind enabled 1 published = .busy := by
  unfold route
  simp

theorem unpublished_never_ok (b : Tok) (evSlot evLife evRev inst gen : Nat) (closed : Nat)
    (count id kind : Nat) (enabled : Nat) (pending : Nat) :
    route b evSlot evLife evRev inst gen closed count id kind enabled pending 0 ≠ .ok := by
  intro e
  have := (route_ok_iff b evSlot evLife evRev inst gen closed count id kind enabled pending 0).1 e
  omega

/-! ### Ranked #8: `map_spec` (mapping.odin) -/

/-- Model entry: a separator, or a non-separator row with its id and whether it
    is published (`published(id)` in portable/map.odin). -/
inductive Ent where
  | sep
  | row (id : Nat) (pub : Bool)

inductive Out where
  | sep
  | row (id : Nat)
  deriving DecidableEq

/-- `s`: something was emitted (`n > 0`); `p`: separator pending. Mirrors the
    loop in `map_spec`: a separator sets `pending := n > 0`; an unpublished row
    is skipped; a published row first emits one separator if pending. -/
def mapGo : List Ent → Bool → Bool → List Out
  | [], _, _ => []
  | .sep :: t, s, _ => mapGo t s s
  | .row id pub :: t, s, p =>
      if pub then
        (if p then Out.sep :: Out.row id :: mapGo t true false
         else Out.row id :: mapGo t true false)
      else mapGo t s p

def mapSpec (es : List Ent) : List Out := mapGo es false false

def pubIds : List Ent → List Nat
  | [] => []
  | .sep :: t => pubIds t
  | .row id pub :: t => if pub then id :: pubIds t else pubIds t

def outIds : List Out → List Nat
  | [] => []
  | .sep :: t => outIds t
  | .row id :: t => id :: outIds t

/-- Never more output than input (every separator is paid for by an input one). -/
theorem mapGo_len (es : List Ent) : ∀ (s p : Bool),
    (mapGo es s p).length ≤ es.length + p.toNat := by
  induction es with
  | nil => intro s p; simp [mapGo]
  | cons e t ih =>
    intro s p
    cases e with
    | sep =>
      have h1 := ih s s
      simp only [mapGo, List.length_cons]
      cases s <;> cases p <;> simp at h1 ⊢ <;> omega
    | row id pub =>
      have h2 := ih true false
      have h3 := ih s p
      cases pub <;> cases p <;> simp [mapGo] at h2 h3 ⊢ <;> omega

theorem map_spec_len_le (es : List Ent) : (mapSpec es).length ≤ es.length := by
  have := mapGo_len es false false
  simpa [mapSpec] using this

/-- Emitted rows ≤ 64 for any admitted projection (≤ `maxRows` entries), within
    the native capacity. -/
theorem row_capacity (es : List Ent) (h : es.length ≤ maxRows) :
    (mapSpec es).length ≤ nativeRows := by
  have := map_spec_len_le es
  unfold maxRows at h
  unfold nativeRows
  omega

/-- Published rows are emitted exactly once, in input order, and nothing else
    (unpublished entries are excluded). -/
theorem mapGo_ids (es : List Ent) : ∀ (s p : Bool), outIds (mapGo es s p) = pubIds es := by
  induction es with
  | nil => intro s p; simp [mapGo, outIds, pubIds]
  | cons e t ih =>
    intro s p
    cases e with
    | sep => simp [mapGo, pubIds, ih]
    | row id pub =>
      cases pub <;> cases p <;> simp [mapGo, pubIds, outIds, ih]

theorem map_spec_order (es : List Ent) : outIds (mapSpec es) = pubIds es :=
  mapGo_ids es false false

/-- `chk prevSep out`: no separator follows a separator (or the start when
    `prevSep` is true) and the list does not end in a separator. -/
def chk : Bool → List Out → Bool
  | prev, [] => !prev
  | prev, .sep :: t => !prev && chk true t
  | _, .row _ :: t => chk false t

theorem mapGo_chk (es : List Ent) : ∀ (p : Bool), chk false (mapGo es true p) = true := by
  induction es with
  | nil => intro p; simp [mapGo, chk]
  | cons e t ih =>
    intro p
    cases e with
    | sep => simpa [mapGo] using ih true
    | row id pub =>
      cases pub <;> cases p <;> simp [mapGo, chk, ih]

/-- No leading, trailing or consecutive separators (empty output allowed). -/
theorem map_spec_separators (es : List Ent) :
    mapSpec es = [] ∨ chk true (mapSpec es) = true := by
  unfold mapSpec
  induction es with
  | nil => left; rfl
  | cons e t ih =>
    cases e with
    | sep => simpa [mapGo] using ih
    | row id pub =>
      cases pub
      · simpa [mapGo] using ih
      · right; simp [mapGo, chk, mapGo_chk]

/-- Boundary witness: maximal 64-entry input, all published. -/
example : (mapSpec (List.replicate 64 (Ent.row 1 true))).length = 64 := by decide

/-- Boundary witness: 64 entries alternating row/separator drop the trailing one. -/
example : (mapSpec (List.flatten (List.replicate 32 [Ent.row 1 true, Ent.sep]))).length = 63 := by
  decide

/-- Boundary witness: every row between two separators filtered out collapses
    them to one separator. -/
example : mapSpec [.row 1 true, .sep, .row 2 false, .row 3 false, .sep, .row 4 true] =
    [.row 1, .sep, .row 4] := by decide

/-- Boundary witness: filtered leading and trailing sections leave no separator. -/
example : mapSpec [.row 1 false, .sep, .row 2 true, .sep, .row 3 false] = [.row 2] := by decide

/-! ### Status bar primary (left-click) vs secondary (right-click / Control+click) dispatch -/

/-- Outcome of clicking the native macOS status bar item. Mirrors
    `is_secondary_click` / `imp_toggle_popover` in `vendor/gekko/status_item/popover.odin`
    and `primary_action_id` binding in `odin/tray_host/mapping.odin`. -/
inductive StatusClickOutcome where
  | primaryAction
  | togglePopover
  | openMenu
  deriving DecidableEq

/-- Secondary click is either a right mouse button event or a Control-modified click. -/
def isSecondaryClick (isRightMouse ctrlModifier : Bool) : Bool :=
  isRightMouse || ctrlModifier

/-- Dispatch decision for a status bar button click (mirrors `imp_toggle_popover`
    in `vendor/gekko/status_item/popover.odin:360-374`):
    - When `isSecondaryClick` is false and `primaryId ≠ 0`, fire `.primaryAction`
      (open Dashboard) without opening the popover or menu, regardless of `popoverEnabled`.
    - Otherwise, if `popoverEnabled = true`, toggle the popover.
    - Otherwise (`popoverEnabled = false`, e.g. NSMenu fallback or `ODIN_TEST`), open the native menu. -/
def statusClickDispatch (isRightMouse ctrlModifier popoverEnabled : Bool)
    (primaryId : Nat) : StatusClickOutcome :=
  if !isSecondaryClick isRightMouse ctrlModifier && primaryId ≠ 0 then .primaryAction
  else if popoverEnabled then .togglePopover
  else .openMenu

/-- Ordinary left-click with a bound primary action always opens the Dashboard
    and never opens the popover or menu. -/
theorem left_click_dispatches_primary (popoverEnabled : Bool) (primaryId : Nat) (h : primaryId ≠ 0) :
    statusClickDispatch false false popoverEnabled primaryId = .primaryAction := by
  unfold statusClickDispatch isSecondaryClick
  simp [h]

/-- Right-click with popover enabled always toggles the popover, even when a
    primary action is bound. -/
theorem right_click_toggles_popover (ctrlModifier : Bool) (primaryId : Nat) :
    statusClickDispatch true ctrlModifier true primaryId = .togglePopover := by
  unfold statusClickDispatch isSecondaryClick
  rfl

/-- Control+left-click with popover enabled always toggles the popover. -/
theorem ctrl_left_click_toggles_popover (primaryId : Nat) :
    statusClickDispatch false true true primaryId = .togglePopover := by
  unfold statusClickDispatch isSecondaryClick
  rfl

/-- When no primary action is bound (`primaryId = 0`), left-click falls back to
    toggling the popover when popover mode is enabled. -/
theorem unbound_primary_left_click_toggles_popover :
    statusClickDispatch false false true 0 = .togglePopover := by
  rfl

/-- When popover mode is disabled (NSMenu fallback or `ODIN_TEST`), a secondary
    click opens the native menu instead of leaving the user with no menu. -/
theorem secondary_click_without_popover_opens_menu (primaryId : Nat) :
    statusClickDispatch true false false primaryId = .openMenu := by
  unfold statusClickDispatch isSecondaryClick
  rfl

/-- When popover mode is disabled and no primary action is bound (`ODIN_TEST`),
    left-click opens the native menu. -/
theorem unbound_left_click_without_popover_opens_menu :
    statusClickDispatch false false false 0 = .openMenu := by
  rfl

/-- Binding `primary_action_id := numericId i` for an in-bounds `open_dashboard`
    entry guarantees `primaryId ≠ 0` and exact `lookup` recovery of index `i`. -/
theorem primary_id_nonzero_and_lookup (i n : Nat) (h : i < n) :
    numericId i ≠ 0 ∧ lookup (numericId i) n = some i := by
  constructor
  · unfold numericId; omega
  · exact lookup_numeric i n h

end TrayHost
