# Implementation Plan: `plan-login-and-build`

- **planId**: `plan-login-and-build`
- **planPath**: `impl-plans/active/plan-login-and-build.md`
- **dependsOn**: `[]`
- **designReference**: `design-docs/specs/design-odin-audit-resolution.md` (§1, §2.6, §3.5, §5.1 item 6)
- **writePaths**:
  - `scripts/gauge_native_stage.py`
  - `tests/login/Login.lean`
- **sharedPaths**: `[]`

## 1. Intent & Context

Deliver two independent non-Odin leaf fixes in Wave 1 (keeping Wave 1 100% self-verifiable with zero uncompiled Odin files; `odin/gauge_app/app/login_darwin.odin` and `login_test.odin` are owned and verified in Wave 5 `plan-gauge-app-host`):
1. **P1 (`scripts/gauge_native_stage.py:103`)**: Add `-o:speed` to the production macOS app bundle `odin build` command (eliminating 4–12× performance penalty from default `-o:minimal`).
2. **Wave 4 Drift #6 (`tests/login/Login.lean:19-23,50-53,116-120`)**: Reconcile `Login.lean` with `login_darwin.odin` by decoupling `got` and `rb` so the `got != rb` (`.unconfirmed`) branch is reachable, matching `login_darwin.odin`'s return of readback `rb` on error/unconfirmed, and modeling signed/negative OS status codes (`Int`, including `-1`).

## 2. Explicit Non-Goals & Forbidden Edits

- Do NOT edit `odin/gauge_app/app/login_darwin.odin` or `odin/gauge_app/app/login_test.odin` (owned and compiled/tested in Wave 5 `plan-gauge-app-host`).
- Do NOT run `odin build odin/gauge_app/app` or full `mise run verify:login` during Wave 1 while sibling Wave 1 plans are editing `usage_sources`/`usage_windows` (full `mise run verify:login` runs in Wave 5 `plan-gauge-app-host`).
- Do NOT touch `odin/gauge_app/app/main.odin`, `tests/login/verify.py`, or `mise.toml`.

## 3. Exact File-Level Changes & Contracts

1. **`scripts/gauge_native_stage.py:103-106`**:
   - Add `"-o:speed"` to the production `odin build` argv list for the staged app bundle.
2. **`tests/login/Login.lean`**:
   - Decouple `got` (result of `set`) and `rb` (subsequent readback) in `request` parameters so `got != rb` is a reachable input producing `.unconfirmed` rather than dead code.
   - Update `rejection_preserves` and error/unconfirmed return modeling so `request` returns the readback `rb` (matching `login_darwin.odin:63-91`), while proving that an unconfirmed/failed request never reports confirmed success.
   - Change `mapStatus` domain from `Nat` to `Int` so negative OS status values (e.g., `-1`) are represented and mapped accurately to `.unavailable`.
   - Zero `sorry`, zero `admit`, zero custom axioms.

## 4. Existing Patterns to Imitate

- `scripts/gauge_bundle.py` / `tests/login/verify.py` for `-o:speed` flag conventions.
- `tests/login/Login.lean` and `tests/login/login.qnt` for existing launch-at-login decision vocabulary.

## 5. Key Pitfalls & Invariants

- Preserve `tests/login/guard.py` constraints (fakes only; no live OS login-item mutations in tests).
- Ensure every theorem in `tests/login/Login.lean` remains non-vacuous and passes `.raven/raven lean prove` axiom audit.
- Keep `scripts/gauge_native_stage.py` compatible with `tests/gauge_bundle.py` (which tests bundle staging and failure handling).

## 6. Test Cases to Add

- `Login.lean`: reachable `.unconfirmed` witness where `apiOk = true` and `got != rb` -> returns `(.unconfirmed, rb)`; `mapStatus (-1) = .unavailable`.
- `scripts/gauge_native_stage.py`: verify `"-o:speed"` is present in build command and syntax compiles cleanly.

## 7. Verification Commands & Expected Evidence

Run in foreground from repository root (scoped strictly to `writePaths` so Wave 1 siblings are never disturbed):
1. `.raven/raven lean prove tests/login/Login.lean` -> exit `0`, zero `sorry`/custom axioms.
2. `.raven/raven quint check tests/login/login.qnt` and `quint test tests/login/login.qnt --backend rust --match 'Test$'` -> exit `0`.
3. `python3 -B tests/login/guard.py` -> exit `0`.
4. `python3 -B -m py_compile scripts/gauge_native_stage.py` and `grep -q -- '-o:speed' scripts/gauge_native_stage.py` -> exit `0`.
(Full `odin test odin/gauge_app/app` and `mise run verify:login` run in Wave 5 `plan-gauge-app-host` once all upstream packages settle.)

## 8. Completion Criteria & Progress Tracking

- All 4 scoped verification commands exit `0`; `git diff` touches only `writePaths`; outcomes recorded in worker progress log.
