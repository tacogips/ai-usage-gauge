# Design Review (Neon)

Review `docs/migration/rust-parity-design.md` against `AGENTS.md`, `tests/ui_boundary.py`, `MAX_CELLS = 1024`, Lean/Quint proof compatibility, and Rust reference `163980da7b7c6e8ac473dd12a56a056b564994a3`.

Check that:
- Every design item is concrete, minimal, memory-safe (no leaks under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), and respects package boundaries.
- Areas where Odin is already superior (native Gekko Metal renderer, stay-open popover, binary streaming cache) are preserved without regression.
- Verification tests and Lean/Quint invariants are explicitly specified.

Return JSON with `{"when": {"approved": true|false}, "payload": {"findings": [...]}}`.
Approve only when the design is complete, unambiguous, and safe to implement.
