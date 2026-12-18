package usage_storage

// Pure commit decisions, shared by the live store paths below and by
// the Quint replay driver (odin/usage_storage/replay). These mirror
// proofs/Verified.lean (`decidePrefsSave`, `decideIndexInstall`) and
// model.qnt; check.py differential-tests all three.

Revision :: struct {
	present: bool,
	serial:  u64,
	digest:  [32]u8,
}

Prefs_Decision :: enum u8 { None, Replace, Conflict, Frozen, Exhausted }

// decide_prefs_save: a protected (present) file is replaced only from
// the exact expected revision; only Missing (absent expected AND
// absent current) supplies the absent revision; a post-rename sync
// freeze blocks every further write until reopen; serial max is
// exhausted (never wraps).
decide_prefs_save :: proc(expected: Revision, current: Revision, frozen: bool) -> Prefs_Decision {
	if frozen { return .Frozen }
	if expected.present {
		if !current.present || current.serial != expected.serial || current.digest != expected.digest {
			return .Conflict
		}
	} else {
		if current.present { return .Conflict }
	}
	if current.present && current.serial >= max(u64) { return .Exhausted }
	return .Replace
}

// decide_index_install: exact one-shot fencing. The stage ticket must
// equal the live ticket, epochs must match, the job must be neither
// canceled nor stopping, the base revision must still be current and
// the store must not be frozen. Anchor for the stale-epoch mutation
// control: `stage_epoch == live_epoch` check below.
decide_index_install :: proc(
	stage_ticket, live_ticket: u64,
	stage_epoch, live_epoch: u64,
	canceled, stopping: bool,
	stage_base_present: bool, stage_base_serial: u64,
	current_present: bool, current_serial: u64,
	frozen: bool,
) -> bool {
	if frozen || canceled || stopping { return false }
	if stage_ticket == 0 || stage_ticket != live_ticket { return false }
	if stage_epoch == 0 || stage_epoch != live_epoch { return false }
	if stage_base_present != current_present { return false }
	if stage_base_present && stage_base_serial != current_serial { return false }
	return true
}

// checked successor for serials/tickets: zero is reserved (absent),
// max(u64) is exhausted. Returns 0 on exhaustion.
checked_succ :: proc(x: u64) -> u64 {
	if x == max(u64) { return 0 }
	return x + 1
}

// Envelope layout bounds (Verified.lean validEnvelopeLayout): header
// 32 bytes, payload, 32-byte digest footer, no trailing bytes.
HEADER_BYTES :: 32
FOOTER_BYTES :: 32

valid_envelope_layout :: proc(file_size, payload_len: u64) -> bool {
	if payload_len > max(u64) - HEADER_BYTES - FOOTER_BYTES { return false }
	return file_size == HEADER_BYTES + payload_len + FOOTER_BYTES
}

// merge_field: Defaults < stored < explicitly-present CLI
// (Verified.lean mergeField_*). kind: 0 default, 1 stored, 2 cli.
merge_field :: proc(has_cli: bool, has_stored: bool) -> u8 {
	if has_cli { return 2 }
	if has_stored { return 1 }
	return 0
}
