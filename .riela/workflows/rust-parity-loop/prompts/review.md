# Adversarial Implementation Review (Neon)

Review the implementation in the working tree (`git diff`) against `docs/migration/rust-parity-design.md`, `AGENTS.md`, `tests/ui_boundary.py`, and `rust-parity-loop.log` in the directory that `raven home` prints.

Verify:
1. All design items are faithfully implemented with clean error handling and zero memory leaks.
2. `rust-parity-loop.log` in the directory that `raven home` prints shows all boundary, Lean, Quint, Odin unit tests, and `mise run build:gauge-bundle` passing.
3. No regressions to native Gekko Metal rendering, stay-open popover, `MAX_CELLS = 1024`, or unrelated files (`odin/resident_app/neon_contract_test.odin`, `odin/resident_app/settings_test.odin`).

Return JSON with `{"when": {"approved": true|false}, "payload": {"findings": [...]}}`.
Approve only if everything is clean, verified, and production-ready.

Read the logs and repeat only what is missing, failed or outdated.
