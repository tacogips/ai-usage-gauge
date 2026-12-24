/-
  Formal specification and proofs for Dashboard Filter Persistence (`dashboard-filters-v1`).
  Covers grouping (Agents/Models/Machines), date range (Today/Days7/Days30),
  granularity (Daily/Min15/Hourly/Hour6), and sidebar fold state.
-/

namespace GaugeFilterPrefs

def FILTER_VERSION : Nat := 1

structure FilterPrefs where
  grouping      : Nat  -- 0 = Agents, 1 = Models, 2 = Machines, 3 = Directories, 4 = Efforts
  range         : Nat  -- 0 = Today, 1 = Days7, 2 = Days30
  granularity   : Nat  -- 0 = Daily, 1 = Min15, 2 = Hourly, 3 = Hour6
  sidebarFolded : Bool
  deriving DecidableEq, Repr

def defaultPrefs : FilterPrefs :=
  { grouping := 0, range := 1, granularity := 0, sidebarFolded := false }

def valid (f : FilterPrefs) : Bool :=
  decide (f.grouping < 5 ∧ f.range < 3 ∧ f.granularity < 4)

def encode (f : FilterPrefs) : Option (List Nat) :=
  if valid f then
    some [FILTER_VERSION, f.grouping, f.range, f.granularity, if f.sidebarFolded then 1 else 0]
  else
    none

def decode (bytes : List Nat) : Option FilterPrefs :=
  match bytes with
  | [v, g, r, gr, sf] =>
    if v == FILTER_VERSION && g < 5 && r < 3 && gr < 4 && sf <= 1 then
      some { grouping := g, range := r, granularity := gr, sidebarFolded := sf == 1 }
    else
      none
  | _ => none

-- Restore from optional disk bytes: valid record restores exact filters,
-- missing or damaged record falls back to defaultPrefs.
def restore (disk : Option (List Nat)) : FilterPrefs :=
  match disk with
  | none => defaultPrefs
  | some bs =>
    match decode bs with
    | some f => f
    | none => defaultPrefs

-- 1. Default preferences are always valid.
theorem valid_default : valid defaultPrefs = true := by
  decide

-- 2. Every decoded record is valid.
theorem decode_valid (bytes : List Nat) (f : FilterPrefs) (h : decode bytes = some f) :
    valid f = true := by
  match bytes with
  | [v, g, r, gr, sf] =>
    simp [decode] at h
    rcases h with ⟨⟨⟨⟨⟨_, hg⟩, hr⟩, hgr⟩, _⟩, rfl⟩
    simp [valid, hg, hr, hgr]
  | [] | [_] | [_, _] | [_, _, _] | [_, _, _, _] | _ :: _ :: _ :: _ :: _ :: _ :: _ =>
    simp [decode] at h

-- 3. Encode followed by decode is the exact identity on all valid FilterPrefs.
theorem encode_decode_roundtrip (f : FilterPrefs) (hv : valid f = true) :
    ∃ bs, encode f = some bs ∧ decode bs = some f := by
  cases f with
  | mk g r gr sf =>
    simp [valid] at hv
    rcases hv with ⟨hg, hr, hgr⟩
    cases sf
    · refine ⟨[FILTER_VERSION, g, r, gr, 0], ?_, ?_⟩
      · simp [encode, valid, hg, hr, hgr]
      · simp [decode, hg, hr, hgr]
    · refine ⟨[FILTER_VERSION, g, r, gr, 1], ?_, ?_⟩
      · simp [encode, valid, hg, hr, hgr]
      · simp [decode, hg, hr, hgr]

-- 4. Invalid preferences are never encoded.
theorem encode_invalid_none (f : FilterPrefs) (hv : valid f = false) :
    encode f = none := by
  simp [encode, hv]

-- 5. Wrong length is always rejected.
theorem decode_rejects_bad_len (bytes : List Nat) (hlen : bytes.length ≠ 5) :
    decode bytes = none := by
  match bytes with
  | [_, _, _, _, _] => exact absurd rfl hlen
  | [] | [_] | [_, _] | [_, _, _] | [_, _, _, _] | _ :: _ :: _ :: _ :: _ :: _ :: _ =>
    rfl

-- 6. Wrong version is always rejected.
theorem decode_rejects_bad_version (v g r gr sf : Nat) (hv : v ≠ FILTER_VERSION) :
    decode [v, g, r, gr, sf] = none := by
  simp [decode, hv]

-- 7. Out-of-range grouping, range, granularity, or sidebarFolded is always rejected.
theorem decode_rejects_bad_grouping (g r gr sf : Nat) (h : g ≥ 5) :
    decode [FILTER_VERSION, g, r, gr, sf] = none := by
  have hng : ¬(g < 5) := Nat.not_lt.mpr h
  simp [decode, hng]

theorem decode_rejects_bad_range (g r gr sf : Nat) (h : r ≥ 3) :
    decode [FILTER_VERSION, g, r, gr, sf] = none := by
  have hnr : ¬(r < 3) := Nat.not_lt.mpr h
  simp [decode, hnr]

theorem decode_rejects_bad_granularity (g r gr sf : Nat) (h : gr ≥ 4) :
    decode [FILTER_VERSION, g, r, gr, sf] = none := by
  have hngr : ¬(gr < 4) := Nat.not_lt.mpr h
  simp [decode, hngr]

theorem decode_rejects_bad_sidebar (g r gr sf : Nat) (h : sf > 1) :
    decode [FILTER_VERSION, g, r, gr, sf] = none := by
  have hnsf : ¬(sf ≤ 1) := Nat.not_le.mpr h
  simp [decode, hnsf]

-- 8. Restore always produces a valid FilterPrefs, even on missing or corrupt disk data.
theorem restore_always_valid (disk : Option (List Nat)) :
    valid (restore disk) = true := by
  cases disk with
  | none => exact valid_default
  | some bs =>
    simp [restore]
    cases h : decode bs with
    | none => exact valid_default
    | some f => exact decode_valid bs f h

-- 9. Committed save followed by restart restores the exact saved FilterPrefs.
theorem save_then_restart_roundtrip (f : FilterPrefs) (hv : valid f = true) :
    restore (encode f) = f := by
  rcases encode_decode_roundtrip f hv with ⟨bs, henc, hdec⟩
  simp [restore, henc, hdec]

-- 10. Window reopen preserves live FilterPrefs without resetting to defaults.
def reopen (live : FilterPrefs) : FilterPrefs := live

theorem reopen_preserves_filters (live : FilterPrefs) :
    reopen live = live := rfl

end GaugeFilterPrefs
