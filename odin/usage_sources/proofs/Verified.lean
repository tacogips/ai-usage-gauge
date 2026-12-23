/-!
Independent mathematical contracts for `odin/usage_sources`.

Everything below is stated over mathematical naturals, integers, lists, finite
tuples and fixed-width unsigned integers without importing the Odin
implementation. The theorems capture the design invariants (I1–I5) and formal
obligations of `odin/usage_sources/design.md`:

1. I2 (LF framing): chunk-partition invariance over arbitrary byte splits,
   bounded pending/emitted line lengths, single trailing CR stripping, and
   oversized discard recovery on LF.
2. I1 (Checkpointing): decision soundness/completeness for Reuse/Resume/Rescan
   and preservation of `0 ≤ C ≤ S`.
3. I4 (Winner reduction & cross-file merge): strict rank order, associativity,
   homomorphism over stream concatenation and file lists, `since` pre-filtering,
   and a proof that coverage narrowing can diverge from post-hoc pruning.
4. Codex session transitions: session change clears model/effort and precludes
   stale turn attribution across arbitrary intervening non-turn rows; malformed
   and unrelated rows never mutate context.
5. Codex token arithmetic: `uncached + cached = max(input, cached)` over both
   `Nat` and `UInt64`, plus checked four-counter primary sum representability.
6. I3/I5 (Publication & rollback): failed refresh attempts leave the committed
   bank and generation untouched; removing a winning file restores shadowed
   local winners.
7. Order-independent merge: `pickWinner`/`mergeWinner` commute for distinct
   stream positions, so swapping file order never changes the winner.
8. Identity index: rebuild/rehash and incremental admission produce the same
   probe-visible entries; lookups are sound and complete for unique keys.
9. Two-bank commit: rollback frees only attempt-owned heap; commit moves
   borrowed `.Reuse` heap with no double free and no leak.
10. H4: unqualified growth is always rejected; an accepted append-only growth
   keeps the scanned prefix; a matching tail alone does not certify it.
11. RFC3339 leap/second/offset acceptance, `i64` range of the civil-to-Unix
   computation, and exact u64 acceptance of JSON unsigned integers.

Run with:
  `mise exec -- .raven/raven lean prove odin/usage_sources/proofs/Verified.lean`
-/

namespace UsageSources

/-! ### 1. I2 — LF framing and chunk-partition invariance -/

/-- LF (`\n`, 0x0A) and CR (`\r`, 0x0D) byte constants. -/
def byteLF : UInt8 := 0x0A
def byteCR : UInt8 := 0x0D

/-- Strip at most one trailing CR byte (`0x0D`) from a physical line. -/
def stripTrailingCR : List UInt8 → List UInt8
  | [] => []
  | [b] => if b == byteCR then [] else [b]
  | b :: c :: rest => b :: stripTrailingCR (c :: rest)

theorem stripTrailingCR_length_le (bs : List UInt8) :
    (stripTrailingCR bs).length ≤ bs.length := by
  match bs with
  | [] => simp [stripTrailingCR]
  | [b] =>
    unfold stripTrailingCR
    split <;> simp
  | b :: c :: rest =>
    simp only [stripTrailingCR, List.length_cons]
    have ih := stripTrailingCR_length_le (c :: rest)
    simp only [List.length_cons] at ih
    omega

theorem stripTrailingCR_append_single (bs : List UInt8) (b : UInt8) :
    stripTrailingCR (bs ++ [b]) = if b == byteCR then bs else bs ++ [b] := by
  induction bs with
  | nil => simp [stripTrailingCR]
  | cons x xs ih =>
    cases xs with
    | nil =>
      simp only [List.cons_append, List.nil_append, stripTrailingCR]
      split <;> rfl
    | cons y ys =>
      simp only [List.cons_append, stripTrailingCR]
      have h := ih
      simp only [List.cons_append] at h
      rw [h]
      split <;> rfl

/-- Stripping a single trailing CR from a line ending in two CRs leaves one CR. -/
theorem stripTrailingCR_double_cr (bs : List UInt8) :
    stripTrailingCR (bs ++ [byteCR, byteCR]) = bs ++ [byteCR] := by
  have h : bs ++ [byteCR, byteCR] = (bs ++ [byteCR]) ++ [byteCR] := by simp
  rw [h, stripTrailingCR_append_single]
  simp

/-- Complete record emitted upon observing LF. -/
inductive FrameRecord where
  | line (bytes : List UInt8)
  | oversized
  deriving DecidableEq, Repr

/-- Incomplete tail state carried across reads and polls. -/
inductive TailState where
  | pending (buf : List UInt8)
  | discarding
  deriving DecidableEq, Repr

/-- Tail invariant: any retained pending buffer has length at most `limit`. -/
def TailState.bounded (limit : Nat) : TailState → Prop
  | .pending buf => buf.length ≤ limit
  | .discarding => True

/-- Single-byte transition of the bounded LF framer. -/
def frameByte (limit : Nat) (st : TailState) (b : UInt8) :
    TailState × Option FrameRecord :=
  match st with
  | .pending buf =>
    if b == byteLF then
      (.pending [], some (.line (stripTrailingCR buf)))
    else if buf.length < limit then
      (.pending (buf ++ [b]), none)
    else
      (.discarding, none)
  | .discarding =>
    if b == byteLF then
      (.pending [], some .oversized)
    else
      (.discarding, none)

/-- Stream a slice of bytes through the framer, returning final tail and records. -/
def frameBytes (limit : Nat) : TailState → List UInt8 → TailState × List FrameRecord
  | st, [] => (st, [])
  | st, b :: rest =>
    let (st1, recOpt) := frameByte limit st b
    let (st2, recs) := frameBytes limit st1 rest
    match recOpt with
    | none => (st2, recs)
    | some r => (st2, r :: recs)

/-- Stream a sequence of chunks through the framer, carrying tail state across chunks. -/
def frameChunks (limit : Nat) : TailState → List (List UInt8) → TailState × List FrameRecord
  | st, [] => (st, [])
  | st, c :: cs =>
    let (st1, r1) := frameBytes limit st c
    let (st2, r2) := frameChunks limit st1 cs
    (st2, r1 ++ r2)

/-- Chunk-partition invariance (binary split): framing `xs ++ ys` produces the
exact same final tail state and ordered records as framing `xs` then `ys`. -/
theorem frameBytes_append (limit : Nat) (st : TailState) (xs ys : List UInt8) :
    frameBytes limit st (xs ++ ys) =
      let (st1, r1) := frameBytes limit st xs
      let (st2, r2) := frameBytes limit st1 ys
      (st2, r1 ++ r2) := by
  induction xs generalizing st with
  | nil => simp [frameBytes]
  | cons b rest ih =>
    simp only [List.cons_append, frameBytes]
    cases hStep : frameByte limit st b with
    | mk st1 recOpt =>
      simp only []
      rw [ih st1]
      cases recOpt <;> simp

/-- Chunk-partition invariance (arbitrary partition): any chunking of a byte
stream yields the exact same tail state and emitted records as one flat scan. -/
theorem frameChunks_eq_flatten (limit : Nat) (st : TailState) (chunks : List (List UInt8)) :
    frameChunks limit st chunks = frameBytes limit st chunks.flatten := by
  induction chunks generalizing st with
  | nil => simp [frameChunks, frameBytes]
  | cons c cs ih =>
    simp only [frameChunks, List.flatten_cons]
    rw [frameBytes_append]
    cases h1 : frameBytes limit st c with
    | mk st1 r1 =>
      simp only []
      rw [ih st1]

/-- A single byte preserves the pending buffer length bound and guarantees every
emitted `.line` fits within `limit` bytes. -/
theorem frameByte_bounded (limit : Nat) (st : TailState) (b : UInt8)
    (h : st.bounded limit) :
    (frameByte limit st b).1.bounded limit ∧
      (∀ l, (frameByte limit st b).2 = some (.line l) → l.length ≤ limit) := by
  cases st with
  | pending buf =>
    simp only [TailState.bounded] at h
    dsimp only [frameByte]
    cases hlf : (b == byteLF) with
    | true =>
      simp only [ite_true, TailState.bounded, List.length_nil]
      refine ⟨Nat.zero_le _, ?_⟩
      intro l hl
      injection hl with hrec
      injection hrec with heq
      rw [← heq]
      exact Nat.le_trans (stripTrailingCR_length_le buf) h
    | false =>
      simp only [Bool.false_eq_true, ite_false]
      by_cases hlt : buf.length < limit
      · simp only [hlt, ite_true, TailState.bounded, List.length_append, List.length_singleton]
        exact ⟨by omega, fun _ hl => by contradiction⟩
      · simp only [hlt, ite_false, TailState.bounded]
        exact ⟨trivial, fun _ hl => by contradiction⟩
  | discarding =>
    dsimp only [frameByte]
    cases hlf : (b == byteLF) with
    | true =>
      simp only [ite_true, TailState.bounded, List.length_nil]
      exact ⟨Nat.zero_le _, fun _ hl => by cases hl⟩
    | false =>
      simp only [Bool.false_eq_true, ite_false, TailState.bounded]
      exact ⟨trivial, fun _ hl => by cases hl⟩

/-- Streaming any byte list preserves the tail bound and bounds every emitted line. -/
theorem frameBytes_bounded (limit : Nat) (st : TailState) (bs : List UInt8)
    (h : st.bounded limit) :
    (frameBytes limit st bs).1.bounded limit ∧
      (∀ l, FrameRecord.line l ∈ (frameBytes limit st bs).2 → l.length ≤ limit) := by
  induction bs generalizing st with
  | nil =>
    simp only [frameBytes]
    exact ⟨h, fun _ hmem => by contradiction⟩
  | cons b rest ih =>
    have hb := frameByte_bounded limit st b h
    simp only [frameBytes]
    cases hStep : frameByte limit st b with
    | mk st1 recOpt =>
      rw [hStep] at hb
      have ih' := ih st1 hb.1
      cases recOpt with
      | none => exact ih'
      | some r =>
        refine ⟨ih'.1, ?_⟩
        intro l hmem
        simp only [List.mem_cons] at hmem
        rcases hmem with rfl | htail
        · exact hb.2 l rfl
        · exact ih'.2 l htail

/-- In discarding mode, any sequence of non-LF bytes stays in discarding mode
and emits no records (oversized suffixes are never interpreted as rows). -/
theorem frameBytes_discard_non_lf (limit : Nat) (bs : List UInt8)
    (hNoLF : ∀ b ∈ bs, b ≠ byteLF) :
    frameBytes limit .discarding bs = (.discarding, []) := by
  induction bs with
  | nil => simp [frameBytes]
  | cons b rest ih =>
    have hb : b ≠ byteLF := hNoLF b (List.mem_cons_self)
    have hbeq : (b == byteLF) = false := beq_false_of_ne hb
    have hrest : ∀ x ∈ rest, x ≠ byteLF := fun x hx => hNoLF x (List.mem_cons_of_mem b hx)
    simp [frameBytes, frameByte, hbeq, ih hrest]

/-- Discarding across non-LF bytes followed by LF emits `.oversized` exactly
once and resumes cleanly on the very next byte. -/
theorem frameBytes_discard_recovers_on_lf (limit : Nat) (prefixBytes suffixBytes : List UInt8)
    (hNoLF : ∀ b ∈ prefixBytes, b ≠ byteLF) :
    frameBytes limit .discarding (prefixBytes ++ [byteLF] ++ suffixBytes) =
      let (st2, r2) := frameBytes limit (.pending []) suffixBytes
      (st2, .oversized :: r2) := by
  rw [List.append_assoc, frameBytes_append, frameBytes_discard_non_lf limit prefixBytes hNoLF]
  simp [frameBytes, frameByte]

/-- A lone LF arriving after a carried pending fragment commits that fragment once. -/
theorem frameBytes_lf_alone_commits (limit : Nat) (buf : List UInt8) :
    frameBytes limit (.pending buf) [byteLF] = (.pending [], [.line (stripTrailingCR buf)]) := by
  simp [frameBytes, frameByte]

/-! ### 2. I1 — Offset invariant and checkpoint step selection -/

/-- Complete offset `C` and observed size `S` tracked while framing bytes. -/
structure Offsets where
  complete : Nat
  observed : Nat
  deriving DecidableEq, Repr

def stepOffset (o : Offsets) (b : UInt8) : Offsets :=
  let nextObs := o.observed + 1
  if b == byteLF then
    { complete := nextObs, observed := nextObs }
  else
    { complete := o.complete, observed := nextObs }

def advanceOffsets (o : Offsets) (bs : List UInt8) : Offsets :=
  bs.foldl stepOffset o

theorem advanceOffsets_preserves_le (o : Offsets) (bs : List UInt8)
    (h : o.complete ≤ o.observed) :
    (advanceOffsets o bs).complete ≤ (advanceOffsets o bs).observed ∧
      (advanceOffsets o bs).observed = o.observed + bs.length := by
  induction bs generalizing o with
  | nil =>
    simp [advanceOffsets, h]
  | cons b rest ih =>
    simp only [advanceOffsets, List.foldl_cons, List.length_cons]
    have hstep : (stepOffset o b).complete ≤ (stepOffset o b).observed := by
      unfold stepOffset
      cases hlf : (b == byteLF) <;> simp <;> omega
    have hobs : (stepOffset o b).observed = o.observed + 1 := by
      unfold stepOffset
      cases hlf : (b == byteLF) <;> simp
    have ih' := ih (stepOffset o b) hstep
    simp only [advanceOffsets] at ih'
    rw [hobs] at ih'
    exact ⟨ih'.1, by omega⟩

inductive ScanStep where
  | reuse
  | resume
  | rescan
  deriving DecidableEq, Repr

/-- Pure inputs for I1 checkpoint selection. -/
structure CheckpointInput where
  hasCheckpoint : Bool
  bindingMatch  : Bool -- source, epoch, workspace, conversation, coverage all equal
  metaReliable  : Bool
  sameIdentity  : Bool -- device + inode match
  prevComplete  : Nat  -- saved C
  prevObserved  : Nat  -- saved S
  curObserved   : Nat  -- current file size
  stampsEqual   : Bool -- mtime/ctime high-res stamps equal
  samplesValid  : Bool -- boundary at C and pending/discard sample at S match
  deriving DecidableEq, Repr

def chooseStep (i : CheckpointInput) : ScanStep :=
  if !i.hasCheckpoint || !i.bindingMatch || !i.metaReliable || !i.sameIdentity
      || i.prevComplete > i.prevObserved || i.curObserved < i.prevObserved then
    .rescan
  else if i.curObserved == i.prevObserved then
    if i.stampsEqual then .reuse else .rescan
  else
    if i.samplesValid then .resume else .rescan

/-- Reuse occurs if and only if all binding/identity/bound/size/stamp preconditions hold. -/
theorem chooseStep_reuse_iff (i : CheckpointInput) :
    chooseStep i = .reuse ↔
      (i.hasCheckpoint = true ∧ i.bindingMatch = true ∧ i.metaReliable = true ∧
       i.sameIdentity = true ∧ i.prevComplete ≤ i.prevObserved ∧
       i.curObserved = i.prevObserved ∧ i.stampsEqual = true) := by
  unfold chooseStep
  cases i
  rename_i hc bm mr si pc po co se sv
  cases hc <;> cases bm <;> cases mr <;> cases si <;> cases se <;> cases sv <;>
    simp <;> (try split) <;> (try split) <;> (try split) <;> simp_all <;> omega

/-- Resume occurs only on strict growth beyond `S` with verified samples and valid bounds. -/
theorem chooseStep_resume_iff (i : CheckpointInput) :
    chooseStep i = .resume ↔
      (i.hasCheckpoint = true ∧ i.bindingMatch = true ∧ i.metaReliable = true ∧
       i.sameIdentity = true ∧ i.prevComplete ≤ i.prevObserved ∧
       i.prevObserved < i.curObserved ∧ i.samplesValid = true) := by
  unfold chooseStep
  cases i
  rename_i hc bm mr si pc po co se sv
  cases hc <;> cases bm <;> cases mr <;> cases si <;> cases se <;> cases sv <;>
    simp <;> (try split) <;> (try split) <;> (try split) <;> simp_all <;> omega

/-- Any shrink below `S` (even if `curObserved ≥ prevComplete`) forces a full rescan. -/
theorem chooseStep_shrink_forces_rescan (i : CheckpointInput)
    (hShrink : i.curObserved < i.prevObserved) :
    chooseStep i = .rescan := by
  unfold chooseStep
  have h : decide (i.curObserved < i.prevObserved) = true := decide_eq_true hShrink
  simp [h]

/-- Any binding or coverage or epoch change forces a full rescan. -/
theorem chooseStep_binding_change_forces_rescan (i : CheckpointInput)
    (hBind : i.bindingMatch = false) :
    chooseStep i = .rescan := by
  unfold chooseStep
  simp [hBind]

/-- Changed stamps at equal size force a full rescan. -/
theorem chooseStep_equal_size_stamp_change_forces_rescan (i : CheckpointInput)
    (hEq : i.curObserved = i.prevObserved) (hStamp : i.stampsEqual = false) :
    chooseStep i = .rescan := by
  unfold chooseStep
  simp [hEq, hStamp]

/-- A boundary or pending-sample mismatch on growth forces a full rescan. -/
theorem chooseStep_sample_mismatch_forces_rescan (i : CheckpointInput)
    (hGrow : i.prevObserved < i.curObserved) (hBad : i.samplesValid = false) :
    chooseStep i = .rescan := by
  unfold chooseStep
  have hne : (i.curObserved == i.prevObserved) = false := by
    simp only [beq_eq_false_iff_ne]
    omega
  simp [hne, hBad]

/-! ### 3. I4 — Instants, candidate rank order, and winner reduction over concatenation -/

/-- UTC instant `(secs, nanos)` with canonical domain `nanos < 10^9`. -/
structure Instant where
  secs  : Int
  nanos : Nat
  deriving DecidableEq, Repr

def Instant.flatNs (t : Instant) : Int :=
  t.secs * 1000000000 + (t.nanos : Int)

def instLt (a b : Instant) : Bool :=
  decide (a.secs < b.secs ∨ (a.secs = b.secs ∧ a.nanos < b.nanos))

def instLe (a b : Instant) : Bool :=
  !instLt b a

theorem instLt_iff_flatNs_lt (a b : Instant)
    (ha : a.nanos < 1000000000) (hb : b.nanos < 1000000000) :
    instLt a b = true ↔ a.flatNs < b.flatNs := by
  unfold instLt Instant.flatNs
  simp only [decide_eq_true_eq]
  omega

theorem instLe_iff_flatNs_le (a b : Instant)
    (ha : a.nanos < 1000000000) (hb : b.nanos < 1000000000) :
    instLe a b = true ↔ a.flatNs ≤ b.flatNs := by
  unfold instLe instLt Instant.flatNs
  simp only [Bool.not_eq_true', decide_eq_false_iff_not]
  omega

inductive Source where
  | claude
  | codex
  | antigravity
  deriving DecidableEq, Repr

/-- A candidate usage event for a fixed identity key, tagged with its canonical
stream position `(fileOrd, byteOff)`. -/
structure Candidate (α : Type) where
  ts      : Instant
  fileOrd : Nat
  byteOff : Nat
  payload : α
  deriving DecidableEq, Repr

/-- Lexicographic order on canonical stream position `(fileOrd, byteOff)`. -/
def posLe (a b : Candidate α) : Bool :=
  decide (a.fileOrd < b.fileOrd ∨ (a.fileOrd = b.fileOrd ∧ a.byteOff ≤ b.byteOff))

/-- Source-specific rank comparison: `rankLe src a b = true` means `b` wins over `a`.
For Claude, rank is `(timestamp, fileOrd, byteOff)`.
For Codex and Antigravity, rank is `(fileOrd, byteOff)` (last occurrence wins). -/
def rankLe (src : Source) (a b : Candidate α) : Bool :=
  match src with
  | .claude =>
    if instLt a.ts b.ts then true
    else if instLt b.ts a.ts then false
    else posLe a b
  | .codex | .antigravity => posLe a b

/-- Pairwise winner selection: keeps the higher-ranked candidate (tie favors right). -/
def pickWinner (src : Source) (a b : Candidate α) : Candidate α :=
  if rankLe src a b then b else a

theorem posLe_refl (a : Candidate α) : posLe a a = true := by
  unfold posLe
  simp

theorem posLe_total (a b : Candidate α) : posLe a b = true ∨ posLe b a = true := by
  unfold posLe
  simp only [decide_eq_true_eq]
  omega

theorem posLe_trans (a b c : Candidate α)
    (h1 : posLe a b = true) (h2 : posLe b c = true) :
    posLe a c = true := by
  unfold posLe at h1 h2 ⊢
  simp only [decide_eq_true_eq] at h1 h2 ⊢
  omega

theorem rankLe_refl (src : Source) (a : Candidate α) : rankLe src a a = true := by
  cases src with
  | claude =>
    unfold rankLe instLt posLe
    simp
  | codex | antigravity =>
    exact posLe_refl a

theorem rankLe_total (src : Source) (a b : Candidate α) :
    rankLe src a b = true ∨ rankLe src b a = true := by
  cases src with
  | claude =>
    unfold rankLe
    by_cases h1 : instLt a.ts b.ts = true
    · left; simp [h1]
    · by_cases h2 : instLt b.ts a.ts = true
      · right; simp [h2]
      · simp [h1, h2]
        exact posLe_total a b
  | codex | antigravity =>
    exact posLe_total a b

theorem rankLe_trans (src : Source) (a b c : Candidate α)
    (h1 : rankLe src a b = true) (h2 : rankLe src b c = true) :
    rankLe src a c = true := by
  cases src with
  | claude =>
    unfold rankLe at h1 h2 ⊢
    unfold instLt at h1 h2 ⊢
    unfold posLe at h1 h2 ⊢
    simp only [decide_eq_true_eq] at h1 h2 ⊢
    split at h1 <;> split at h2
    · rename_i hab hbc
      have hac : a.ts.secs < c.ts.secs ∨ a.ts.secs = c.ts.secs ∧ a.ts.nanos < c.ts.nanos := by omega
      simp [hac]
    · split at h2
      · contradiction
      · rename_i hab _ hba
        have hac : a.ts.secs < c.ts.secs ∨ a.ts.secs = c.ts.secs ∧ a.ts.nanos < c.ts.nanos := by omega
        simp [hac]
    · split at h1
      · contradiction
      · rename_i hbc _ _
        have hac : a.ts.secs < c.ts.secs ∨ a.ts.secs = c.ts.secs ∧ a.ts.nanos < c.ts.nanos := by omega
        simp [hac]
    · split at h1
      · contradiction
      · split at h2
        · contradiction
        · rename_i hna hnb hnc hnd
          have h1' : a.fileOrd < b.fileOrd ∨ a.fileOrd = b.fileOrd ∧ a.byteOff ≤ b.byteOff := by
            simpa using h1
          have h2' : b.fileOrd < c.fileOrd ∨ b.fileOrd = c.fileOrd ∧ b.byteOff ≤ c.byteOff := by
            simpa using h2
          have heq1 : a.ts.secs = b.ts.secs ∧ a.ts.nanos = b.ts.nanos := by omega
          have heq2 : b.ts.secs = c.ts.secs ∧ b.ts.nanos = c.ts.nanos := by omega
          have hna' : ¬(a.ts.secs < c.ts.secs ∨ a.ts.secs = c.ts.secs ∧ a.ts.nanos < c.ts.nanos) := by omega
          have hnb' : ¬(c.ts.secs < a.ts.secs ∨ c.ts.secs = a.ts.secs ∧ c.ts.nanos < a.ts.nanos) := by omega
          simp only [hna', hnb', ite_false, decide_eq_true_eq]
          omega
  | codex | antigravity =>
    exact posLe_trans a b c h1 h2

/-- When `b` follows `a` in canonical stream order, `pickWinner` reduces to the
exact streaming rules: Claude checks `a.ts ≤ b.ts`; Codex/Antigravity always
take `b` (even when backdated). -/
theorem pickWinner_in_stream_order_claude (a b : Candidate α)
    (hOrder : posLe a b = true) :
    pickWinner .claude a b = if instLe a.ts b.ts then b else a := by
  unfold pickWinner rankLe instLe
  by_cases h1 : instLt a.ts b.ts = true
  · have h2 : instLt b.ts a.ts = false := by
      unfold instLt at h1 ⊢
      simp only [decide_eq_true_eq] at h1
      simp only [decide_eq_false_iff_not]
      omega
    simp [h1, h2]
  · by_cases h2 : instLt b.ts a.ts = true
    · simp [h1, h2]
    · simp [h1, h2, hOrder]

theorem pickWinner_in_stream_order_last_wins (a b : Candidate α)
    (hOrder : posLe a b = true) :
    pickWinner .codex a b = b ∧ pickWinner .antigravity a b = b := by
  simp [pickWinner, rankLe, hOrder]

/-- `pickWinner` is associative for any three candidates of the same source
provided ties in rank only occur for identical candidates (which holds for
distinct stream positions `(fileOrd, byteOff)`). -/
theorem pickWinner_assoc (src : Source) (a b c : Candidate α)
    (hPosDistinct : ∀ x y : Candidate α,
      (x = a ∨ x = b ∨ x = c) → (y = a ∨ y = b ∨ y = c) →
      posLe x y = true → posLe y x = true → x = y) :
    pickWinner src (pickWinner src a b) c = pickWinner src a (pickWinner src b c) := by
  have hAntisym : ∀ x y : Candidate α,
      (x = a ∨ x = b ∨ x = c) → (y = a ∨ y = b ∨ y = c) →
      rankLe src x y = true → rankLe src y x = true → x = y := by
    intro x y hx hy hxy hyx
    apply hPosDistinct x y hx hy
    · cases src with
      | claude =>
        unfold rankLe at hxy hyx
        by_cases h1 : instLt x.ts y.ts = true
        · have h2 : instLt y.ts x.ts = false := by
            unfold instLt at h1 ⊢
            simp only [decide_eq_true_eq] at h1
            simp only [decide_eq_false_iff_not]
            omega
          simp [h1, h2] at hyx
        · by_cases h2 : instLt y.ts x.ts = true
          · simp [h1, h2] at hxy
          · simp [h1, h2] at hxy; exact hxy
      | codex | antigravity => exact hxy
    · cases src with
      | claude =>
        unfold rankLe at hxy hyx
        by_cases h1 : instLt x.ts y.ts = true
        · have h2 : instLt y.ts x.ts = false := by
            unfold instLt at h1 ⊢
            simp only [decide_eq_true_eq] at h1
            simp only [decide_eq_false_iff_not]
            omega
          simp [h1, h2] at hyx
        · by_cases h2 : instLt y.ts x.ts = true
          · simp [h1, h2] at hxy
          · simp [h1, h2] at hyx; exact hyx
      | codex | antigravity => exact hyx
  unfold pickWinner
  by_cases hab : rankLe src a b = true
  · by_cases hbc : rankLe src b c = true
    · have hac := rankLe_trans src a b c hab hbc
      simp [hab, hbc, hac]
    · simp [hab, hbc]
  · have hba : rankLe src b a = true := by
      rcases rankLe_total src a b with h | h
      · exact absurd h hab
      · exact h
    by_cases hbc : rankLe src b c = true
    · by_cases hac : rankLe src a c = true
      · simp [hab, hbc, hac]
      · simp [hab, hbc, hac]
    · have hcb : rankLe src c b = true := by
        rcases rankLe_total src b c with h | h
        · exact absurd h hbc
        · exact h
      have hca := rankLe_trans src c b a hcb hba
      by_cases hac : rankLe src a c = true
      · have heq : a = c := hAntisym a c (Or.inl rfl) (Or.inr (Or.inr rfl)) hac hca
        exact absurd (heq ▸ hba) hbc
      · simp [hab, hbc, hac]

/-- Optional winner merge (monoid operation on `Option (Candidate α)`). -/
def mergeWinner (src : Source) (o1 o2 : Option (Candidate α)) : Option (Candidate α) :=
  match o1, o2 with
  | none, y => y
  | x, none => x
  | some a, some b => some (pickWinner src a b)

/-- Reduce a list of candidates for one identity key to its winning candidate. -/
def reduceCandidates (src : Source) : List (Candidate α) → Option (Candidate α) :=
  List.foldl (fun acc c => mergeWinner src acc (some c)) none

/-- Strict position uniqueness predicate: no two candidates in a list share
the same `(fileOrd, byteOff)` with distinct values. -/
def DistinctPositions (xs : List (Candidate α)) : Prop :=
  ∀ x ∈ xs, ∀ y ∈ xs, posLe x y = true → posLe y x = true → x = y

private theorem foldl_merge_acc (src : Source) (acc : Option (Candidate α))
    (xs : List (Candidate α))
    (hDistinct : match acc with
      | none => DistinctPositions xs
      | some a => DistinctPositions (a :: xs)) :
    xs.foldl (fun o c => mergeWinner src o (some c)) acc =
      mergeWinner src acc (reduceCandidates src xs) := by
  induction xs generalizing acc with
  | nil =>
    cases acc <;> simp [reduceCandidates, mergeWinner]
  | cons x rest ih =>
    have hSubRest : DistinctPositions (x :: rest) := by
      cases acc with
      | none => exact hDistinct
      | some a =>
        intro u hu v hv
        exact hDistinct u (List.mem_cons_of_mem a hu) v (List.mem_cons_of_mem a hv)
    cases acc with
    | none =>
      simp only [List.foldl_cons, reduceCandidates, mergeWinner]
    | some a =>
      simp only [List.foldl_cons, reduceCandidates]
      change rest.foldl (fun o c => mergeWinner src o (some c)) (some (pickWinner src a x)) =
        mergeWinner src (some a) (rest.foldl (fun o c => mergeWinner src o (some c)) (some x))
      have hLeftDist : DistinctPositions (pickWinner src a x :: rest) := by
        intro u hu v hv h1 h2
        have hu' : u ∈ a :: x :: rest := by
          simp only [List.mem_cons] at hu ⊢
          rcases hu with rfl | hrest
          · unfold pickWinner; split
            · exact Or.inr (Or.inl rfl)
            · exact Or.inl rfl
          · exact Or.inr (Or.inr hrest)
        have hv' : v ∈ a :: x :: rest := by
          simp only [List.mem_cons] at hv ⊢
          rcases hv with rfl | hrest
          · unfold pickWinner; split
            · exact Or.inr (Or.inl rfl)
            · exact Or.inl rfl
          · exact Or.inr (Or.inr hrest)
        exact hDistinct u hu' v hv' h1 h2
      rw [ih (some (pickWinner src a x)) hLeftDist]
      rw [ih (some x) hSubRest]
      cases hred : reduceCandidates src rest with
      | none =>
        simp [mergeWinner]
      | some w =>
        have hwMemRest : w ∈ rest := by
          suffices ∀ (o : Option (Candidate α)) (ys : List (Candidate α)) (r : Candidate α),
              ys.foldl (fun acc c => mergeWinner src acc (some c)) o = some r →
              (o = some r ∨ r ∈ ys) by
            rcases this none rest w hred with hcontra | hmem
            · contradiction
            · exact hmem
          intro o ys r hr
          induction ys generalizing o with
          | nil =>
            simp only [List.foldl_nil] at hr
            exact Or.inl hr
          | cons y ys' ihy =>
            simp only [List.foldl_cons] at hr
            rcases ihy (mergeWinner src o (some y)) hr with hmid | htail
            · cases o with
              | none =>
                simp only [mergeWinner, Option.some.injEq] at hmid
                exact Or.inr (hmid ▸ List.mem_cons_self)
              | some o0 =>
                simp only [mergeWinner, Option.some.injEq] at hmid
                unfold pickWinner at hmid
                split at hmid
                · exact Or.inr (hmid ▸ List.mem_cons_self)
                · exact Or.inl (congrArg some hmid)
            · exact Or.inr (List.mem_cons_of_mem y htail)
        simp only [mergeWinner]
        congr 1
        apply pickWinner_assoc src a x w
        intro u v hu hv h1 h2
        have hu' : u ∈ a :: x :: rest := by
          rcases hu with rfl | rfl | rfl
          · exact List.mem_cons_self
          · exact List.mem_cons_of_mem a List.mem_cons_self
          · exact List.mem_cons_of_mem a (List.mem_cons_of_mem x hwMemRest)
        have hv' : v ∈ a :: x :: rest := by
          rcases hv with rfl | rfl | rfl
          · exact List.mem_cons_self
          · exact List.mem_cons_of_mem a List.mem_cons_self
          · exact List.mem_cons_of_mem a (List.mem_cons_of_mem x hwMemRest)
        exact hDistinct u hu' v hv' h1 h2

/-- Helper: the winning candidate of `reduceCandidates`, when present, belongs to
the input stream. -/
theorem reduceCandidates_mem (src : Source) (xs : List (Candidate α)) (w : Candidate α)
    (h : reduceCandidates src xs = some w) :
    w ∈ xs := by
  suffices ∀ (o : Option (Candidate α)) (ys : List (Candidate α)) (r : Candidate α),
      ys.foldl (fun acc c => mergeWinner src acc (some c)) o = some r →
      (o = some r ∨ r ∈ ys) by
    rcases this none xs w h with hcontra | hmem
    · contradiction
    · exact hmem
  intro o ys r hr
  induction ys generalizing o with
  | nil =>
    simp only [List.foldl_nil] at hr
    exact Or.inl hr
  | cons y ys' ihy =>
    simp only [List.foldl_cons] at hr
    rcases ihy (mergeWinner src o (some y)) hr with hmid | htail
    · cases o with
      | none =>
        simp only [mergeWinner, Option.some.injEq] at hmid
        exact Or.inr (hmid ▸ List.mem_cons_self)
      | some o0 =>
        simp only [mergeWinner, Option.some.injEq] at hmid
        unfold pickWinner at hmid
        split at hmid
        · exact Or.inr (hmid ▸ List.mem_cons_self)
        · exact Or.inl (congrArg some hmid)
    · exact Or.inr (List.mem_cons_of_mem y htail)

/-- Winner reduction over concatenation (I4): reducing `xs ++ ys` produces the
exact same winner as merging the reductions of `xs` and `ys`. -/
theorem reduceCandidates_append (src : Source) (xs ys : List (Candidate α))
    (hDistinct : DistinctPositions (xs ++ ys)) :
    reduceCandidates src (xs ++ ys) =
      mergeWinner src (reduceCandidates src xs) (reduceCandidates src ys) := by
  unfold reduceCandidates
  rw [List.foldl_append]
  apply foldl_merge_acc src (reduceCandidates src xs) ys
  cases hred : reduceCandidates src xs with
  | none =>
    intro u hu v hv
    exact hDistinct u (List.mem_append_right xs hu) v (List.mem_append_right xs hv)
  | some w =>
    have hw : w ∈ xs := reduceCandidates_mem src xs w hred
    intro u hu v hv
    have hu' : u ∈ xs ++ ys := by
      simp only [List.mem_cons] at hu
      rcases hu with rfl | hy
      · exact List.mem_append_left ys hw
      · exact List.mem_append_right xs hy
    have hv' : v ∈ xs ++ ys := by
      simp only [List.mem_cons] at hv
      rcases hv with rfl | hy
      · exact List.mem_append_left ys hw
      · exact List.mem_append_right xs hy
    exact hDistinct u hu' v hv'

/-- Cross-file merge equivalence (I3/I4): reducing the flattened ordered stream
across files equals folding `mergeWinner` over each file's local winner. -/
theorem reduceCandidates_flatten (src : Source) (files : List (List (Candidate α)))
    (hDistinct : DistinctPositions files.flatten) :
    reduceCandidates src files.flatten =
      files.foldl (fun acc f => mergeWinner src acc (reduceCandidates src f)) none := by
  suffices ∀ (acc : Option (Candidate α)) (fs : List (List (Candidate α))),
      (match acc with
       | none => DistinctPositions fs.flatten
       | some a => DistinctPositions (a :: fs.flatten)) →
      mergeWinner src acc (reduceCandidates src fs.flatten) =
        fs.foldl (fun o f => mergeWinner src o (reduceCandidates src f)) acc by
    have h := this none files hDistinct
    simpa [mergeWinner] using h
  intro acc fs
  induction fs generalizing acc with
  | nil =>
    intro _
    cases acc <;> simp [reduceCandidates, mergeWinner]
  | cons f rest ih =>
    intro hDist
    simp only [List.flatten_cons, List.foldl_cons]
    have hFlatDist : DistinctPositions (f ++ rest.flatten) := by
      cases acc with
      | none => exact hDist
      | some a =>
        intro u hu v hv
        exact hDist u (List.mem_cons_of_mem a hu) v (List.mem_cons_of_mem a hv)
    rw [reduceCandidates_append src f rest.flatten hFlatDist]
    have hNextDist : match mergeWinner src acc (reduceCandidates src f) with
        | none => DistinctPositions rest.flatten
        | some a => DistinctPositions (a :: rest.flatten) := by
      cases hacc : acc with
      | none =>
        cases hf : reduceCandidates src f with
        | none =>
          simp only [mergeWinner]
          intro u hu v hv
          exact hFlatDist u (List.mem_append_right f hu) v (List.mem_append_right f hv)
        | some wf =>
          have hwf : wf ∈ f := reduceCandidates_mem src f wf hf
          simp only [mergeWinner]
          intro u hu v hv
          have hu' : u ∈ f ++ rest.flatten := by
            rcases List.mem_cons.mp hu with rfl | htail
            · exact List.mem_append_left _ hwf
            · exact List.mem_append_right _ htail
          have hv' : v ∈ f ++ rest.flatten := by
            rcases List.mem_cons.mp hv with rfl | htail
            · exact List.mem_append_left _ hwf
            · exact List.mem_append_right _ htail
          exact hFlatDist u hu' v hv'
      | some a =>
        rw [hacc] at hDist
        cases hf : reduceCandidates src f with
        | none =>
          simp only [mergeWinner]
          intro u hu v hv
          have hu' : u ∈ a :: (f ++ rest.flatten) := by
            rcases List.mem_cons.mp hu with rfl | htail
            · exact List.mem_cons_self
            · exact List.mem_cons_of_mem a (List.mem_append_right f htail)
          have hv' : v ∈ a :: (f ++ rest.flatten) := by
            rcases List.mem_cons.mp hv with rfl | htail
            · exact List.mem_cons_self
            · exact List.mem_cons_of_mem a (List.mem_append_right f htail)
          exact hDist u hu' v hv'
        | some wf =>
          have hwf : wf ∈ f := reduceCandidates_mem src f wf hf
          simp only [mergeWinner]
          intro u hu v hv
          have hu' : u ∈ a :: (f ++ rest.flatten) := by
            rcases List.mem_cons.mp hu with rfl | htail
            · unfold pickWinner; split
              · exact List.mem_cons_of_mem a (List.mem_append_left _ hwf)
              · exact List.mem_cons_self
            · exact List.mem_cons_of_mem a (List.mem_append_right f htail)
          have hv' : v ∈ a :: (f ++ rest.flatten) := by
            rcases List.mem_cons.mp hv with rfl | htail
            · unfold pickWinner; split
              · exact List.mem_cons_of_mem a (List.mem_append_left _ hwf)
              · exact List.mem_cons_self
            · exact List.mem_cons_of_mem a (List.mem_append_right f htail)
          exact hDist u hu' v hv'
    rw [← ih (mergeWinner src acc (reduceCandidates src f)) hNextDist]
    -- Reassociate `mergeWinner src acc (mergeWinner src (reduce f) (reduce rest))`
    cases hacc : acc with
    | none => simp [mergeWinner]
    | some a =>
      rw [hacc] at hDist
      cases hf : reduceCandidates src f with
      | none => simp [mergeWinner]
      | some wf =>
        cases hr : reduceCandidates src rest.flatten with
        | none => simp [mergeWinner]
        | some wr =>
          have hwf : wf ∈ f := reduceCandidates_mem src f wf hf
          have hwr : wr ∈ rest.flatten := reduceCandidates_mem src rest.flatten wr hr
          simp only [mergeWinner]
          congr 1
          symm
          apply pickWinner_assoc src a wf wr
          intro u v hu hv h1 h2
          have hu' : u ∈ a :: (f ++ rest.flatten) := by
            rcases hu with rfl | rfl | rfl
            · exact List.mem_cons_self
            · exact List.mem_cons_of_mem a (List.mem_append_left _ hwf)
            · exact List.mem_cons_of_mem a (List.mem_append_right f hwr)
          have hv' : v ∈ a :: (f ++ rest.flatten) := by
            rcases hv with rfl | rfl | rfl
            · exact List.mem_cons_self
            · exact List.mem_cons_of_mem a (List.mem_append_left _ hwf)
            · exact List.mem_cons_of_mem a (List.mem_append_right f hwr)
          exact hDist u hu' v hv' h1 h2

/-- Coverage eligibility predicate (`since` is an optional inclusive lower bound). -/
def eligible (since : Option Instant) (c : Candidate α) : Bool :=
  match since with
  | none => true
  | some s => instLe s c.ts

/-- Filtering by `since` before reduction commutes with stream concatenation. -/
theorem filter_since_reduce_append (src : Source) (since : Option Instant)
    (xs ys : List (Candidate α)) (hDistinct : DistinctPositions (xs ++ ys)) :
    reduceCandidates src ((xs ++ ys).filter (eligible since)) =
      mergeWinner src
        (reduceCandidates src (xs.filter (eligible since)))
        (reduceCandidates src (ys.filter (eligible since))) := by
  rw [List.filter_append]
  apply reduceCandidates_append
  intro u hu v hv
  have hu' : u ∈ xs ++ ys := by
    rw [← List.filter_append] at hu
    exact (List.mem_filter.mp hu).1
  have hv' : v ∈ xs ++ ys := by
    rw [← List.filter_append] at hv
    exact (List.mem_filter.mp hv).1
  exact hDistinct u hu' v hv'

/-- Why coverage narrowing requires rebuilding instead of in-place pruning:
under last-occurrence-wins (Codex or Antigravity), a backdated correction that
was eligible under `sinceWide` can overwrite an earlier `sinceNarrow`-eligible
candidate; pruning the wide winner yields `none`, whereas a fresh forward scan
under `sinceNarrow` retains the earlier candidate. -/
theorem narrowing_diverges_from_pruning
    (tWide tNarrow : Instant) (hNarrow : instLt tWide tNarrow = true)
    (src : Source) (hLast : src = .codex ∨ src = .antigravity) :
    let c1 : Candidate Nat := { ts := tNarrow, fileOrd := 0, byteOff := 0, payload := 1 }
    let c2 : Candidate Nat := { ts := tWide,   fileOrd := 0, byteOff := 1, payload := 2 }
    let wideWinner := reduceCandidates src ([c1, c2].filter (eligible (some tWide)))
    let pruned := wideWinner.filter (eligible (some tNarrow))
    let freshNarrow := reduceCandidates src ([c1, c2].filter (eligible (some tNarrow)))
    pruned = none ∧ freshNarrow = some c1 := by
  have hLeWideNarrow : instLe tWide tNarrow = true := by
    unfold instLt at hNarrow
    unfold instLe instLt
    simp only [decide_eq_true_eq] at hNarrow
    simp only [Bool.not_eq_true', decide_eq_false_iff_not]
    omega
  have hLeWideWide : instLe tWide tWide = true := by
    unfold instLe instLt
    simp
  have hLeNarrowNarrow : instLe tNarrow tNarrow = true := by
    unfold instLe instLt
    simp
  have hNotLeNarrowWide : instLe tNarrow tWide = false := by
    unfold instLe
    simp [hNarrow]
  rcases hLast with rfl | rfl <;>
    simp [eligible, hLeWideNarrow, hLeWideWide, hLeNarrowNarrow, hNotLeNarrowWide,
          reduceCandidates, mergeWinner, pickWinner, rankLe, posLe]

/-! ### 4. Codex session transitions and preclusion of stale attribution -/

structure CodexContext where
  sessionId : String
  directory : Option String
  model     : Option String
  effort    : Option String
  deriving DecidableEq, Repr

inductive CodexRow where
  | sessionMeta (id : Option String) (cwd : Option String)
  | turnContext (model : Option String) (effort : Option String)
  | tokenCount
  | unrelated
  | malformed
  deriving DecidableEq, Repr

inductive CodexOutcome where
  | contextUpdated
  | emitted (sessionId model : String) (directory effort : Option String)
  | missingContext
  | ignored
  deriving DecidableEq, Repr

def stepCodex (ctx : CodexContext) (row : CodexRow) : CodexContext × CodexOutcome :=
  match row with
  | .sessionMeta id cwd =>
    match id with
    | some newId =>
      if newId ≠ "" && newId ≠ ctx.sessionId then
        ({ sessionId := newId, directory := cwd, model := none, effort := none }, .contextUpdated)
      else
        ({ ctx with directory := cwd }, .contextUpdated)
    | none =>
      ({ ctx with directory := cwd }, .contextUpdated)
  | .turnContext model effort =>
    match model with
    | some m =>
      if m ≠ "" then
        ({ ctx with model := some m, effort := effort }, .contextUpdated)
      else
        (ctx, .ignored)
    | none => (ctx, .ignored)
  | .tokenCount =>
    match ctx.model with
    | some m => (ctx, .emitted ctx.sessionId m ctx.directory ctx.effort)
    | none => (ctx, .missingContext)
  | .unrelated | .malformed => (ctx, .ignored)

def runCodex (ctx : CodexContext) : List CodexRow → CodexContext × List CodexOutcome
  | [] => (ctx, [])
  | r :: rs =>
    let (ctx1, out1) := stepCodex ctx r
    let (ctx2, outs) := runCodex ctx1 rs
    (ctx2, out1 :: outs)

/-- A row establishes a turn iff it is a `turnContext` with a nonempty model. -/
def setsTurn : CodexRow → Prop
  | .turnContext (some m) _ => m ≠ ""
  | _ => False

/-- A `sessionMeta` with a different nonempty session ID clears active model and effort. -/
theorem codex_session_change_clears_turn (ctx : CodexContext) (newId : String)
    (cwd : Option String) (hNonempty : newId ≠ "") (hDiff : newId ≠ ctx.sessionId) :
    stepCodex ctx (.sessionMeta (some newId) cwd) =
      ({ sessionId := newId, directory := cwd, model := none, effort := none }, .contextUpdated) := by
  simp [stepCodex, hNonempty, hDiff]

/-- Starting with no active model, any sequence of rows that never establishes
a nonempty `turnContext` keeps `model = none` and `effort = none`. -/
theorem codex_no_turn_preserves_empty_turn (ctx : CodexContext) (rows : List CodexRow)
    (hNoModel : ctx.model = none) (hNoEffort : ctx.effort = none)
    (hNoTurn : ∀ r ∈ rows, ¬ setsTurn r) :
    (runCodex ctx rows).1.model = none ∧ (runCodex ctx rows).1.effort = none := by
  induction rows generalizing ctx with
  | nil => exact ⟨hNoModel, hNoEffort⟩
  | cons r rs ih =>
    have hr : ¬ setsTurn r := hNoTurn r List.mem_cons_self
    have hrs : ∀ x ∈ rs, ¬ setsTurn x := fun x hx => hNoTurn x (List.mem_cons_of_mem r hx)
    simp only [runCodex]
    cases r with
    | sessionMeta id cwd =>
      cases id with
      | none =>
        exact ih { ctx with directory := cwd } hNoModel hNoEffort hrs
      | some sid =>
        simp only [stepCodex]
        split
        · exact ih { sessionId := sid, directory := cwd, model := none, effort := none } rfl rfl hrs
        · exact ih { ctx with directory := cwd } hNoModel hNoEffort hrs
    | turnContext m e =>
      cases m with
      | none =>
        exact ih ctx hNoModel hNoEffort hrs
      | some mv =>
        have hempty : mv = "" := by
          by_cases hne : mv = ""
          · exact hne
          · exact absurd hne hr
        simp only [stepCodex, hempty, ne_eq, not_true_eq_false, ↓reduceIte]
        exact ih ctx hNoModel hNoEffort hrs
    | tokenCount =>
      simp only [stepCodex, hNoModel]
      exact ih ctx hNoModel hNoEffort hrs
    | unrelated =>
      exact ih ctx hNoModel hNoEffort hrs
    | malformed =>
      exact ih ctx hNoModel hNoEffort hrs

/-- Session change precludes stale attribution: after switching to a different
nonempty session ID, any `tokenCount` reached before a fresh nonempty
`turnContext` yields `.missingContext` rather than inheriting the old session's
model or effort. -/
theorem codex_session_change_precludes_stale_attribution
    (ctx : CodexContext) (newId : String) (cwd : Option String) (mid : List CodexRow)
    (hNonempty : newId ≠ "") (hDiff : newId ≠ ctx.sessionId)
    (hNoTurn : ∀ r ∈ mid, ¬ setsTurn r) :
    let ctx1 := (stepCodex ctx (.sessionMeta (some newId) cwd)).1
    let ctx2 := (runCodex ctx1 mid).1
    (stepCodex ctx2 .tokenCount).2 = .missingContext := by
  have h1 := codex_session_change_clears_turn ctx newId cwd hNonempty hDiff
  have hModel1 : (stepCodex ctx (.sessionMeta (some newId) cwd)).1.model = none := by
    rw [h1]
  have hEffort1 : (stepCodex ctx (.sessionMeta (some newId) cwd)).1.effort = none := by
    rw [h1]
  have h2 := codex_no_turn_preserves_empty_turn
    (stepCodex ctx (.sessionMeta (some newId) cwd)).1 mid hModel1 hEffort1 hNoTurn
  have hTok : ∀ c : CodexContext, c.model = none →
      (stepCodex c .tokenCount).2 = .missingContext := by
    intro c hc
    simp [stepCodex, hc]
  exact hTok _ h2.1

/-- Same, missing or empty session ID in `sessionMeta` retains session ID and
turn while replacing directory. -/
theorem codex_same_or_empty_id_preserves_turn (ctx : CodexContext)
    (id : Option String) (cwd : Option String)
    (hKeep : id = none ∨ id = some "" ∨ id = some ctx.sessionId) :
    stepCodex ctx (.sessionMeta id cwd) = ({ ctx with directory := cwd }, .contextUpdated) := by
  rcases hKeep with rfl | rfl | rfl <;> simp [stepCodex]

/-- Malformed and unrelated rows never mutate Codex context. -/
theorem codex_malformed_and_unrelated_preserve_context (ctx : CodexContext) :
    (stepCodex ctx .malformed).1 = ctx ∧ (stepCodex ctx .unrelated).1 = ctx := by
  simp [stepCodex]

/-- `turnContext` never alters `sessionId` or `directory`. -/
theorem codex_turn_preserves_session_and_directory (ctx : CodexContext)
    (m e : Option String) :
    (stepCodex ctx (.turnContext m e)).1.sessionId = ctx.sessionId ∧
    (stepCodex ctx (.turnContext m e)).1.directory = ctx.directory := by
  cases m with
  | none => simp [stepCodex]
  | some mv =>
    by_cases h : mv ≠ ""
    · simp [stepCodex, h]
    · simp [stepCodex, h]

/-! ### 5. Codex uncached input and checked primary token sum arithmetic -/

/-- Uncached input tokens over mathematical naturals (truncated subtraction). -/
def uncachedNat (input cached : Nat) : Nat := input - cached

/-- Fundamental conservation identity over naturals:
`uncached + cached = max(input, cached)`. -/
theorem uncachedNat_add_cached_eq_max (input cached : Nat) :
    uncachedNat input cached + cached = max input cached := by
  unfold uncachedNat
  omega

theorem uncachedNat_le_input (input cached : Nat) :
    uncachedNat input cached ≤ input := by
  unfold uncachedNat
  omega

theorem uncachedNat_eq_zero_iff (input cached : Nat) :
    uncachedNat input cached = 0 ↔ input ≤ cached := by
  unfold uncachedNat
  omega

/-- Fixed-width `UInt64` saturating subtraction matching production Odin code. -/
def uncachedU64 (input cached : UInt64) : UInt64 :=
  if cached ≤ input then input - cached else 0

/-- Exact correspondence between `UInt64` uncached subtraction and `Nat`. -/
theorem uncachedU64_toNat (input cached : UInt64) :
    (uncachedU64 input cached).toNat = uncachedNat input.toNat cached.toNat := by
  unfold uncachedU64 uncachedNat
  by_cases h : cached ≤ input
  · simp only [h, ite_true]
    exact UInt64.toNat_sub_of_le input cached h
  · have hlt : input.toNat < cached.toNat := by
      have : ¬ (cached.toNat ≤ input.toNat) := fun x => h (UInt64.le_iff_toNat_le.2 x)
      omega
    simp only [h, ite_false, UInt64.toNat_zero]
    omega

/-- Conservation over `UInt64` inputs in natural arithmetic: no wraparound even
when `cached > input` or at `UInt64.max`. -/
theorem uncachedU64_add_cached_eq_max (input cached : UInt64) :
    (uncachedU64 input cached).toNat + cached.toNat = max input.toNat cached.toNat := by
  rw [uncachedU64_toNat]
  exact uncachedNat_add_cached_eq_max input.toNat cached.toNat

def u64Bound : Nat := 18446744073709551616

def checkedAddU64 (a b : Nat) : Option Nat :=
  if a + b < u64Bound then some (a + b) else none

def checkedPrimarySum (inp out cc cr : Nat) : Option Nat :=
  match checkedAddU64 inp out with
  | none => none
  | some s1 =>
    match checkedAddU64 s1 cc with
    | none => none
    | some s2 => checkedAddU64 s2 cr

/-- Sequential checked `u64` addition of the four primary token counters succeeds
if and only if their mathematical sum fits strictly below `2^64`. -/
theorem checkedPrimarySum_some_iff (inp out cc cr s : Nat) :
    checkedPrimarySum inp out cc cr = some s ↔
      (inp + out + cc + cr < u64Bound ∧ s = inp + out + cc + cr) := by
  unfold checkedPrimarySum checkedAddU64
  by_cases h1 : inp + out < u64Bound
  · simp only [h1, ite_true]
    by_cases h2 : inp + out + cc < u64Bound
    · simp only [h2, ite_true]
      by_cases h3 : inp + out + cc + cr < u64Bound
      · simp only [h3, ite_true, Option.some.injEq]
        exact ⟨fun heq => ⟨trivial, heq.symm⟩, fun ⟨_, heq⟩ => heq.symm⟩
      · simp only [h3, ite_false]
        constructor <;> intro h <;> simp_all
    · simp only [h2, ite_false]
      constructor
      · intro h; contradiction
      · intro h; omega
  · simp only [h1, ite_false]
    constructor
    · intro h; contradiction
    · intro h; omega

/-- Codex's four primary counters sum to `max(input, cached) + output`. -/
theorem codex_primary_sum_eq (input cached output : Nat) :
    uncachedNat input cached + output + 0 + cached = max input cached + output := by
  have h := uncachedNat_add_cached_eq_max input cached
  omega

/-! ### 6. I3/I5 — Double-bank publication, rollback, and shadow restoration -/

structure ScannerState (Bank : Type) where
  committed  : Option Bank
  generation : Nat
  deriving DecidableEq, Repr

inductive RefreshOutcome (Bank Err : Type) where
  | ok (candidate : Bank)
  | err (error : Err)
  deriving DecidableEq, Repr

def commitRefresh (st : ScannerState Bank) (out : RefreshOutcome Bank Err) :
    ScannerState Bank × Option Err :=
  match out with
  | .ok cand => ({ committed := some cand, generation := st.generation + 1 }, none)
  | .err e => (st, some e)

/-- Rollback invariant (I3/I5): any failed refresh attempt leaves the committed
bank, checkpoints, reports, view and generation completely unchanged. -/
theorem rollback_preserves_committed_state (st : ScannerState Bank) (e : Err) :
    (commitRefresh st (.err e)).1 = st ∧ (commitRefresh st (.err e)).2 = some e := by
  simp [commitRefresh]

/-- Any sequence of failed attempts preserves the committed state identically. -/
theorem rollback_sequence_preserves_state (st : ScannerState Bank) (errs : List Err) :
    errs.foldl (fun s e => (commitRefresh s (.err e)).1) st = st := by
  induction errs with
  | nil => rfl
  | cons e rest ih =>
    simp only [List.foldl_cons, commitRefresh]
    exact ih

/-- A successful refresh swaps in the candidate bank and increments generation by 1. -/
theorem success_swaps_and_increments_generation (st : ScannerState Bank) (cand : Bank) :
    commitRefresh st (.ok cand) =
      ({ committed := some cand, generation := st.generation + 1 }, (none : Option Err)) := by
  rfl

/-- Shadow restoration (I3): when file 2 (`fileOrd = 1`) shadows file 1
(`fileOrd = 0`) for the same key, preserving file 1's local winner and re-merging
after file 2 is omitted restores file 1's candidate. -/
theorem shadow_restoration (src : Source) (c1 c2 : Candidate α)
    (hShadow : rankLe src c1 c2 = true) :
    mergeWinner src (reduceCandidates src [c1]) (reduceCandidates src [c2]) = some c2 ∧
      reduceCandidates src [c1] = some c1 := by
  simp [reduceCandidates, mergeWinner, pickWinner, hShadow]

/-! ### 7. Order-independent merge

`pickWinner` is commutative once two distinct candidates never share a stream
position, so reducing the files in either order yields the same winner. -/

private theorem rankLe_antisym_pos (src : Source) (x y : Candidate α)
    (hxy : rankLe src x y = true) (hyx : rankLe src y x = true) :
    posLe x y = true ∧ posLe y x = true := by
  cases src with
  | claude =>
    unfold rankLe at hxy hyx
    by_cases h1 : instLt x.ts y.ts = true
    · have h2 : instLt y.ts x.ts = false := by
        unfold instLt at h1 ⊢
        simp only [decide_eq_true_eq] at h1
        simp only [decide_eq_false_iff_not]
        omega
      simp [h1, h2] at hyx
    · by_cases h2 : instLt y.ts x.ts = true
      · simp [h1, h2] at hxy
      · simp [h1, h2] at hxy hyx
        exact ⟨hxy, hyx⟩
  | codex => exact ⟨hxy, hyx⟩
  | antigravity => exact ⟨hxy, hyx⟩

theorem pickWinner_comm (src : Source) (a b : Candidate α)
    (hd : posLe a b = true → posLe b a = true → a = b) :
    pickWinner src a b = pickWinner src b a := by
  unfold pickWinner
  by_cases hab : rankLe src a b = true
  · by_cases hba : rankLe src b a = true
    · obtain ⟨h1, h2⟩ := rankLe_antisym_pos src a b hab hba
      have := hd h1 h2
      subst this
      rfl
    · simp [hab, hba]
  · have hba : rankLe src b a = true := by
      rcases rankLe_total src a b with h | h
      · exact absurd h hab
      · exact h
    simp [hab, hba]

theorem mergeWinner_comm (src : Source) (o1 o2 : Option (Candidate α))
    (hd : ∀ a b, o1 = some a → o2 = some b →
      posLe a b = true → posLe b a = true → a = b) :
    mergeWinner src o1 o2 = mergeWinner src o2 o1 := by
  cases o1 with
  | none => cases o2 <;> simp [mergeWinner]
  | some a =>
    cases o2 with
    | none => simp [mergeWinner]
    | some b =>
      simp only [mergeWinner]
      rw [pickWinner_comm src a b (hd a b rfl rfl)]

/-- Swapping the two halves of a stream with distinct positions does not change
the winner: merge order never matters. -/
theorem reduceCandidates_swap (src : Source) (xs ys : List (Candidate α))
    (hDistinct : DistinctPositions (xs ++ ys)) :
    reduceCandidates src (xs ++ ys) = reduceCandidates src (ys ++ xs) := by
  have hSwap : DistinctPositions (ys ++ xs) := by
    intro x hx y hy
    apply hDistinct x _ y _
    · simp only [List.mem_append] at hx ⊢; exact hx.symm
    · simp only [List.mem_append] at hy ⊢; exact hy.symm
  rw [reduceCandidates_append src xs ys hDistinct, reduceCandidates_append src ys xs hSwap]
  apply mergeWinner_comm
  intro a b ha hb
  have ha' : a ∈ xs := reduceCandidates_mem src xs a ha
  have hb' : b ∈ ys := reduceCandidates_mem src ys b hb
  exact hDistinct a (List.mem_append_left ys ha') b (List.mem_append_right xs hb')

/-! ### 8. Identity index lookup and rehash

The open-addressed table is modelled by its probe-visible content: ordered
`(identity, localIdx)` entries. Every probe hit is confirmed by full identity
equality, so only entries (never slot positions) are observable. -/

abbrev Index := List (Nat × Nat)

def idxLookup : Index → Nat → Option Nat
  | [], _ => none
  | (k', i) :: rest, k => if k' = k then some i else idxLookup rest k

/-- `index_rehash`/`index_rebuild`: re-insert every local in order. -/
def idxBuild : Nat → List Nat → Index
  | _, [] => []
  | n, k :: ks => (k, n) :: idxBuild (n + 1) ks

/-- Insertion of a fresh identity (the scanner's local-winner admission): one
new entry for the appended local. -/
def idxInsert (t : Index) (k idx : Nat) : Index := t ++ [(k, idx)]

theorem idxLookup_append_none (t u : Index) (k : Nat) (h : idxLookup t k = none) :
    idxLookup (t ++ u) k = idxLookup u k := by
  induction t with
  | nil => rfl
  | cons e rest ih =>
    obtain ⟨k', i⟩ := e
    simp only [List.cons_append, idxLookup] at h ⊢
    by_cases hk : k' = k
    · simp [hk] at h
    · simp only [hk, ite_false] at h ⊢
      exact ih h

theorem idxLookup_append_some (t u : Index) (k i : Nat) (h : idxLookup t k = some i) :
    idxLookup (t ++ u) k = some i := by
  induction t with
  | nil => simp [idxLookup] at h
  | cons e rest ih =>
    obtain ⟨k', j⟩ := e
    simp only [List.cons_append, idxLookup] at h ⊢
    by_cases hk : k' = k
    · simpa [hk] using h
    · simp only [hk, ite_false] at h ⊢
      exact ih h

theorem idxLookup_insert_new (t : Index) (k idx : Nat) (h : idxLookup t k = none) :
    idxLookup (idxInsert t k idx) k = some idx := by
  unfold idxInsert
  rw [idxLookup_append_none t _ k h]
  simp [idxLookup]

theorem idxLookup_insert_other (t : Index) (k idx k' : Nat) (hne : k' ≠ k) :
    idxLookup (idxInsert t k idx) k' = idxLookup t k' := by
  unfold idxInsert
  cases hl : idxLookup t k' with
  | none =>
    rw [idxLookup_append_none t _ k' hl]
    simp [idxLookup, Ne.symm hne]
  | some i => exact idxLookup_append_some t _ k' i hl

theorem idxBuild_append (n : Nat) (xs : List Nat) (k : Nat) :
    idxBuild n (xs ++ [k]) = idxBuild n xs ++ [(k, n + xs.length)] := by
  induction xs generalizing n with
  | nil => simp [idxBuild]
  | cons x rest ih =>
    simp only [List.cons_append, idxBuild]
    rw [ih (n + 1)]
    have h : n + 1 + rest.length = n + (x :: rest).length := by simp; omega
    simp [h]

/-- Growth then rehash is content-identical to inserting incrementally, so a
rehash preserves every lookup. -/
theorem idxRehash_matches_insert (keys : List Nat) (k : Nat) :
    idxInsert (idxBuild 0 keys) k keys.length = idxBuild 0 (keys ++ [k]) := by
  unfold idxInsert
  rw [idxBuild_append]
  simp

theorem idxBuild_sound (keys : List Nat) (n k i : Nat)
    (h : idxLookup (idxBuild n keys) k = some i) :
    ∃ j, keys[j]? = some k ∧ i = n + j := by
  induction keys generalizing n i with
  | nil => simp [idxBuild, idxLookup] at h
  | cons x rest ih =>
    simp only [idxBuild, idxLookup] at h
    by_cases hx : x = k
    · simp only [hx, ite_true, Option.some.injEq] at h
      exact ⟨0, by simp [hx], by omega⟩
    · simp only [hx, ite_false] at h
      obtain ⟨j, hj, hi⟩ := ih (n + 1) i h
      exact ⟨j + 1, by simpa using hj, by omega⟩

theorem idxBuild_complete (keys : List Nat) (hnd : keys.Nodup) (n j k : Nat)
    (h : keys[j]? = some k) : idxLookup (idxBuild n keys) k = some (n + j) := by
  induction keys generalizing n j with
  | nil => simp at h
  | cons x rest ih =>
    simp only [idxBuild, idxLookup]
    cases j with
    | zero =>
      simp only [List.getElem?_cons_zero, Option.some.injEq] at h
      simp [h]
    | succ j =>
      simp only [List.getElem?_cons_succ] at h
      have hmem : k ∈ rest := List.mem_of_getElem? h
      have hnx : x ≠ k := fun hxk => (List.nodup_cons.mp hnd).1 (hxk ▸ hmem)
      simp only [hnx, ite_false]
      have := ih (List.nodup_cons.mp hnd).2 (n + 1) j h
      rw [this]
      congr 1
      omega

/-! ### 9. Two-bank commit with zero-clone `.Reuse` ownership move

A staged slot either owns a fresh heap token or borrows one from the published
bank. Ownership of borrowed tokens moves only at the commit swap. -/

inductive Slot where
  | owned (h : Nat)
  | borrowed (h : Nat)
  deriving DecidableEq, Repr

def Slot.tok : Slot → Nat
  | .owned h => h
  | .borrowed h => h

def ownedTokens : List Slot → List Nat
  | [] => []
  | .owned h :: r => h :: ownedTokens r
  | .borrowed _ :: r => ownedTokens r

def borrowedTokens : List Slot → List Nat
  | [] => []
  | .owned _ :: r => borrowedTokens r
  | .borrowed h :: r => h :: borrowedTokens r

def stagingTokens (st : List Slot) : List Nat := st.map Slot.tok

theorem mem_stagingTokens (st : List Slot) (h : Nat) :
    h ∈ stagingTokens st ↔ h ∈ ownedTokens st ∨ h ∈ borrowedTokens st := by
  induction st with
  | nil => simp [stagingTokens, ownedTokens, borrowedTokens]
  | cons s r ih =>
    have ih' : h ∈ r.map Slot.tok ↔ h ∈ ownedTokens r ∨ h ∈ borrowedTokens r := ih
    cases s with
    | owned h0 =>
      simp only [stagingTokens, List.map_cons, List.mem_cons, ownedTokens, borrowedTokens, Slot.tok]
      rw [ih']; exact or_assoc.symm
    | borrowed h0 =>
      simp only [stagingTokens, List.map_cons, List.mem_cons, ownedTokens, borrowedTokens, Slot.tok]
      rw [ih']; exact or_left_comm

/-- Well-formedness of a refresh attempt: borrowed tokens belong to the
published bank, freshly owned tokens do not. -/
structure BankWF (cur : List Nat) (st : List Slot) : Prop where
  borrowed_in_cur : ∀ h ∈ borrowedTokens st, h ∈ cur
  owned_fresh     : ∀ h ∈ ownedTokens st, h ∉ cur

/-- Failure: staging is freed (borrowed slots only drop their alias). The
published bank is returned unchanged. -/
def rollbackBanks (cur : List Nat) (st : List Slot) : List Nat × List Nat :=
  (cur, ownedTokens st)

/-- Commit: the staging tokens become the published bank; the old bank frees
every token that was not moved into it. -/
def commitBanks (cur : List Nat) (st : List Slot) : List Nat × List Nat :=
  (stagingTokens st, cur.filter (fun h => decide (h ∉ borrowedTokens st)))

theorem rollback_keeps_current_and_never_frees_it (cur : List Nat) (st : List Slot)
    (wf : BankWF cur st) :
    (rollbackBanks cur st).1 = cur ∧ ∀ h ∈ (rollbackBanks cur st).2, h ∉ cur := by
  exact ⟨rfl, wf.owned_fresh⟩

theorem commit_no_double_free (cur : List Nat) (st : List Slot) (wf : BankWF cur st) :
    ∀ h ∈ (commitBanks cur st).2, h ∉ (commitBanks cur st).1 := by
  intro h hf hn
  simp only [commitBanks, List.mem_filter, decide_eq_true_eq] at hf hn
  rcases (mem_stagingTokens st h).mp hn with ho | hb
  · exact wf.owned_fresh h ho hf.1
  · exact hf.2 hb

theorem commit_no_leak (cur : List Nat) (st : List Slot) :
    ∀ h ∈ cur, h ∈ (commitBanks cur st).2 ∨ h ∈ (commitBanks cur st).1 := by
  intro h hc
  simp only [commitBanks, List.mem_filter, decide_eq_true_eq]
  by_cases hb : h ∈ borrowedTokens st
  · right; exact (mem_stagingTokens st h).mpr (Or.inr hb)
  · left; exact ⟨hc, hb⟩

/-- Sequences of failed attempts never change the published bank (two-bank
form of `rollback_sequence_preserves_state`). -/
theorem rollback_sequence_banks (cur : List Nat) (sts : List (List Slot)) :
    sts.foldl (fun c st => (rollbackBanks c st).1) cur = cur := by
  induction sts with
  | nil => rfl
  | cons st rest ih => simpa [rollbackBanks] using ih

/-! ### 10. H4 post-read recheck soundness -/

def tailMatches (old new : List UInt8) (k : Nat) : Bool :=
  (new.drop (old.length - k)).take k == old.drop (old.length - k)

/-- Strict-growth acceptance: only an opted-in append-only file, strictly
larger, with a matching retained tail. -/
def acceptGrowth (eligible : Bool) (old new : List UInt8) (k : Nat) : Bool :=
  eligible && decide (old.length < new.length) && tailMatches old new k

def AppendOnly (old new : List UInt8) : Prop := ∃ extra, new = old ++ extra

theorem unqualified_growth_rejected (old new : List UInt8) (k : Nat) :
    acceptGrowth false old new k = false := by
  simp [acceptGrowth]

theorem accepted_append_only_keeps_scanned_prefix (old new : List UInt8)
    (hp : AppendOnly old new) : new.take old.length = old := by
  obtain ⟨extra, rfl⟩ := hp
  simp

/-- The opt-in is load-bearing: a matching tail does not certify the prefix. -/
theorem tail_match_does_not_imply_prefix :
    ∃ (old new : List UInt8) (k : Nat),
      acceptGrowth true old new k = true ∧ new.take old.length ≠ old :=
  ⟨[1, 2], [9, 2, 3], 1, by decide, by decide⟩

inductive RecheckDecision where
  | accept
  | changed
  | verifyTail
  deriving DecidableEq, Repr

/-- Pure post-read recheck decision, mirroring `recheck_decision` in
scanner.odin and `recheck` in model.qnt. -/
def recheckDecision (sameFile : Bool) (oldSize newSize : Nat)
    (stampsMatch eligible : Bool) : RecheckDecision :=
  if !sameFile || decide (newSize < oldSize) then .changed
  else if newSize = oldSize then (if stampsMatch then .accept else .changed)
  else if eligible then .verifyTail else .changed

theorem recheck_unqualified_growth_changed (sameFile : Bool) (o n : Nat) (st : Bool)
    (h : o < n) : recheckDecision sameFile o n st false = .changed := by
  have h1 : ¬ (n < o) := by omega
  have h2 : n ≠ o := by omega
  unfold recheckDecision
  simp [h1, h2]

theorem recheck_shrink_or_replacement_changed (sameFile : Bool) (o n : Nat) (st el : Bool)
    (h : !sameFile || decide (n < o)) : recheckDecision sameFile o n st el = .changed := by
  unfold recheckDecision
  simp [h]

theorem recheck_equal_size_needs_stamps (o : Nat) (el : Bool) :
    recheckDecision true o o true el = .accept ∧ recheckDecision true o o false el = .changed := by
  simp [recheckDecision]

theorem recheck_eligible_growth_verifies_tail (o n : Nat) (st : Bool) (h : o < n) :
    recheckDecision true o n st true = .verifyTail := by
  have h1 : ¬ (n < o) := by omega
  have h2 : n ≠ o := by omega
  unfold recheckDecision
  simp [h1, h2]

/-! ### 11. RFC3339 profile and JSON integer bounds -/

def isLeap (y : Nat) : Bool := y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)

def daysInMonth (y m : Nat) : Nat :=
  if m == 2 then (if isLeap y then 29 else 28)
  else if m == 4 || m == 6 || m == 9 || m == 11 then 30 else 31

def validCivil (y m d h mi s oh om : Nat) : Bool :=
  decide (1 ≤ m ∧ m ≤ 12 ∧ 1 ≤ d ∧ d ≤ daysInMonth y m ∧
    h ≤ 23 ∧ mi ≤ 59 ∧ s ≤ 59 ∧ oh ≤ 23 ∧ om ≤ 59)

theorem rfc3339_leap_vectors :
    validCivil 2024 2 29 23 59 59 23 59 = true ∧
    validCivil 2023 2 29 0 0 0 0 0 = false ∧
    validCivil 1900 2 29 0 0 0 0 0 = false ∧
    validCivil 2000 2 29 0 0 0 0 0 = true ∧
    validCivil 2024 1 1 23 59 60 0 0 = false ∧
    validCivil 2024 1 1 0 0 0 24 0 = false ∧
    validCivil 2024 1 1 0 0 0 0 60 = false := by
  decide

/-- Civil date to Unix seconds exactly as `parse_timestamp` computes it. -/
def civilDays (y m d : Int) : Int :=
  let year := if m ≤ 2 then y - 1 else y
  let era := year / 400
  let yoe := year - era * 400
  let mp := if m ≤ 2 then m + 9 else m - 3
  let doy := (153 * mp + 2) / 5 + d - 1
  let doe := yoe * 365 + yoe / 4 - yoe / 100 + doy
  era * 146097 + doe - 719468

def unixSecs (y m d h mi s off : Int) : Int :=
  civilDays y m d * 86400 + (h * 3600 + mi * 60 + s - off)

/-- Four-digit years with any accepted offset stay far inside `i64`. -/
theorem unixSecs_fits_i64 (y m d h mi s off : Int)
    (hy0 : 0 ≤ y) (hy1 : y ≤ 9999) (hm0 : 1 ≤ m) (hm1 : m ≤ 12)
    (hd0 : 1 ≤ d) (hd1 : d ≤ 31) (hh0 : 0 ≤ h) (hh1 : h ≤ 23)
    (hmi0 : 0 ≤ mi) (hmi1 : mi ≤ 59) (hs0 : 0 ≤ s) (hs1 : s ≤ 59)
    (ho0 : -86340 ≤ off) (ho1 : off ≤ 86340) :
    -9223372036854775808 ≤ unixSecs y m d h mi s off ∧
      unixSecs y m d h mi s off < 9223372036854775808 := by
  unfold unixSecs civilDays
  by_cases hm : m ≤ 2 <;> simp only [hm, ite_true, ite_false] <;> omega

def u64Max : Nat := 18446744073709551615

/-- The checked accumulate step of `json_unsigned_integer`. -/
def accumDigit (v d : Nat) : Option Nat :=
  if v > (u64Max - d) / 10 then none else some (v * 10 + d)

theorem accumDigit_some_iff (v d r : Nat) (hd : d < 10) :
    accumDigit v d = some r ↔ r = v * 10 + d ∧ v * 10 + d ≤ u64Max := by
  unfold accumDigit u64Max
  split <;> simp <;> omega

def parseDigits : Nat → List Nat → Option Nat
  | v, [] => some v
  | v, d :: ds => (accumDigit v d).bind (fun v' => parseDigits v' ds)

theorem parseDigits_le_max (ds : List Nat) (hd : ∀ d ∈ ds, d < 10) :
    ∀ v r, v ≤ u64Max → parseDigits v ds = some r → r ≤ u64Max := by
  induction ds with
  | nil => intro v r hv h; simp [parseDigits] at h; omega
  | cons d rest ih =>
    intro v r hv h
    simp only [parseDigits, Option.bind_eq_some_iff] at h
    obtain ⟨v', hv', hr⟩ := h
    have := (accumDigit_some_iff v d v' (hd d (List.mem_cons_self))).mp hv'
    exact ih (fun x hx => hd x (List.mem_cons_of_mem _ hx)) v' r (by rw [this.1]; exact this.2) hr

def digitsOf (s : String) : Option (List Nat) :=
  s.toList.mapM (fun c => if c.isDigit then some (c.toNat - 48) else none)

/-- `json_unsigned_integer`: nonempty, no leading zero, digits only (so no
sign, fraction or exponent), checked against the u64 maximum. -/
def jsonUnsigned (s : String) : Option Nat :=
  if s.isEmpty then none
  else if s.length > 1 && s.front == '0' then none
  else (digitsOf s).bind (parseDigits 0)

theorem json_unsigned_vectors :
    jsonUnsigned "18446744073709551615" = some u64Max ∧
    jsonUnsigned "18446744073709551616" = none ∧
    jsonUnsigned "1e3" = none ∧ jsonUnsigned "01" = none ∧
    jsonUnsigned "-1" = none ∧ jsonUnsigned "" = none ∧ jsonUnsigned "0" = some 0 := by
  decide

end UsageSources
