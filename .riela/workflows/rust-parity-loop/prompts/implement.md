# Implementation (Sonnet)

Implement the approved design in `docs/migration/rust-parity-design.md` (and fix any failures from `verify.py` or findings from Neon's review).

Rules:
- Follow `AGENTS.md` strictly.
- Respect `tests/ui_boundary.py` (never reference AppKit/Metal/NSMenu/etc. under `odin/`).
- Keep all code `-vet` clean and leak-free under `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
- Add unit tests for every new feature (custom model colors, directory display names, filter persistence, remote_ssh parser, etc.).
- Do NOT touch unrelated local edits in `odin/resident_app/neon_contract_test.odin` or `odin/resident_app/settings_test.odin`.
- After making changes, run the verification commands in `.riela/workflows/rust-parity-loop/verify.py` to be confident they pass.
