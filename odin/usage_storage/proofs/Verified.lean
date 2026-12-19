/-!
Independent mathematical contracts and proofs for `odin/usage_storage`.

Everything below is stated over mathematical naturals, integers, lists, finite
tuples and explicit state transitions using Lean 4 stdlib only, with zero
`sorry`, zero postulates, zero custom axioms and no Odin runtime imports.

The theorems establish the formal obligations of `odin/usage_storage/design.md` (S8):

1. Checked non-wrapping arithmetic, revision/length bounds, and safe cursor advance:
   - `checkedSucc` strictly increases without wrap and characterizes exhaustion (`x ≥ maxVal`).
   - `checkedAdd` (subtraction-before-addition) and `checkedMul` (division-before-multiplication)
     are sound and complete with respect to exact bounds.
   - `cursorAdvance` preserves `pos ≤ limit`, decreases remaining bytes by `n`, composes
     associatively, and characterizes exact end-of-buffer consumption.
   - `validEnvelopeLayout` characterizes exact header + payload + footer framing within
     `PREFS_MAX_BYTES` / `INDEX_MAX_BYTES` with zero trailing bytes.
2. Contiguous non-overlapping section directory partition:
   - `validPartition` implies exact payload conservation (`base + sumSpanLengths spans = endOff`)
     and pairwise disjointness (`spans[i].offset + spans[i].length ≤ spans[j].offset` for `i < j`)
     within `[base, endOff]`.
3. Storage state machine (`stepStore`):
   - Only `Missing` (ENOENT) allows default preferences; corrupt/newer/unsafe files are protected.
   - Protected preferences (`protectedBad`) are never overwritten by any operation or arbitrary
     finite operation trace (`savePrefs`, `clearIndex`, `installIndex`, `crashAndReopen`).
   - `clearIndex` removes only derived state, leaves preferences untouched, and succeeds even
     when preferences are protected/unreadable.
   - Pre-rename faults (`savePrefsPrecommitFault`, `failIndexStagePreRename`) roll back without
     altering committed disk bytes or revisions.
   - Post-rename sync failure (`Replaced_Unsynced`) keeps the newly visible generation on disk,
     never rolls memory back to the old revision, and freezes further writes until reopen.
   - Exact ticket/epoch/key/base-revision fencing for `installIndex`: stale tickets, stale
     epochs, canceled jobs, key/pricing mismatches, base mismatches, unsynced stages, and
     duplicate deliveries cannot install.
   - `crashAndReopen` cleans orphan stages without ever promoting an unrenamed stage.
   - Committed preference serials are strictly monotone and never wrap past `maxSerial`.
4. Startup precedence, directory label collision resolution, and checked projection queries:
   - `mergeField` satisfies `Defaults < valid stored < explicit CLI`.
   - `resolveLabels` preserves catalog keys and produces pairwise-distinct (`Nodup`) labels
     for any directory key list and explicit name mapping.
   - `queryProjection` rejects invalid half-open bounds, is additive across adjacent UTC day
     ranges and disjoint source masks, and conserves full cell sums.
5. Executable S8 boundary vectors ready for Odin differential checks.

Scope note: these proofs certify pure mathematical models and decision contracts in
Lean 4; they do not certify POSIX syscall atomicity, filesystem sync/power-loss
guarantees, allocator behavior, JSON decoding, or runtime latency.

Run with:
  `mise exec -- .raven/raven lean prove odin/usage_storage/proofs/Verified.lean`
-/

namespace UsageStorage

/-! ### 1. Checked Non-Wrapping Arithmetic, Bounds, and Safe Cursor Advance -/

def U64_MAX : Nat := 2 ^ 64 - 1
def HEADER_BYTES : Nat := 32
def FOOTER_BYTES : Nat := 32
def OVERHEAD_BYTES : Nat := HEADER_BYTES + FOOTER_BYTES
def PREFS_MAX_BYTES : Nat := 2 * 1024 * 1024
def INDEX_MAX_BYTES : Nat := 128 * 1024 * 1024
def MAX_SECTIONS : Nat := 128
def MAX_CANDIDATES : Nat := 65536

/-- Non-wrapping successor bounded by `maxVal`. -/
def checkedSucc (x maxVal : Nat) : Option Nat :=
  if x < maxVal then some (x + 1) else none

theorem checkedSucc_some_iff (x maxVal y : Nat) :
    checkedSucc x maxVal = some y ↔ x < maxVal ∧ y = x + 1 := by
  unfold checkedSucc
  split <;> simp_all <;> omega

theorem checkedSucc_none_iff (x maxVal : Nat) :
    checkedSucc x maxVal = none ↔ x ≥ maxVal := by
  unfold checkedSucc
  split <;> simp_all <;> omega

theorem checkedSucc_strict_and_bounded {x maxVal y : Nat}
    (h : checkedSucc x maxVal = some y) :
    x < y ∧ y ≤ maxVal ∧ 1 ≤ y := by
  rw [checkedSucc_some_iff] at h
  omega

/-- Subtraction-before-addition checked sum within `limit`. -/
def checkedAdd (a b limit : Nat) : Option Nat :=
  if b ≤ limit then
    if a ≤ limit - b then some (a + b) else none
  else none

theorem checkedAdd_some_iff (a b limit s : Nat) :
    checkedAdd a b limit = some s ↔ a + b = s ∧ s ≤ limit := by
  unfold checkedAdd
  split
  · split <;> simp_all <;> omega
  · simp_all; omega

theorem checkedAdd_comm (a b limit : Nat) :
    checkedAdd a b limit = checkedAdd b a limit := by
  unfold checkedAdd
  by_cases h : a + b ≤ limit
  · have h1 : b ≤ limit := by omega
    have h2 : a ≤ limit - b := by omega
    have h3 : a ≤ limit := by omega
    have h4 : b ≤ limit - a := by omega
    simp [h1, h2, h3, h4, Nat.add_comm]
  · by_cases h1 : b ≤ limit
    · have h2 : ¬ (a ≤ limit - b) := by omega
      by_cases h3 : a ≤ limit
      · have h4 : ¬ (b ≤ limit - a) := by omega
        simp [h1, h2, h3, h4]
      · simp [h1, h2, h3]
    · by_cases h3 : a ≤ limit
      · have h4 : ¬ (b ≤ limit - a) := by omega
        simp [h1, h3, h4]
      · simp [h1, h3]

/-- Division-before-multiplication checked product within `limit`. -/
def checkedMul (count width limit : Nat) : Option Nat :=
  if width = 0 then
    some 0
  else if count ≤ limit / width then
    some (count * width)
  else
    none

theorem checkedMul_some_iff (count width limit p : Nat) :
    checkedMul count width limit = some p ↔ count * width = p ∧ p ≤ limit := by
  unfold checkedMul
  by_cases hw : width = 0
  · subst hw
    simp only [↓reduceIte, Option.some.injEq, Nat.mul_zero]
    constructor
    · intro h; subst h; exact ⟨rfl, Nat.zero_le _⟩
    · rintro ⟨h, _⟩; exact h
  · have hwpos : 0 < width := Nat.pos_of_ne_zero hw
    simp only [hw, ↓reduceIte]
    by_cases hc : count ≤ limit / width
    · have hmul : count * width ≤ limit := by
        have h1 : count * width ≤ (limit / width) * width := Nat.mul_le_mul_right width hc
        have h2 : (limit / width) * width ≤ limit := by
          rw [Nat.mul_comm]
          exact Nat.mul_div_le limit width
        omega
      simp only [hc, ↓reduceIte, Option.some.injEq]
      constructor
      · intro h; subst h; exact ⟨rfl, hmul⟩
      · rintro ⟨h, _⟩; exact h
    · simp only [hc, ↓reduceIte, reduceCtorEq, false_iff, not_and]
      intro hpeq hp
      apply hc
      rw [Nat.le_div_iff_mul_le hwpos]
      omega

/-- Bounded binary reader cursor. -/
structure Cursor where
  pos   : Nat
  limit : Nat
  deriving DecidableEq, Repr

def Cursor.remaining (c : Cursor) : Nat :=
  c.limit - c.pos

/-- Safe cursor advance using subtraction before addition. -/
def cursorAdvance (c : Cursor) (n : Nat) : Option Cursor :=
  if c.pos ≤ c.limit then
    if n ≤ c.limit - c.pos then some { pos := c.pos + n, limit := c.limit } else none
  else none

theorem cursorAdvance_some_iff (c c' : Cursor) (n : Nat) :
    cursorAdvance c n = some c' ↔
      c.pos ≤ c.limit ∧ c.pos + n ≤ c.limit ∧ c' = { pos := c.pos + n, limit := c.limit } := by
  rcases c with ⟨pos, lim⟩
  unfold cursorAdvance
  dsimp only
  by_cases h1 : pos ≤ lim
  · by_cases h2 : n ≤ lim - pos
    · constructor
      · intro h
        simp only [h1, h2, ↓reduceIte, Option.some.injEq] at h
        exact ⟨h1, by omega, h.symm⟩
      · rintro ⟨_, _, rfl⟩
        simp only [h1, h2, ↓reduceIte]
    · constructor
      · intro h; simp only [h1, h2, ↓reduceIte, reduceCtorEq] at h
      · rintro ⟨_, hle, _⟩; omega
  · constructor
    · intro h; simp only [h1, ↓reduceIte, reduceCtorEq] at h
    · rintro ⟨hle, _, _⟩; exact absurd hle h1

theorem cursorAdvance_preserves_bound {c c' : Cursor} {n : Nat}
    (h : cursorAdvance c n = some c') :
    c'.pos = c.pos + n ∧ c'.limit = c.limit ∧ c'.pos ≤ c'.limit ∧
    c'.remaining = c.remaining - n := by
  rw [cursorAdvance_some_iff] at h
  rcases h with ⟨h1, h2, rfl⟩
  dsimp only [Cursor.remaining]
  omega

theorem cursorAdvance_exact_end {c c' : Cursor} {n : Nat}
    (h : cursorAdvance c n = some c') :
    c'.pos = c'.limit ↔ n = c.remaining := by
  rw [cursorAdvance_some_iff] at h
  rcases h with ⟨h1, h2, rfl⟩
  dsimp only [Cursor.remaining]
  constructor <;> intro he <;> omega

theorem cursorAdvance_compose (c : Cursor) (n1 n2 : Nat) :
    (cursorAdvance c n1 >>= fun c1 => cursorAdvance c1 n2) = cursorAdvance c (n1 + n2) := by
  rcases c with ⟨pos, lim⟩
  cases h1 : cursorAdvance { pos := pos, limit := lim } n1 with
  | none =>
    change none = cursorAdvance { pos := pos, limit := lim } (n1 + n2)
    cases h12 : cursorAdvance { pos := pos, limit := lim } (n1 + n2) with
    | none => rfl
    | some c2 =>
      rw [cursorAdvance_some_iff] at h12
      dsimp only at h12
      have hbad : cursorAdvance { pos := pos, limit := lim } n1 = some { pos := pos + n1, limit := lim } := by
        rw [cursorAdvance_some_iff]
        dsimp only
        exact ⟨by omega, by omega, rfl⟩
      rw [hbad] at h1
      contradiction
  | some c1 =>
    change cursorAdvance c1 n2 = cursorAdvance { pos := pos, limit := lim } (n1 + n2)
    rw [cursorAdvance_some_iff] at h1
    dsimp only at h1
    rcases h1 with ⟨hp, hle, rfl⟩
    unfold cursorAdvance
    dsimp only
    by_cases h2 : n2 ≤ lim - (pos + n1)
    · have h12 : n1 + n2 ≤ lim - pos := by omega
      simp only [hp, hle, h2, h12, ↓reduceIte, Nat.add_assoc]
    · have h12 : ¬ (n1 + n2 ≤ lim - pos) := by omega
      simp only [hp, hle, h2, h12, ↓reduceIte]

/-- Exact envelope framing check: header (32 B) + payload + SHA-256 footer (32 B)
    within `maxTotal`, with zero trailing bytes. -/
def validEnvelopeLayout (totalBytes payloadLen maxTotal : Nat) : Bool :=
  decide (totalBytes ≤ maxTotal ∧ OVERHEAD_BYTES ≤ totalBytes ∧ payloadLen = totalBytes - OVERHEAD_BYTES)

theorem validEnvelopeLayout_iff (totalBytes payloadLen maxTotal : Nat) :
    validEnvelopeLayout totalBytes payloadLen maxTotal = true ↔
      totalBytes = HEADER_BYTES + payloadLen + FOOTER_BYTES ∧ totalBytes ≤ maxTotal := by
  unfold validEnvelopeLayout OVERHEAD_BYTES HEADER_BYTES FOOTER_BYTES
  simp only [decide_eq_true_eq]
  omega

theorem validEnvelopeLayout_rejects_trailing (payloadLen extra maxTotal : Nat) (h : 0 < extra) :
    validEnvelopeLayout (HEADER_BYTES + payloadLen + FOOTER_BYTES + extra) payloadLen maxTotal = false := by
  cases hv : validEnvelopeLayout (HEADER_BYTES + payloadLen + FOOTER_BYTES + extra) payloadLen maxTotal with
  | false => rfl
  | true =>
    rw [validEnvelopeLayout_iff] at hv
    omega

/-! ### 2. Contiguous Non-Overlapping Section Directory Partition -/

structure SectionSpan where
  offset : Nat
  length : Nat
  deriving DecidableEq, Repr

def sumSpanLengths : List SectionSpan → Nat
  | [] => 0
  | s :: rest => s.length + sumSpanLengths rest

def validPartitionFrom (cur endOff : Nat) : List SectionSpan → Bool
  | [] => decide (cur = endOff)
  | s :: rest =>
    if s.offset = cur ∧ cur ≤ endOff ∧ s.length ≤ endOff - cur then
      validPartitionFrom (cur + s.length) endOff rest
    else
      false

def validPartition (base endOff : Nat) (spans : List SectionSpan) : Bool :=
  decide (base ≤ endOff) && validPartitionFrom base endOff spans

theorem validPartitionFrom_conserves (cur endOff : Nat) (spans : List SectionSpan)
    (h : validPartitionFrom cur endOff spans = true) :
    cur ≤ endOff ∧ cur + sumSpanLengths spans = endOff := by
  induction spans generalizing cur with
  | nil =>
    simp only [validPartitionFrom, decide_eq_true_eq, sumSpanLengths] at h ⊢
    omega
  | cons s rest ih =>
    unfold validPartitionFrom at h
    split at h
    · rename_i hc
      have hrest := ih (cur + s.length) h
      simp only [sumSpanLengths]
      omega
    · contradiction

theorem validPartition_conserves (base endOff : Nat) (spans : List SectionSpan)
    (h : validPartition base endOff spans = true) :
    base ≤ endOff ∧ base + sumSpanLengths spans = endOff := by
  unfold validPartition at h
  simp only [Bool.and_eq_true, decide_eq_true_eq] at h
  exact validPartitionFrom_conserves base endOff spans h.2

/-- Every element in a valid partition lies within `[cur, endOff]`. -/
theorem validPartitionFrom_elem_bounds (cur endOff : Nat) (spans : List SectionSpan)
    (h : validPartitionFrom cur endOff spans = true) :
    ∀ s ∈ spans, cur ≤ s.offset ∧ s.offset + s.length ≤ endOff := by
  induction spans generalizing cur with
  | nil => intro s hs; cases hs
  | cons x rest ih =>
    unfold validPartitionFrom at h
    split at h
    · rename_i hc
      intro s hs
      simp only [List.mem_cons] at hs
      rcases hs with rfl | hmem
      · omega
      · have hr := ih (cur + x.length) h s hmem
        omega
    · contradiction

/-- Any two distinct indices `i < j` in a valid partition are strictly non-overlapping
    (`spans[i].offset + spans[i].length ≤ spans[j].offset`). -/
theorem validPartitionFrom_pairwise_disjoint (cur endOff : Nat) (spans : List SectionSpan)
    (h : validPartitionFrom cur endOff spans = true) :
    ∀ (i j : Nat) (hi : i < spans.length) (hj : j < spans.length),
      i < j → spans[i].offset + spans[i].length ≤ spans[j].offset := by
  induction spans generalizing cur with
  | nil => intro i _ hi; cases hi
  | cons x rest ih =>
    unfold validPartitionFrom at h
    split at h
    · rename_i hc
      intro i j hi hj hij
      cases i with
      | zero =>
        cases j with
        | zero => omega
        | succ j' =>
          have hj' : j' < rest.length := by simp at hj; omega
          have hmem : rest[j'] ∈ rest := List.getElem_mem hj'
          have hbd := validPartitionFrom_elem_bounds (cur + x.length) endOff rest h rest[j'] hmem
          simp only [List.getElem_cons_zero, List.getElem_cons_succ]
          omega
      | succ i' =>
        cases j with
        | zero => omega
        | succ j' =>
          have hi' : i' < rest.length := by simp at hi; omega
          have hj' : j' < rest.length := by simp at hj; omega
          simp only [List.getElem_cons_succ]
          exact ih (cur + x.length) h i' j' hi' hj' (by omega)
    · contradiction

theorem validPartition_pairwise_disjoint (base endOff : Nat) (spans : List SectionSpan)
    (h : validPartition base endOff spans = true) :
    ∀ (i j : Nat) (hi : i < spans.length) (hj : j < spans.length),
      i < j → spans[i].offset + spans[i].length ≤ spans[j].offset := by
  unfold validPartition at h
  simp only [Bool.and_eq_true, decide_eq_true_eq] at h
  exact validPartitionFrom_pairwise_disjoint base endOff spans h.2

/-! ### 3. Storage State Machine: Protection, Atomicity, Fencing & Recovery (S8) -/

/-- On-disk state of the durable preferences envelope.
    Only `missing` (ENOENT) authorizes default preferences; `protectedBad` models
    corrupt, truncated, unsupported/newer version, or unsafe files whose bytes must
    be preserved intact. -/
inductive PrefsDisk where
  | missing
  | valid (serial : Nat) (digest : Nat)
  | protectedBad (tag : Nat)
  deriving DecidableEq, Repr

/-- On-disk state of the disposable derived index envelope. -/
inductive IndexDisk where
  | missing
  | valid (serial : Nat) (key : Nat) (digest : Nat)
  | corrupt
  deriving DecidableEq, Repr

def PrefsDisk.isProtected : PrefsDisk → Bool
  | .protectedBad _ => true
  | _ => false

/-- Only ENOENT (`missing`) authorizes first-launch default preferences. -/
def canLoadDefaults : PrefsDisk → Bool
  | .missing => true
  | .valid _ _ => false
  | .protectedBad _ => false

theorem only_missing_allows_defaults (d : PrefsDisk) :
    canLoadDefaults d = true ↔ d = .missing := by
  cases d <;> simp [canLoadDefaults]

/-- Expected revision carried by callers of `save_preferences`:
    `none` means absent (only valid when `prefsDisk = .missing`),
    `some (serial, digest)` means an exact match against `valid serial digest`. -/
abbrev PrefsRev := Option (Nat × Nat)

def indexDiskSerial : IndexDisk → Nat
  | .missing => 0
  | .valid s _ _ => s
  | .corrupt => 0

/-- Pure commit decision for `save_preferences`. -/
inductive PrefsSaveDecision where
  | unchanged
  | replace (nextSerial : Nat)
  | conflict
  | protectedErr
  | frozenErr
  | exhaustedErr
  | unlockedErr
  deriving DecidableEq, Repr

def decidePrefsSave (locked frozen : Bool) (disk : PrefsDisk) (expected : PrefsRev)
    (nextDigest maxSerial : Nat) : PrefsSaveDecision :=
  if !locked then .unlockedErr
  else if frozen then .frozenErr
  else
    match disk with
    | .protectedBad _ => .protectedErr
    | .missing =>
      match expected with
      | none =>
        match checkedSucc 0 maxSerial with
        | some s1 => .replace s1
        | none => .exhaustedErr
      | some _ => .conflict
    | .valid curSerial curDigest =>
      match expected with
      | some (expSerial, expDigest) =>
        if curSerial = expSerial ∧ curDigest = expDigest then
          if curDigest = nextDigest then
            .unchanged
          else
            match checkedSucc curSerial maxSerial with
            | some sn => .replace sn
            | none => .exhaustedErr
        else
          .conflict
      | none => .conflict

theorem decidePrefsSave_protected_never_replaces (locked frozen : Bool) (tag : Nat)
    (expected : PrefsRev) (nextDigest maxSerial : Nat) (ns : Nat) :
    decidePrefsSave locked frozen (.protectedBad tag) expected nextDigest maxSerial ≠ .replace ns := by
  unfold decidePrefsSave
  cases locked <;> cases frozen <;> simp

theorem decidePrefsSave_replace_from_missing {locked frozen : Bool} {d1 maxS ns : Nat}
    {exp : PrefsRev}
    (h : decidePrefsSave locked frozen .missing exp d1 maxS = .replace ns) :
    locked = true ∧ frozen = false ∧ exp = none ∧ ns = 1 ∧ ns ≤ maxS := by
  unfold decidePrefsSave at h
  cases locked with
  | false => simp at h
  | true =>
    cases frozen with
    | true => simp at h
    | false =>
      cases exp with
      | some _ => simp at h
      | none =>
        simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte] at h
        cases hs : checkedSucc 0 maxS with
        | none => simp [hs] at h
        | some y =>
          simp only [hs, PrefsSaveDecision.replace.injEq] at h
          subst h
          rw [checkedSucc_some_iff] at hs
          exact ⟨rfl, rfl, rfl, by omega, by omega⟩

theorem decidePrefsSave_replace_strictly_monotone {locked frozen : Bool} {s0 d0 d1 maxS ns : Nat}
    {exp : PrefsRev}
    (h : decidePrefsSave locked frozen (.valid s0 d0) exp d1 maxS = .replace ns) :
    locked = true ∧ frozen = false ∧ exp = some (s0, d0) ∧ d0 ≠ d1 ∧
    s0 < ns ∧ ns = s0 + 1 ∧ ns ≤ maxS := by
  unfold decidePrefsSave at h
  cases locked with
  | false => simp at h
  | true =>
    cases frozen with
    | true => simp at h
    | false =>
      cases exp with
      | none => simp at h
      | some p =>
        rcases p with ⟨es, ed⟩
        simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte] at h
        split at h
        · rename_i heq
          rcases heq with ⟨hes, hed⟩
          subst hes; subst hed
          split at h
          · simp at h
          · rename_i hne
            cases hs : checkedSucc s0 maxS with
            | none => simp [hs] at h
            | some y =>
              simp only [hs, PrefsSaveDecision.replace.injEq] at h
              subst h
              rw [checkedSucc_some_iff] at hs
              exact ⟨rfl, rfl, rfl, hne, by omega, by omega, by omega⟩
        · simp at h

/-- Staged derived index awaiting single-shot owner installation. -/
structure IndexStage where
  ticket     : Nat
  epoch      : Nat
  key        : Nat
  baseSerial : Nat
  digest     : Nat
  synced     : Bool
  deriving DecidableEq, Repr

/-- Pure install decision for `install(store, stage, live)`. -/
inductive InstallDecision where
  | install (nextSerial : Nat)
  | unlockedErr
  | frozenErr
  | noStage
  | notSynced
  | staleTicket
  | staleEpoch
  | keyMismatch
  | baseMismatch
  | exhaustedErr
  deriving DecidableEq, Repr

def decideIndexInstall (locked frozen : Bool) (liveTicket lastConsumed : Nat)
    (liveEpoch liveKey : Nat) (disk : IndexDisk) (st : Option IndexStage)
    (maxSerial : Nat) : InstallDecision :=
  if !locked then .unlockedErr
  else if frozen then .frozenErr
  else
    match st with
    | none => .noStage
    | some stage =>
      if !stage.synced then .notSynced
      else if !(liveTicket ≠ 0 ∧ stage.ticket = liveTicket ∧ lastConsumed < liveTicket) then .staleTicket
      else if stage.epoch ≠ liveEpoch then .staleEpoch
      else if stage.key ≠ liveKey then .keyMismatch
      else if stage.baseSerial ≠ indexDiskSerial disk then .baseMismatch
      else
        match checkedSucc (indexDiskSerial disk) maxSerial with
        | some sn => .install sn
        | none => .exhaustedErr

theorem decideIndexInstall_sound {locked frozen : Bool}
    {liveTicket lastConsumed liveEpoch liveKey maxSerial ns : Nat}
    {disk : IndexDisk} {st : Option IndexStage}
    (h : decideIndexInstall locked frozen liveTicket lastConsumed liveEpoch liveKey disk st maxSerial = .install ns) :
    ∃ stage, st = some stage ∧
      locked = true ∧ frozen = false ∧ stage.synced = true ∧
      liveTicket ≠ 0 ∧ stage.ticket = liveTicket ∧ lastConsumed < liveTicket ∧
      stage.epoch = liveEpoch ∧ stage.key = liveKey ∧
      stage.baseSerial = indexDiskSerial disk ∧
      indexDiskSerial disk < ns ∧ ns = indexDiskSerial disk + 1 ∧ ns ≤ maxSerial := by
  unfold decideIndexInstall at h
  cases locked with
  | false => simp at h
  | true =>
    cases frozen with
    | true => simp at h
    | false =>
      cases st with
      | none => simp at h
      | some stage =>
        simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte] at h
        cases hsync : stage.synced with
        | false => simp [hsync] at h
        | true =>
          simp only [hsync, Bool.not_true, Bool.false_eq_true, ↓reduceIte] at h
          split at h
          · simp at h
          · rename_i htk
            split at h
            · simp at h
            · rename_i hep
              split at h
              · simp at h
              · rename_i hkey
                split at h
                · simp at h
                · rename_i hbase
                  cases hs : checkedSucc (indexDiskSerial disk) maxSerial with
                  | none => simp [hs] at h
                  | some y =>
                    simp only [hs, InstallDecision.install.injEq] at h
                    subst h
                    rw [checkedSucc_some_iff] at hs
                    have htk' : liveTicket ≠ 0 ∧ stage.ticket = liveTicket ∧ lastConsumed < liveTicket := by
                      simpa using htk
                    have hep' : stage.epoch = liveEpoch := by simpa using hep
                    have hkey' : stage.key = liveKey := by simpa using hkey
                    have hbase' : stage.baseSerial = indexDiskSerial disk := by simpa using hbase
                    exact ⟨stage, rfl, rfl, rfl, hsync, htk'.1, htk'.2.1, htk'.2.2,
                           hep', hkey', hbase', by omega, by omega, by omega⟩

/-- Commit result exposed by storage transitions. -/
inductive CommitResult where
  | noop
  | unchanged
  | replaced
  | replacedUnsynced
  | cleared
  | clearedUnsynced
  | rejected
  | precommitFault
  deriving DecidableEq, Repr

/-- Complete abstract storage state mirroring `design.md` S8. -/
structure StoreState where
  locked            : Bool
  prefsDisk         : PrefsDisk
  prefsKnownRev     : PrefsRev
  prefsLoaded       : Bool
  prefsWritesFrozen : Bool
  indexDisk         : IndexDisk
  indexWritesFrozen : Bool
  settingsEpoch     : Nat
  liveTicket        : Nat
  lastConsumed      : Nat
  liveKey           : Nat
  stage             : Option IndexStage
  orphanStages      : Nat
  maxSerial         : Nat
  deriving DecidableEq, Repr

def initStore (prefsDisk : PrefsDisk) (indexDisk : IndexDisk) (maxSerial : Nat := U64_MAX) : StoreState :=
  { locked            := false
    prefsDisk         := prefsDisk
    prefsKnownRev     := none
    prefsLoaded       := false
    prefsWritesFrozen := false
    indexDisk         := indexDisk
    indexWritesFrozen := false
    settingsEpoch     := 1
    liveTicket        := 0
    lastConsumed      := 0
    liveKey           := 1
    stage             := none
    orphanStages      := 0
    maxSerial         := maxSerial }

/-- Operations on the storage state machine, including pre-rename faults,
    post-rename directory-sync failures (`Replaced_Unsynced`), epoch edits,
    cancellations, clears, and crash/reopen recovery. -/
inductive StoreOp where
  | acquireLock
  | releaseLock
  | loadPrefs
  | savePrefsPrecommitFault (expected : PrefsRev) (nextDigest : Nat)
  | savePrefsCommit (expected : PrefsRev) (nextDigest : Nat) (dirSyncOk : Bool)
  | clearIndex (dirSyncOk : Bool)
  | beginJob (key : Nat)
  | advanceEpoch (newKey : Nat)
  | cancelJob
  | stageIndex (ticket epoch key digest : Nat) (synced : Bool)
  | failIndexStagePreRename
  | installIndex (dirSyncOk : Bool)
  | discardStage
  | crashAndReopen
  deriving DecidableEq, Repr

def stepStore (s : StoreState) (op : StoreOp) : StoreState × CommitResult :=
  match op with
  | .acquireLock =>
    if s.locked then (s, .rejected)
    else ({ s with locked := true, orphanStages := 0 }, .noop)

  | .releaseLock =>
    if !s.locked then (s, .rejected)
    else ({ s with locked := false, stage := none }, .noop)

  | .loadPrefs =>
    if !s.locked then (s, .rejected)
    else
      match s.prefsDisk with
      | .missing =>
        ({ s with prefsKnownRev := none, prefsLoaded := true }, .noop)
      | .valid ser dig =>
        ({ s with prefsKnownRev := some (ser, dig), prefsLoaded := true }, .noop)
      | .protectedBad _ =>
        -- Protected unreadable/newer file: leave disk untouched, reject load.
        ({ s with prefsLoaded := false }, .rejected)

  | .savePrefsPrecommitFault expected nextDigest =>
    -- Any fault before atomic rename leaves committed disk & memory revision unchanged;
    -- an orphaned temporary stage may exist until cleanup/reopen.
    match decidePrefsSave s.locked s.prefsWritesFrozen s.prefsDisk expected nextDigest s.maxSerial with
    | .replace _ => ({ s with orphanStages := s.orphanStages + 1 }, .precommitFault)
    | .unchanged => (s, .unchanged)
    | _ => (s, .rejected)

  | .savePrefsCommit expected nextDigest dirSyncOk =>
    match decidePrefsSave s.locked s.prefsWritesFrozen s.prefsDisk expected nextDigest s.maxSerial with
    | .unchanged => (s, .unchanged)
    | .replace ns =>
      let nextDisk := PrefsDisk.valid ns nextDigest
      let nextRev : PrefsRev := some (ns, nextDigest)
      if dirSyncOk then
        ({ s with prefsDisk := nextDisk, prefsKnownRev := nextRev, prefsLoaded := true }, .replaced)
      else
        -- Post-rename dir-sync failure: new bytes ARE visible, never roll back memory,
        -- block further writes until reopen.
        ({ s with
           prefsDisk := nextDisk
           prefsKnownRev := nextRev
           prefsLoaded := true
           prefsWritesFrozen := true }, .replacedUnsynced)
    | _ => (s, .rejected)

  | .clearIndex dirSyncOk =>
    if !s.locked || s.indexWritesFrozen then (s, .rejected)
    else if dirSyncOk then
      ({ s with indexDisk := .missing, stage := none, orphanStages := 0 }, .cleared)
    else
      ({ s with indexDisk := .missing, stage := none, orphanStages := 0, indexWritesFrozen := true },
       .clearedUnsynced)

  | .beginJob key =>
    if !s.locked then (s, .rejected)
    else
      match checkedSucc s.liveTicket s.maxSerial with
      | some tk => ({ s with liveTicket := tk, liveKey := key }, .noop)
      | none => (s, .rejected)

  | .advanceEpoch newKey =>
    if !s.locked then (s, .rejected)
    else
      match checkedSucc s.settingsEpoch s.maxSerial with
      | some ep => ({ s with settingsEpoch := ep, liveKey := newKey }, .noop)
      | none => (s, .rejected)

  | .cancelJob =>
    if !s.locked then (s, .rejected)
    else ({ s with liveTicket := 0 }, .noop)

  | .stageIndex ticket epoch key digest synced =>
    if !s.locked then (s, .rejected)
    else
      let st : IndexStage := {
        ticket     := ticket
        epoch      := epoch
        key        := key
        baseSerial := indexDiskSerial s.indexDisk
        digest     := digest
        synced     := synced
      }
      ({ s with stage := some st }, .noop)

  | .failIndexStagePreRename =>
    -- Pre-rename fault discards only the owned stage; committed indexDisk unchanged.
    if !s.locked then (s, .rejected)
    else ({ s with stage := none, orphanStages := s.orphanStages + 1 }, .precommitFault)

  | .installIndex dirSyncOk =>
    match decideIndexInstall s.locked s.indexWritesFrozen s.liveTicket s.lastConsumed
            s.settingsEpoch s.liveKey s.indexDisk s.stage s.maxSerial with
    | .install ns =>
      match s.stage with
      | none => (s, .rejected)
      | some st =>
        let nextDisk := IndexDisk.valid ns st.key st.digest
        if dirSyncOk then
          ({ s with
             indexDisk := nextDisk
             lastConsumed := s.liveTicket
             stage := none }, .replaced)
        else
          ({ s with
             indexDisk := nextDisk
             lastConsumed := s.liveTicket
             stage := none
             indexWritesFrozen := true }, .replacedUnsynced)
    | _ =>
      -- Stale / invalid / duplicate stage is discarded without touching indexDisk.
      ({ s with stage := none }, .rejected)

  | .discardStage =>
    ({ s with stage := none }, .noop)

  | .crashAndReopen =>
    -- Crash drops in-memory lock/frozen/tickets and discards all unrenamed stages;
    -- reopen never promotes an orphan stage into prefsDisk or indexDisk.
    ({ s with
       locked := false
       prefsKnownRev := none
       prefsLoaded := false
       prefsWritesFrozen := false
       indexWritesFrozen := false
       settingsEpoch := 1
       liveTicket := 0
       lastConsumed := 0
       stage := none
       orphanStages := 0 }, .noop)

def runStoreTrace (s : StoreState) : List StoreOp → StoreState
  | [] => s
  | op :: rest => runStoreTrace (stepStore s op).1 rest

/-- Protected preferences (corrupt, newer version, unsafe) can NEVER be overwritten
    by any single storage operation. -/
theorem protected_prefs_preserved_step (s : StoreState) (tag : Nat) (op : StoreOp)
    (hp : s.prefsDisk = .protectedBad tag) :
    (stepStore s op).1.prefsDisk = .protectedBad tag := by
  cases op with
  | acquireLock => simp [stepStore]; split <;> exact hp
  | releaseLock => simp [stepStore]; split <;> exact hp
  | loadPrefs =>
    simp only [stepStore]
    split
    · exact hp
    · rw [hp]
  | savePrefsPrecommitFault expected nextDigest =>
    simp only [stepStore, hp, decidePrefsSave]
    cases s.locked <;> cases s.prefsWritesFrozen <;> simp [hp]
  | savePrefsCommit expected nextDigest dirSyncOk =>
    simp only [stepStore, hp, decidePrefsSave]
    cases s.locked <;> cases s.prefsWritesFrozen <;> simp [hp]
  | clearIndex dirSyncOk =>
    simp only [stepStore]
    split
    · exact hp
    · split <;> exact hp
  | beginJob key =>
    simp only [stepStore]
    split
    · exact hp
    · cases checkedSucc s.liveTicket s.maxSerial <;> exact hp
  | advanceEpoch newKey =>
    simp only [stepStore]
    split
    · exact hp
    · cases checkedSucc s.settingsEpoch s.maxSerial <;> exact hp
  | cancelJob =>
    simp only [stepStore]
    split <;> exact hp
  | stageIndex ticket epoch key digest synced =>
    simp only [stepStore]
    split <;> exact hp
  | failIndexStagePreRename =>
    simp only [stepStore]
    split <;> exact hp
  | installIndex dirSyncOk =>
    simp only [stepStore]
    cases decideIndexInstall s.locked s.indexWritesFrozen s.liveTicket s.lastConsumed
            s.settingsEpoch s.liveKey s.indexDisk s.stage s.maxSerial with
    | install ns =>
      cases s.stage with
      | none => exact hp
      | some st => cases dirSyncOk <;> exact hp
    | _ => exact hp
  | discardStage => exact hp
  | crashAndReopen => exact hp

/-- Protected preferences can NEVER be overwritten across any arbitrary finite trace
    of storage operations (including saves, clears, installs, and crash/reopen). -/
theorem protected_prefs_preserved_trace (s : StoreState) (tag : Nat) (ops : List StoreOp)
    (hp : s.prefsDisk = .protectedBad tag) :
    (runStoreTrace s ops).prefsDisk = .protectedBad tag := by
  induction ops generalizing s with
  | nil => exact hp
  | cons op rest ih =>
    exact ih (stepStore s op).1 (protected_prefs_preserved_step s tag op hp)

/-- Clearing derived cache NEVER touches durable preferences bytes, known revision,
    or preferences write-freeze state, and succeeds even when preferences are protected. -/
theorem clear_index_independent_of_prefs (s : StoreState) (dirSyncOk : Bool) :
    let (s', res) := stepStore s (.clearIndex dirSyncOk)
    s'.prefsDisk = s.prefsDisk ∧
    s'.prefsKnownRev = s.prefsKnownRev ∧
    s'.prefsLoaded = s.prefsLoaded ∧
    s'.prefsWritesFrozen = s.prefsWritesFrozen ∧
    (s.locked = true ∧ s.indexWritesFrozen = false →
      s'.indexDisk = .missing ∧ s'.stage = none ∧ s'.orphanStages = 0 ∧
      (dirSyncOk = true → res = .cleared ∧ s'.indexWritesFrozen = false) ∧
      (dirSyncOk = false → res = .clearedUnsynced ∧ s'.indexWritesFrozen = true)) := by
  unfold stepStore
  cases hl : s.locked <;> cases hf : s.indexWritesFrozen <;> cases dirSyncOk <;> simp

/-- Pre-rename faults on preferences or derived index NEVER alter committed disk state
    or known revisions. -/
theorem precommit_fault_preserves_committed (s : StoreState) (exp : PrefsRev) (dig : Nat) :
    let s1 := (stepStore s (.savePrefsPrecommitFault exp dig)).1
    let s2 := (stepStore s .failIndexStagePreRename).1
    s1.prefsDisk = s.prefsDisk ∧ s1.prefsKnownRev = s.prefsKnownRev ∧ s1.indexDisk = s.indexDisk ∧
    s2.prefsDisk = s.prefsDisk ∧ s2.prefsKnownRev = s.prefsKnownRev ∧ s2.indexDisk = s.indexDisk := by
  dsimp only [stepStore]
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩
  · cases decidePrefsSave s.locked s.prefsWritesFrozen s.prefsDisk exp dig s.maxSerial <;> rfl
  · cases decidePrefsSave s.locked s.prefsWritesFrozen s.prefsDisk exp dig s.maxSerial <;> rfl
  · cases decidePrefsSave s.locked s.prefsWritesFrozen s.prefsDisk exp dig s.maxSerial <;> rfl
  · cases s.locked <;> rfl
  · cases s.locked <;> rfl
  · cases s.locked <;> rfl

/-- Post-rename directory sync failure on preferences (`Replaced_Unsynced`) exposes the
    new visible generation, never rolls memory back to the old revision, and blocks
    further preferences writes until reopen. -/
theorem postcommit_prefs_unsynced_visible_and_frozen (s : StoreState) (exp : PrefsRev)
    (nextDigest ns : Nat)
    (hd : decidePrefsSave s.locked s.prefsWritesFrozen s.prefsDisk exp nextDigest s.maxSerial = .replace ns) :
    let step1 := stepStore s (.savePrefsCommit exp nextDigest false)
    step1.2 = .replacedUnsynced ∧
    step1.1.prefsDisk = .valid ns nextDigest ∧
    step1.1.prefsKnownRev = some (ns, nextDigest) ∧
    step1.1.prefsWritesFrozen = true ∧
    ∀ exp2 dig2,
      decidePrefsSave step1.1.locked step1.1.prefsWritesFrozen step1.1.prefsDisk exp2 dig2 step1.1.maxSerial ≠ .replace (ns + 1) ∧
      (stepStore step1.1 (.savePrefsCommit exp2 dig2 true)).1.prefsDisk = .valid ns nextDigest := by
  have h1 : stepStore s (.savePrefsCommit exp nextDigest false) =
      ({ s with
         prefsDisk := .valid ns nextDigest
         prefsKnownRev := some (ns, nextDigest)
         prefsLoaded := true
         prefsWritesFrozen := true }, .replacedUnsynced) := by
    simp [stepStore, hd]
  dsimp only
  rw [h1]
  refine ⟨rfl, rfl, rfl, rfl, fun exp2 dig2 => ?_⟩
  have hfrz : decidePrefsSave s.locked true (.valid ns nextDigest) exp2 dig2 s.maxSerial =
      if !s.locked then .unlockedErr else .frozenErr := by
    unfold decidePrefsSave
    cases s.locked <;> rfl
  constructor
  · rw [hfrz]; cases s.locked <;> simp
  · dsimp only [stepStore]
    rw [hfrz]
    cases s.locked <;> rfl

/-- Post-rename directory sync failure on derived index (`Replaced_Unsynced`) keeps the
    new visible index generation and blocks further index writes until reopen. -/
theorem postcommit_index_unsynced_visible_and_frozen (s : StoreState) (st : IndexStage) (ns : Nat)
    (hs : s.stage = some st)
    (hd : decideIndexInstall s.locked s.indexWritesFrozen s.liveTicket s.lastConsumed
            s.settingsEpoch s.liveKey s.indexDisk s.stage s.maxSerial = .install ns) :
    let step1 := stepStore s (.installIndex false)
    step1.2 = .replacedUnsynced ∧
    step1.1.indexDisk = .valid ns st.key st.digest ∧
    step1.1.lastConsumed = s.liveTicket ∧
    step1.1.indexWritesFrozen = true ∧
    step1.1.stage = none := by
  have h1 : stepStore s (.installIndex false) =
      ({ s with
         indexDisk := .valid ns st.key st.digest
         lastConsumed := s.liveTicket
         stage := none
         indexWritesFrozen := true }, .replacedUnsynced) := by
    unfold stepStore
    rw [hd, hs]
    rfl
  dsimp only
  rw [h1]
  exact ⟨rfl, rfl, rfl, rfl, rfl⟩

/-- Exact ticket, epoch, key, base-revision, and single-consumption fencing for index install:
    any successful install proves exact match and strictly advances `lastConsumed`, so an
    immediate duplicate delivery of the same ticket is rejected without mutating `indexDisk`. -/
theorem index_install_exact_and_one_shot (s : StoreState) (dirSyncOk : Bool)
    (hres : (stepStore s (.installIndex dirSyncOk)).2 = .replaced ∨
            (stepStore s (.installIndex dirSyncOk)).2 = .replacedUnsynced) :
    ∃ st ns, s.stage = some st ∧
      s.locked = true ∧ s.indexWritesFrozen = false ∧ st.synced = true ∧
      s.liveTicket ≠ 0 ∧ st.ticket = s.liveTicket ∧ s.lastConsumed < s.liveTicket ∧
      st.epoch = s.settingsEpoch ∧ st.key = s.liveKey ∧
      st.baseSerial = indexDiskSerial s.indexDisk ∧
      (stepStore s (.installIndex dirSyncOk)).1.indexDisk = .valid ns st.key st.digest ∧
      (stepStore s (.installIndex dirSyncOk)).1.lastConsumed = s.liveTicket ∧
      ∀ dig2 sync2,
        let s1 := (stepStore s (.installIndex dirSyncOk)).1
        let s2 := (stepStore s1 (.stageIndex s.liveTicket s.settingsEpoch s.liveKey dig2 true)).1
        (stepStore s2 (.installIndex sync2)).2 = .rejected ∧
        (stepStore s2 (.installIndex sync2)).1.indexDisk = s1.indexDisk := by
  cases hd : decideIndexInstall s.locked s.indexWritesFrozen s.liveTicket s.lastConsumed
               s.settingsEpoch s.liveKey s.indexDisk s.stage s.maxSerial with
  | install ns =>
    have hsound := decideIndexInstall_sound hd
    rcases hsound with ⟨st, hst, hlock, hfrz, hsync, htk0, htkeq, hlt, hep, hkey, hbase, _, _, _⟩
    have hstep : stepStore s (.installIndex dirSyncOk) =
        if dirSyncOk then
          ({ s with indexDisk := .valid ns st.key st.digest, lastConsumed := s.liveTicket, stage := none },
           .replaced)
        else
          ({ s with indexDisk := .valid ns st.key st.digest, lastConsumed := s.liveTicket, stage := none,
                    indexWritesFrozen := true },
           .replacedUnsynced) := by
      unfold stepStore
      rw [hd, hst]
    refine ⟨st, ns, hst, hlock, hfrz, hsync, htk0, htkeq, hlt, hep, hkey, hbase, ?_, ?_, ?_⟩
    · rw [hstep]; cases dirSyncOk <;> rfl
    · rw [hstep]; cases dirSyncOk <;> rfl
    · intro dig2 sync2
      dsimp only
      rw [hstep]
      cases dirSyncOk
      · simp only [Bool.false_eq_true, ↓reduceIte]
        have hs2 : (stepStore
            { s with indexDisk := .valid ns st.key st.digest, lastConsumed := s.liveTicket,
                     stage := none, indexWritesFrozen := true }
            (.stageIndex s.liveTicket s.settingsEpoch s.liveKey dig2 true)).1 =
            { s with indexDisk := .valid ns st.key st.digest, lastConsumed := s.liveTicket,
                     indexWritesFrozen := true,
                     stage := some { ticket := s.liveTicket, epoch := s.settingsEpoch,
                                     key := s.liveKey, baseSerial := ns, digest := dig2, synced := true } } := by
          simp [stepStore, hlock, indexDiskSerial]
        rw [hs2]
        have hd2 : decideIndexInstall s.locked true s.liveTicket s.liveTicket s.settingsEpoch s.liveKey
            (.valid ns st.key st.digest)
            (some { ticket := s.liveTicket, epoch := s.settingsEpoch, key := s.liveKey,
                    baseSerial := ns, digest := dig2, synced := true })
            s.maxSerial = .frozenErr := by
          unfold decideIndexInstall; simp [hlock]
        simp [stepStore, hd2]
      · simp only [↓reduceIte]
        have hs2 : (stepStore
            { s with indexDisk := .valid ns st.key st.digest, lastConsumed := s.liveTicket, stage := none }
            (.stageIndex s.liveTicket s.settingsEpoch s.liveKey dig2 true)).1 =
            { s with indexDisk := .valid ns st.key st.digest, lastConsumed := s.liveTicket,
                     stage := some { ticket := s.liveTicket, epoch := s.settingsEpoch,
                                     key := s.liveKey, baseSerial := ns, digest := dig2, synced := true } } := by
          simp [stepStore, hlock, indexDiskSerial]
        rw [hs2]
        have hd2 : decideIndexInstall s.locked s.indexWritesFrozen s.liveTicket s.liveTicket s.settingsEpoch s.liveKey
            (.valid ns st.key st.digest)
            (some { ticket := s.liveTicket, epoch := s.settingsEpoch, key := s.liveKey,
                    baseSerial := ns, digest := dig2, synced := true })
            s.maxSerial = .staleTicket := by
          unfold decideIndexInstall; simp [hlock, hfrz]
        simp [stepStore, hd2]
  | unlockedErr | frozenErr | noStage | notSynced | staleTicket | staleEpoch | keyMismatch | baseMismatch | exhaustedErr =>
    simp [stepStore, hd] at hres

/-- A stale epoch (e.g., after `advanceEpoch`) can never install. -/
theorem stale_epoch_cannot_install (s : StoreState) (st : IndexStage) (dirSyncOk : Bool)
    (hs : s.stage = some st) (hne : st.epoch ≠ s.settingsEpoch) :
    let r := stepStore s (.installIndex dirSyncOk)
    r.2 = .rejected ∧ r.1.indexDisk = s.indexDisk ∧ r.1.stage = none := by
  have hd : ∀ ns, decideIndexInstall s.locked s.indexWritesFrozen s.liveTicket s.lastConsumed
      s.settingsEpoch s.liveKey s.indexDisk s.stage s.maxSerial ≠ .install ns := by
    intro ns h
    have hsound := decideIndexInstall_sound h
    rcases hsound with ⟨st', hst', _, _, _, _, _, _, hep, _, _, _, _, _⟩
    rw [hs] at hst'
    injection hst' with heq
    subst heq
    exact hne hep
  cases hdec : decideIndexInstall s.locked s.indexWritesFrozen s.liveTicket s.lastConsumed
      s.settingsEpoch s.liveKey s.indexDisk s.stage s.maxSerial with
  | install ns => exact absurd hdec (hd ns)
  | _ => simp [stepStore, hdec]

/-- A canceled job (`liveTicket = 0`) can never install. -/
theorem canceled_job_cannot_install (s : StoreState) (dirSyncOk : Bool)
    (hl : s.locked = true) :
    let s1 := (stepStore s .cancelJob).1
    let r := stepStore s1 (.installIndex dirSyncOk)
    r.2 = .rejected ∧ r.1.indexDisk = s.indexDisk := by
  have hs1 : (stepStore s .cancelJob).1 = { s with liveTicket := 0 } := by
    simp [stepStore, hl]
  dsimp only
  rw [hs1]
  have hd : ∀ ns, decideIndexInstall s.locked s.indexWritesFrozen 0 s.lastConsumed
      s.settingsEpoch s.liveKey s.indexDisk s.stage s.maxSerial ≠ .install ns := by
    intro ns h
    have hsound := decideIndexInstall_sound h
    rcases hsound with ⟨_, _, _, _, _, htk0, _⟩
    exact htk0 rfl
  cases hdec : decideIndexInstall s.locked s.indexWritesFrozen 0 s.lastConsumed
      s.settingsEpoch s.liveKey s.indexDisk s.stage s.maxSerial with
  | install ns => exact absurd hdec (hd ns)
  | _ => simp [stepStore, hdec]

/-- A mismatched generation key (pricing, schema, parser, or selection mismatch) can never install. -/
theorem key_mismatch_cannot_install (s : StoreState) (st : IndexStage) (dirSyncOk : Bool)
    (hs : s.stage = some st) (hne : st.key ≠ s.liveKey) :
    let r := stepStore s (.installIndex dirSyncOk)
    r.2 = .rejected ∧ r.1.indexDisk = s.indexDisk ∧ r.1.stage = none := by
  have hd : ∀ ns, decideIndexInstall s.locked s.indexWritesFrozen s.liveTicket s.lastConsumed
      s.settingsEpoch s.liveKey s.indexDisk s.stage s.maxSerial ≠ .install ns := by
    intro ns h
    have hsound := decideIndexInstall_sound h
    rcases hsound with ⟨st', hst', _, _, _, _, _, _, _, hkey, _, _, _, _⟩
    rw [hs] at hst'
    injection hst' with heq
    subst heq
    exact hne hkey
  cases hdec : decideIndexInstall s.locked s.indexWritesFrozen s.liveTicket s.lastConsumed
      s.settingsEpoch s.liveKey s.indexDisk s.stage s.maxSerial with
  | install ns => exact absurd hdec (hd ns)
  | _ => simp [stepStore, hdec]

/-- Crash and reopen clears all in-flight and orphan stages and lifts write freezes
    without ever promoting an unrenamed stage into `prefsDisk` or `indexDisk`. -/
theorem crash_and_reopen_never_promotes_orphans (s : StoreState) :
    let s' := (stepStore s .crashAndReopen).1
    s'.prefsDisk = s.prefsDisk ∧
    s'.indexDisk = s.indexDisk ∧
    s'.stage = none ∧
    s'.orphanStages = 0 ∧
    s'.locked = false ∧
    s'.prefsWritesFrozen = false ∧
    s'.indexWritesFrozen = false := by
  simp [stepStore]

/-- Monotonicity and non-wrapping bound for committed preference serials. -/
def prefsSerialOf : PrefsDisk → Nat
  | .missing => 0
  | .valid ser _ => ser
  | .protectedBad _ => 0

theorem prefs_serial_monotone_and_bounded_step (s : StoreState) (op : StoreOp)
    (hnp : s.prefsDisk.isProtected = false)
    (hb : prefsSerialOf s.prefsDisk ≤ s.maxSerial) :
    (stepStore s op).1.prefsDisk.isProtected = false ∧
    prefsSerialOf s.prefsDisk ≤ prefsSerialOf (stepStore s op).1.prefsDisk ∧
    prefsSerialOf (stepStore s op).1.prefsDisk ≤ (stepStore s op).1.maxSerial := by
  cases op with
  | acquireLock => simp [stepStore]; split <;> exact ⟨hnp, Nat.le_refl _, hb⟩
  | releaseLock => simp [stepStore]; split <;> exact ⟨hnp, Nat.le_refl _, hb⟩
  | loadPrefs =>
    simp only [stepStore]
    split
    · exact ⟨hnp, Nat.le_refl _, hb⟩
    · cases hp : s.prefsDisk with
      | missing => rw [hp] at hnp hb; exact ⟨hnp, Nat.le_refl _, hb⟩
      | valid ser dig => rw [hp] at hnp hb; exact ⟨hnp, Nat.le_refl _, hb⟩
      | protectedBad tag => simp [hp, PrefsDisk.isProtected] at hnp
  | savePrefsPrecommitFault expected nextDigest =>
    simp only [stepStore]
    cases decidePrefsSave s.locked s.prefsWritesFrozen s.prefsDisk expected nextDigest s.maxSerial <;>
      exact ⟨hnp, Nat.le_refl _, hb⟩
  | savePrefsCommit expected nextDigest dirSyncOk =>
    simp only [stepStore]
    cases hd : decidePrefsSave s.locked s.prefsWritesFrozen s.prefsDisk expected nextDigest s.maxSerial with
    | replace ns =>
      cases hp : s.prefsDisk with
      | protectedBad tag => simp [hp, PrefsDisk.isProtected] at hnp
      | missing =>
        rw [hp] at hd
        have hm := decidePrefsSave_replace_from_missing hd
        cases dirSyncOk <;> simp [PrefsDisk.isProtected, prefsSerialOf] <;> omega
      | valid ser dig =>
        rw [hp] at hd
        have hm := decidePrefsSave_replace_strictly_monotone hd
        cases dirSyncOk <;> simp [PrefsDisk.isProtected, prefsSerialOf] <;> omega
    | _ => exact ⟨hnp, Nat.le_refl _, hb⟩
  | clearIndex dirSyncOk =>
    simp only [stepStore]
    split
    · exact ⟨hnp, Nat.le_refl _, hb⟩
    · split <;> exact ⟨hnp, Nat.le_refl _, hb⟩
  | beginJob key =>
    simp only [stepStore]
    split
    · exact ⟨hnp, Nat.le_refl _, hb⟩
    · cases checkedSucc s.liveTicket s.maxSerial <;> exact ⟨hnp, Nat.le_refl _, hb⟩
  | advanceEpoch newKey =>
    simp only [stepStore]
    split
    · exact ⟨hnp, Nat.le_refl _, hb⟩
    · cases checkedSucc s.settingsEpoch s.maxSerial <;> exact ⟨hnp, Nat.le_refl _, hb⟩
  | cancelJob => simp [stepStore]; split <;> exact ⟨hnp, Nat.le_refl _, hb⟩
  | stageIndex _ _ _ _ _ => simp [stepStore]; split <;> exact ⟨hnp, Nat.le_refl _, hb⟩
  | failIndexStagePreRename => simp [stepStore]; split <;> exact ⟨hnp, Nat.le_refl _, hb⟩
  | installIndex dirSyncOk =>
    simp only [stepStore]
    cases decideIndexInstall s.locked s.indexWritesFrozen s.liveTicket s.lastConsumed
            s.settingsEpoch s.liveKey s.indexDisk s.stage s.maxSerial with
    | install ns =>
      cases s.stage with
      | none => exact ⟨hnp, Nat.le_refl _, hb⟩
      | some st => cases dirSyncOk <;> exact ⟨hnp, Nat.le_refl _, hb⟩
    | _ => exact ⟨hnp, Nat.le_refl _, hb⟩
  | discardStage => exact ⟨hnp, Nat.le_refl _, hb⟩
  | crashAndReopen => exact ⟨hnp, Nat.le_refl _, hb⟩

/-- Committed preference serials remain non-decreasing and bounded by `maxSerial` across
    arbitrary finite traces starting from any non-protected state. -/
theorem prefs_serial_monotone_and_bounded_trace (s : StoreState) (ops : List StoreOp)
    (hnp : s.prefsDisk.isProtected = false)
    (hb : prefsSerialOf s.prefsDisk ≤ s.maxSerial) :
    (runStoreTrace s ops).prefsDisk.isProtected = false ∧
    prefsSerialOf s.prefsDisk ≤ prefsSerialOf (runStoreTrace s ops).prefsDisk ∧
    prefsSerialOf (runStoreTrace s ops).prefsDisk ≤ (runStoreTrace s ops).maxSerial := by
  induction ops generalizing s with
  | nil => exact ⟨hnp, Nat.le_refl _, hb⟩
  | cons op rest ih =>
    have hstep := prefs_serial_monotone_and_bounded_step s op hnp hb
    have hrec := ih (stepStore s op).1 hstep.1 hstep.2.2
    exact ⟨hrec.1, Nat.le_trans hstep.2.1 hrec.2.1, hrec.2.2⟩

/-! ### 4. Startup Precedence, Directory Label Uniqueness & Checked Projection Query -/

/-- Startup option precedence: `Defaults < valid stored fields < explicit CLI fields`. -/
def mergeField {α : Type} (defaultVal : α) (stored : Option α) (cli : Option α) : α :=
  match cli with
  | some v => v
  | none =>
    match stored with
    | some v => v
    | none => defaultVal

theorem mergeField_cli_wins {α : Type} (d : α) (st : Option α) (c : α) :
    mergeField d st (some c) = c := rfl

theorem mergeField_stored_overrides_default {α : Type} (d s : α) :
    mergeField d (some s) none = s := rfl

theorem mergeField_default_fallback {α : Type} (d : α) :
    mergeField d none none = d := rfl

/-- Self-contained structurally recursive base-10 natural encoder for deterministic
    collision suffixes (kernel-reducible for `decide`). -/
def natDigitsRevAux : Nat → Nat → List Nat
  | 0, n => [n]
  | fuel + 1, n =>
    if n < 10 then [n]
    else (n % 10) :: natDigitsRevAux fuel (n / 10)

def natDigitsRev (n : Nat) : List Nat :=
  natDigitsRevAux n n

private theorem natDigitsRevAux_eq_of_ge : ∀ fuel1 fuel2 n, n ≤ fuel1 → n ≤ fuel2 →
    natDigitsRevAux fuel1 n = natDigitsRevAux fuel2 n := by
  intro fuel1
  induction fuel1 with
  | zero =>
    intro fuel2 n h1 _
    have hn : n = 0 := by omega
    subst hn
    cases fuel2 <;> simp [natDigitsRevAux]
  | succ f1 ih =>
    intro fuel2 n h1 h2
    cases fuel2 with
    | zero =>
      have hn : n = 0 := by omega
      subst hn
      simp [natDigitsRevAux]
    | succ f2 =>
      unfold natDigitsRevAux
      by_cases hn : n < 10
      · simp [hn]
      · simp only [hn, ↓reduceIte, List.cons.injEq, true_and]
        exact ih f2 (n / 10) (by omega) (by omega)

private theorem natDigitsRev_unfold (n : Nat) :
    natDigitsRev n = if n < 10 then [n] else (n % 10) :: natDigitsRev (n / 10) := by
  cases n with
  | zero => rfl
  | succ m =>
    conv => lhs; unfold natDigitsRev natDigitsRevAux
    by_cases h : m + 1 < 10
    · simp [h]
    · simp only [h, ↓reduceIte, List.cons.injEq, true_and]
      unfold natDigitsRev
      exact natDigitsRevAux_eq_of_ge m ((m + 1) / 10) ((m + 1) / 10) (by omega) (Nat.le_refl _)

private theorem natDigitsRev_inj : ∀ a b, natDigitsRev a = natDigitsRev b → a = b := by
  intro a
  induction a using Nat.strongRecOn with
  | ind a ih =>
    intro b heq
    rw [natDigitsRev_unfold a, natDigitsRev_unfold b] at heq
    by_cases ha : a < 10
    · by_cases hb : b < 10
      · simp only [ha, hb, ↓reduceIte, List.cons.injEq, and_true] at heq
        exact heq
      · simp only [ha, hb, ↓reduceIte, List.cons.injEq] at heq
        have hne : natDigitsRev (b / 10) ≠ [] := by
          rw [natDigitsRev_unfold]; split <;> simp
        exact absurd heq.2.symm hne
    · by_cases hb : b < 10
      · simp only [ha, hb, ↓reduceIte, List.cons.injEq] at heq
        have hne : natDigitsRev (a / 10) ≠ [] := by
          rw [natDigitsRev_unfold]; split <;> simp
        exact absurd heq.2 hne
      · simp only [ha, hb, ↓reduceIte, List.cons.injEq] at heq
        have hdiv : a / 10 = b / 10 := ih (a / 10) (Nat.div_lt_self (by omega) (by omega)) (b / 10) heq.2
        have hmod : a % 10 = b % 10 := heq.1
        omega

private theorem natDigitsRev_lt10 : ∀ n d, d ∈ natDigitsRev n → d < 10 := by
  intro n
  induction n using Nat.strongRecOn with
  | ind n ih =>
    intro d hd
    rw [natDigitsRev_unfold n] at hd
    by_cases hn : n < 10
    · simp only [hn, ↓reduceIte, List.mem_singleton] at hd; omega
    · simp only [hn, ↓reduceIte, List.mem_cons] at hd
      rcases hd with rfl | hrest
      · omega
      · exact ih (n / 10) (Nat.div_lt_self (by omega) (by omega)) d hrest

def natDecimal (n : Nat) : String :=
  String.ofList ((natDigitsRev n).reverse.map (fun d => Char.ofNat (48 + d)))

private theorem map_char_ofNat_inj : ∀ (xs ys : List Nat),
    (∀ d ∈ xs, d < 10) → (∀ d ∈ ys, d < 10) →
    xs.map (fun d => Char.ofNat (48 + d)) = ys.map (fun d => Char.ofNat (48 + d)) →
    xs = ys := by
  intro xs
  induction xs with
  | nil =>
    intro ys _ _ heq
    cases ys with
    | nil => rfl
    | cons _ _ => simp at heq
  | cons x xr ih =>
    intro ys hxs hys heq
    cases ys with
    | nil => simp at heq
    | cons y yr =>
      simp only [List.map_cons, List.cons.injEq] at heq
      have hx : x < 10 := hxs x (by simp)
      have hy : y < 10 := hys y (by simp)
      have hvx : (48 + x).isValidChar := by unfold Nat.isValidChar; omega
      have hvy : (48 + y).isValidChar := by unfold Nat.isValidChar; omega
      have hxy : x = y := by
        have h1 : (Char.ofNat (48 + x)).toNat = 48 + x := by
          simp only [Char.ofNat, hvx, ↓reduceDIte, Char.ofNatAux, Char.toNat]; rfl
        have h2 : (Char.ofNat (48 + y)).toNat = 48 + y := by
          simp only [Char.ofNat, hvy, ↓reduceDIte, Char.ofNatAux, Char.toNat]; rfl
        have h3 := congrArg Char.toNat heq.1
        omega
      have hrest := ih yr (fun d hd => hxs d (by simp [hd])) (fun d hd => hys d (by simp [hd])) heq.2
      rw [hxy, hrest]

private theorem natDecimal_inj {a b : Nat} (h : natDecimal a = natDecimal b) : a = b := by
  unfold natDecimal at h
  have h1 := congrArg String.toList h
  simp only [String.toList_ofList] at h1
  have h2 := map_char_ofNat_inj (natDigitsRev a).reverse (natDigitsRev b).reverse
    (fun d hd => natDigitsRev_lt10 a d (List.mem_reverse.mp hd))
    (fun d hd => natDigitsRev_lt10 b d (List.mem_reverse.mp hd)) h1
  have h3 := List.reverse_inj.mp h2
  exact natDigitsRev_inj a b h3

/-- Deterministic unique directory label allocator skipping already-occupied labels.
    Tries `base` first, then `base ++ " (2)"`, `base ++ " (3)"`, ... with bounded fuel
    sufficient to escape any finite `used` list (`fuel = used.length + 1`). -/
def suffixLabel (base : String) (n : Nat) : String :=
  if n ≤ 1 then base else base ++ " (" ++ natDecimal n ++ ")"

private theorem suffixLabel_inj (base : String) {a b : Nat} (ha : 2 ≤ a) (hb : 2 ≤ b)
    (heq : suffixLabel base a = suffixLabel base b) : a = b := by
  have ha' : ¬ a ≤ 1 := by omega
  have hb' : ¬ b ≤ 1 := by omega
  simp only [suffixLabel, ha', hb', ↓reduceIte] at heq
  have h1 : (base ++ " (" ++ natDecimal a ++ ")").toList =
            (base ++ " (" ++ natDecimal b ++ ")").toList := congrArg String.toList heq
  simp only [String.toList_append, List.append_assoc] at h1
  have h2 : " (".toList ++ ((natDecimal a).toList ++ ")".toList) =
            " (".toList ++ ((natDecimal b).toList ++ ")".toList) :=
    List.append_cancel_left h1
  have h3 : (natDecimal a).toList ++ ")".toList = (natDecimal b).toList ++ ")".toList :=
    List.append_cancel_left h2
  have h4 : (natDecimal a).toList = (natDecimal b).toList := List.append_cancel_right h3
  have h5 : natDecimal a = natDecimal b := by
    have := congrArg String.ofList h4
    simpa [String.ofList_toList] using this
  exact natDecimal_inj h5

def findFreeLabelAux (base : String) (used : List String) (n : Nat) : Nat → String
  | 0 => suffixLabel base n
  | fuel + 1 =>
    let cand := suffixLabel base n
    if used.contains cand then findFreeLabelAux base used (n + 1) fuel else cand

def allocateUniqueLabel (base : String) (used : List String) : String :=
  if used.contains base then
    findFreeLabelAux base used 2 (used.length + 1)
  else
    base

/-- Decidable check whether `s` is one of `suffixLabel base k` for `n ≤ k < n + fuel`. -/
def matchesSuffixWindow (base : String) (n : Nat) : Nat → String → Bool
  | 0, _ => false
  | f + 1, s => (s == suffixLabel base n) || matchesSuffixWindow base (n + 1) f s

private theorem matchesSuffixWindow_true_iff (base : String) (s : String) :
    ∀ (f n : Nat), matchesSuffixWindow base n f s = true ↔
      ∃ k, n ≤ k ∧ k < n + f ∧ s = suffixLabel base k := by
  intro f
  induction f with
  | zero =>
    intro n
    simp only [matchesSuffixWindow, Bool.false_eq_true, false_iff]
    rintro ⟨k, hk1, hk2, _⟩; omega
  | succ f ih =>
    intro n
    simp only [matchesSuffixWindow, Bool.or_eq_true, beq_iff_eq, ih (n + 1)]
    constructor
    · rintro (rfl | ⟨k, hk1, hk2, rfl⟩)
      · exact ⟨n, Nat.le_refl _, by omega, rfl⟩
      · exact ⟨k, by omega, by omega, rfl⟩
    · rintro ⟨k, hk1, hk2, rfl⟩
      by_cases hkn : k = n
      · left; rw [hkn]
      · right; exact ⟨k, by omega, by omega, rfl⟩

private theorem filter_length_mono {α : Type} (l : List α) (p q : α → Bool)
    (hpq : ∀ x, p x = true → q x = true) :
    (l.filter p).length ≤ (l.filter q).length := by
  induction l with
  | nil => simp
  | cons x xs ih =>
    simp only [List.filter_cons]
    cases hp : p x with
    | false => cases q x <;> simp <;> omega
    | true =>
      have hq : q x = true := hpq x hp
      simp only [hq, ↓reduceIte, List.length_cons]
      omega

private theorem filter_length_strict_of_witness {α : Type} (l : List α) (p q : α → Bool) (w : α)
    (hw : w ∈ l) (hpq : ∀ x, p x = true → q x = true) (hpw : p w = false) (hqw : q w = true) :
    (l.filter p).length < (l.filter q).length := by
  induction l with
  | nil => cases hw
  | cons x xs ih =>
    simp only [List.mem_cons] at hw
    simp only [List.filter_cons]
    rcases hw with rfl | hmem
    · simp only [hpw, hqw, Bool.false_eq_true, ↓reduceIte, List.length_cons]
      have hle := filter_length_mono xs p q hpq
      omega
    · have hlt := ih hmem
      cases hp : p x with
      | false => cases q x <;> simp <;> omega
      | true =>
        have hq : q x = true := hpq x hp
        simp only [hq, ↓reduceIte, List.length_cons]
        omega

/-- Pigeonhole on `used`: given `fuel > |used ∩ window|`, `findFreeLabelAux` always returns
    a label not present in `used`. -/
private theorem findFreeLabelAux_not_mem (base : String) (used : List String) :
    ∀ (fuel n : Nat), 2 ≤ n →
      (used.filter (matchesSuffixWindow base n fuel)).length < fuel →
      findFreeLabelAux base used n fuel ∉ used := by
  intro fuel
  induction fuel with
  | zero => intro n _ hlt; omega
  | succ f ih =>
    intro n hn hlt
    unfold findFreeLabelAux
    dsimp only
    cases hcont : used.contains (suffixLabel base n) with
    | false =>
      simp only [Bool.false_eq_true, ↓reduceIte]
      intro hmem
      have : used.contains (suffixLabel base n) = true := List.contains_iff_mem.mpr hmem
      rw [this] at hcont
      contradiction
    | true =>
      simp only [↓reduceIte]
      have hmem : suffixLabel base n ∈ used := List.contains_iff_mem.mp hcont
      have hsub : (used.filter (matchesSuffixWindow base (n + 1) f)).length <
                  (used.filter (matchesSuffixWindow base n (f + 1))).length := by
        apply filter_length_strict_of_witness used
          (matchesSuffixWindow base (n + 1) f) (matchesSuffixWindow base n (f + 1))
          (suffixLabel base n) hmem
        · intro x hx
          simp only [matchesSuffixWindow, hx, Bool.or_true]
        · cases hbad : matchesSuffixWindow base (n + 1) f (suffixLabel base n) with
          | false => rfl
          | true =>
            rw [matchesSuffixWindow_true_iff] at hbad
            rcases hbad with ⟨k, hk1, _, heq⟩
            have := suffixLabel_inj base hn (by omega) heq
            omega
        · simp [matchesSuffixWindow]
      exact ih (n + 1) (by omega) (by omega)

theorem allocateUniqueLabel_not_mem (base : String) (used : List String) :
    allocateUniqueLabel base used ∉ used := by
  unfold allocateUniqueLabel
  cases hcont : used.contains base with
  | false =>
    simp only [Bool.false_eq_true, ↓reduceIte]
    intro hmem
    have : used.contains base = true := List.contains_iff_mem.mpr hmem
    rw [this] at hcont
    contradiction
  | true =>
    simp only [↓reduceIte]
    have hflt : (used.filter (matchesSuffixWindow base 2 (used.length + 1))).length ≤ used.length :=
      List.length_filter_le _ used
    exact findFreeLabelAux_not_mem base used (used.length + 1) 2 (by omega) (by omega)

/-- Resolve a catalog of `(directoryKey, baseLabel)` pairs into `(directoryKey, uniqueLabel)` pairs. -/
def resolveLabelsAux (used : List String) : List (String × String) → List (String × String)
  | [] => []
  | (key, base) :: rest =>
    let lbl := allocateUniqueLabel base used
    (key, lbl) :: resolveLabelsAux (lbl :: used) rest

def resolveLabels (entries : List (String × String)) : List (String × String) :=
  resolveLabelsAux [] entries

theorem resolveLabelsAux_keys (used : List String) (entries : List (String × String)) :
    (resolveLabelsAux used entries).map Prod.fst = entries.map Prod.fst := by
  induction entries generalizing used with
  | nil => rfl
  | cons kv rest ih =>
    rcases kv with ⟨k, base⟩
    simp only [resolveLabelsAux, List.map_cons, ih]

/-- Directory label resolution preserves every directory key in order. -/
theorem resolveLabels_keys_preserved (entries : List (String × String)) :
    (resolveLabels entries).map Prod.fst = entries.map Prod.fst :=
  resolveLabelsAux_keys [] entries

private theorem resolveLabelsAux_disjoint_and_nodup (used : List String) (entries : List (String × String)) :
    (∀ l ∈ (resolveLabelsAux used entries).map Prod.snd, l ∉ used) ∧
    ((resolveLabelsAux used entries).map Prod.snd).Nodup := by
  induction entries generalizing used with
  | nil =>
    simp [resolveLabelsAux]
  | cons kv rest ih =>
    rcases kv with ⟨k, base⟩
    simp only [resolveLabelsAux, List.map_cons]
    let lbl := allocateUniqueLabel base used
    have hlbl : lbl ∉ used := allocateUniqueLabel_not_mem base used
    have hrec := ih (lbl :: used)
    rcases hrec with ⟨hdisj, hnodup⟩
    constructor
    · intro l hl
      simp only [List.mem_cons] at hl
      rcases hl with rfl | hmem
      · exact hlbl
      · have hnot := hdisj l hmem
        simp only [List.mem_cons, not_or] at hnot
        exact hnot.2
    · rw [List.nodup_cons]
      refine ⟨?_, hnodup⟩
      intro hmem
      have hnot := hdisj lbl hmem
      exact hnot (List.mem_cons_self)

/-- All resolved display labels in a catalog are pairwise distinct (`Nodup`),
    regardless of basename collisions or explicit name collisions. -/
theorem resolveLabels_labels_nodup (entries : List (String × String)) :
    ((resolveLabels entries).map Prod.snd).Nodup :=
  (resolveLabelsAux_disjoint_and_nodup [] entries).2

/-! ### 5. Pure Checked `queryProjection` Over Accepted 90-Cell Projections -/

def SRC_CLAUDE_BIT : Nat := 1
def SRC_CODEX_BIT  : Nat := 2
def SRC_AGY_BIT    : Nat := 4
def SRC_ALL_BITS   : Nat := 7

structure ProjCell where
  dayOrd      : Int
  sourceBit   : Nat -- one of SRC_CLAUDE_BIT, SRC_CODEX_BIT, SRC_AGY_BIT
  input       : Nat
  output      : Nat
  creation    : Nat
  read        : Nat
  totalTokens : Nat
  costPico    : Nat
  deriving DecidableEq, Repr

structure ProjTotals where
  input       : Nat := 0
  output      : Nat := 0
  creation    : Nat := 0
  read        : Nat := 0
  totalTokens : Nat := 0
  costPico    : Nat := 0
  deriving DecidableEq, Repr

def ProjTotals.add (a b : ProjTotals) : ProjTotals :=
  { input       := a.input + b.input
    output      := a.output + b.output
    creation    := a.creation + b.creation
    read        := a.read + b.read
    totalTokens := a.totalTokens + b.totalTokens
    costPico    := a.costPico + b.costPico }

def ProjCell.toTotals (c : ProjCell) : ProjTotals :=
  { input       := c.input
    output      := c.output
    creation    := c.creation
    read        := c.read
    totalTokens := c.totalTokens
    costPico    := c.costPico }

def sumProjCells : List ProjCell → ProjTotals
  | [] => {}
  | c :: rest => ProjTotals.add c.toTotals (sumProjCells rest)

theorem ProjTotals.add_zero_left (a : ProjTotals) : ProjTotals.add {} a = a := by
  cases a; simp [ProjTotals.add]

theorem ProjTotals.add_zero_right (a : ProjTotals) : ProjTotals.add a {} = a := by
  cases a; simp [ProjTotals.add]

theorem ProjTotals.add_assoc (a b c : ProjTotals) :
    ProjTotals.add (ProjTotals.add a b) c = ProjTotals.add a (ProjTotals.add b c) := by
  cases a; cases b; cases c
  simp [ProjTotals.add, Nat.add_assoc]

theorem ProjTotals.add_comm (a b : ProjTotals) :
    ProjTotals.add a b = ProjTotals.add b a := by
  cases a; cases b
  simp [ProjTotals.add, Nat.add_comm]

/-- Pure half-open range and source-mask query over accepted projection cells.
    Rejects invalid bounds (`endDay ≤ firstDay`) and unsupported source bits. -/
def cellMatches (firstDay endDay : Int) (sourceMask : Nat) (c : ProjCell) : Bool :=
  decide (firstDay ≤ c.dayOrd ∧ c.dayOrd < endDay ∧ (c.sourceBit &&& sourceMask) ≠ 0)

def queryProjection (cells : List ProjCell) (firstDay endDay : Int) (sourceMask : Nat) :
    Option ProjTotals :=
  if firstDay < endDay ∧ (sourceMask &&& SRC_ALL_BITS) = sourceMask then
    some (sumProjCells (cells.filter (cellMatches firstDay endDay sourceMask)))
  else
    none

theorem queryProjection_invalid_bounds (cells : List ProjCell) (firstDay endDay : Int)
    (sourceMask : Nat) (h : endDay ≤ firstDay) :
    queryProjection cells firstDay endDay sourceMask = none := by
  unfold queryProjection
  have : ¬ (firstDay < endDay ∧ (sourceMask &&& SRC_ALL_BITS) = sourceMask) := by omega
  simp [this]

private theorem sumProjCells_filter_disjoint (cells : List ProjCell) (p q r : ProjCell → Bool)
    (hcover : ∀ c ∈ cells, r c = (p c || q c))
    (hdisj : ∀ c ∈ cells, !(p c && q c)) :
    sumProjCells (cells.filter r) =
      ProjTotals.add (sumProjCells (cells.filter p)) (sumProjCells (cells.filter q)) := by
  induction cells with
  | nil => simp [sumProjCells, ProjTotals.add]
  | cons c rest ih =>
    have hcov_c := hcover c (by simp)
    have hdisj_c := hdisj c (by simp)
    have hrec := ih (fun x hx => hcover x (by simp [hx])) (fun x hx => hdisj x (by simp [hx]))
    simp only [List.filter_cons, hcov_c]
    cases hp : p c <;> cases hq : q c
    · simp [hrec]
    · simp only [Bool.false_or, Bool.false_eq_true, ↓reduceIte, sumProjCells, hrec]
      rw [← ProjTotals.add_assoc, ProjTotals.add_comm c.toTotals (sumProjCells (rest.filter p)),
          ProjTotals.add_assoc]
    · simp only [Bool.true_or, Bool.false_eq_true, ↓reduceIte, sumProjCells, hrec, ProjTotals.add_assoc]
    · simp [hp, hq] at hdisj_c

/-- Adjacent half-open UTC day intervals `[d1, d2)` and `[d2, d3)` sum exactly to `[d1, d3)`. -/
theorem queryProjection_additive_day_split (cells : List ProjCell) (d1 d2 d3 : Int)
    (mask : Nat) (h12 : d1 < d2) (h23 : d2 < d3) (hmask : (mask &&& SRC_ALL_BITS) = mask) :
    ∃ t12 t23 t13,
      queryProjection cells d1 d2 mask = some t12 ∧
      queryProjection cells d2 d3 mask = some t23 ∧
      queryProjection cells d1 d3 mask = some t13 ∧
      t13 = ProjTotals.add t12 t23 := by
  have h13 : d1 < d3 := by omega
  refine ⟨sumProjCells (cells.filter (cellMatches d1 d2 mask)),
          sumProjCells (cells.filter (cellMatches d2 d3 mask)),
          sumProjCells (cells.filter (cellMatches d1 d3 mask)), ?_, ?_, ?_, ?_⟩
  · simp [queryProjection, h12, hmask]
  · simp [queryProjection, h23, hmask]
  · simp [queryProjection, h13, hmask]
  · apply sumProjCells_filter_disjoint
    · intro c _
      unfold cellMatches
      by_cases hm : (c.sourceBit &&& mask) ≠ 0 <;> by_cases hlt2 : c.dayOrd < d2 <;>
        by_cases hge1 : d1 ≤ c.dayOrd <;> by_cases hlt3 : c.dayOrd < d3 <;>
        simp_all <;> omega
    · intro c _
      unfold cellMatches
      by_cases hlt2 : c.dayOrd < d2 <;> simp [hlt2] <;> omega

/-- Full-range all-source query conserves exact cell sums (`sumProjCells`). -/
theorem queryProjection_full_conserves (cells : List ProjCell) (firstDay endDay : Int)
    (hRange : firstDay < endDay)
    (hAll : ∀ c ∈ cells, firstDay ≤ c.dayOrd ∧ c.dayOrd < endDay ∧
              (c.sourceBit = SRC_CLAUDE_BIT ∨ c.sourceBit = SRC_CODEX_BIT ∨ c.sourceBit = SRC_AGY_BIT)) :
    queryProjection cells firstDay endDay SRC_ALL_BITS = some (sumProjCells cells) := by
  have hmask : (SRC_ALL_BITS &&& SRC_ALL_BITS) = SRC_ALL_BITS := by decide
  simp only [queryProjection, hRange, hmask, and_self, ↓reduceIte]
  congr 1
  have hflt : cells.filter (cellMatches firstDay endDay SRC_ALL_BITS) = cells := by
    induction cells with
    | nil => rfl
    | cons c rest ih =>
      have hc := hAll c (by simp)
      have hmatch : cellMatches firstDay endDay SRC_ALL_BITS c = true := by
        unfold cellMatches
        simp only [decide_eq_true_eq]
        rcases hc with ⟨h1, h2, hsrc⟩
        refine ⟨h1, h2, ?_⟩
        rcases hsrc with h | h | h <;> rw [h] <;> decide
      simp [hmatch, ih (fun x hx => hAll x (by simp [hx]))]
  rw [hflt]

/-! ### 6. Executable S8 Differential Boundary Vectors -/

theorem s8_vector_checked_arithmetic_and_cursor :
    checkedSucc 0 U64_MAX = some 1 ∧
    checkedSucc U64_MAX U64_MAX = none ∧
    checkedAdd PREFS_MAX_BYTES 0 PREFS_MAX_BYTES = some PREFS_MAX_BYTES ∧
    checkedAdd PREFS_MAX_BYTES 1 PREFS_MAX_BYTES = none ∧
    checkedMul MAX_SECTIONS 64 INDEX_MAX_BYTES = some 8192 ∧
    validEnvelopeLayout OVERHEAD_BYTES 0 PREFS_MAX_BYTES = true ∧
    validEnvelopeLayout (OVERHEAD_BYTES + 1) 0 PREFS_MAX_BYTES = false ∧
    cursorAdvance { pos := 32, limit := 64 } 32 = some { pos := 64, limit := 64 } ∧
    cursorAdvance { pos := 32, limit := 64 } 33 = none := by
  decide

theorem s8_vector_section_partition :
    validPartition 64 164 [{ offset := 64, length := 40 }, { offset := 104, length := 60 }] = true ∧
    validPartition 64 164 [{ offset := 64, length := 39 }, { offset := 104, length := 60 }] = false ∧
    validPartition 64 164 [{ offset := 64, length := 41 }, { offset := 104, length := 60 }] = false := by
  decide

theorem s8_vector_protected_prefs_and_clear :
    let s0 := initStore (.protectedBad 99) (.valid 1 10 555) 100
    let (s1, _)  := stepStore s0 .acquireLock
    let (s2, r2) := stepStore s1 .loadPrefs
    let (s3, r3) := stepStore s2 (.savePrefsCommit none 777 true)
    let (s4, r4) := stepStore s3 (.clearIndex true)
    let (s5, _)  := stepStore s4 .crashAndReopen
    r2 = .rejected ∧ r3 = .rejected ∧ r4 = .cleared ∧
    s4.indexDisk = .missing ∧
    s5.prefsDisk = .protectedBad 99 := by
  decide

theorem s8_vector_precommit_vs_unsynced_postcommit :
    let s0 := initStore .missing .missing 100
    let (s1, _)  := stepStore s0 .acquireLock
    let (s2, r2) := stepStore s1 (.savePrefsPrecommitFault none 111)
    let (s3, r3) := stepStore s2 (.savePrefsCommit none 222 false)
    let (s4, r4) := stepStore s3 (.savePrefsCommit (some (1, 222)) 333 true)
    let (s5, _)  := stepStore s4 .crashAndReopen
    let (s6, _)  := stepStore s5 .acquireLock
    let (s7, _)  := stepStore s6 .loadPrefs
    let (s8, r8) := stepStore s7 (.savePrefsCommit (some (1, 222)) 333 true)
    r2 = .precommitFault ∧ s2.prefsDisk = .missing ∧
    r3 = .replacedUnsynced ∧ s3.prefsDisk = .valid 1 222 ∧ s3.prefsWritesFrozen = true ∧
    r4 = .rejected ∧ s4.prefsDisk = .valid 1 222 ∧
    r8 = .replaced ∧ s8.prefsDisk = .valid 2 333 := by
  decide

theorem s8_vector_index_fencing_and_one_shot :
    let s0 := initStore (.valid 1 100) .missing 100
    let (s1, _)  := stepStore s0 .acquireLock
    let (s2, _)  := stepStore s1 (.beginJob 10)
    let (s3, _)  := stepStore s2 (.stageIndex 1 1 10 900 true)
    let (s4, _)  := stepStore s3 (.advanceEpoch 20)
    let (s5, r5) := stepStore s4 (.installIndex true) -- stale epoch + key mismatch
    let (s6, _)  := stepStore s5 (.beginJob 20)
    let (s7, _)  := stepStore s6 (.stageIndex 2 2 20 901 true)
    let (s8, r8) := stepStore s7 (.installIndex true) -- valid live install
    let (s9, _)  := stepStore s8 (.stageIndex 2 2 20 902 true)
    let (s10, r10) := stepStore s9 (.installIndex true) -- duplicate ticket rejected
    r5 = .rejected ∧ s5.indexDisk = .missing ∧
    r8 = .replaced ∧ s8.indexDisk = .valid 1 20 901 ∧
    r10 = .rejected ∧ s10.indexDisk = .valid 1 20 901 := by
  decide

theorem s8_vector_directory_label_collisions :
    resolveLabels [("/a/app", "app"), ("/b/app", "app (2)"), ("/c/app", "app")] =
      [("/a/app", "app"), ("/b/app", "app (2)"), ("/c/app", "app (3)")] := by
  decide

end UsageStorage
