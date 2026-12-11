# GPUI-02: Frontend Tauri Dependency and Legacy IPC Removal

**Plan ID**: `gpui-02-frontend-tauri-removal`
**Status**: In Progress (implementation complete; review pending)
**Design Reference**: `design-docs/specs/design-pure-gpui-migration.md#build-frontend-cleanup-packaging-and-release-changes`, `design-docs/specs/architecture.md#target-boundaries`
**Wave**: 1 (parallel with `gpui-01-workspace-and-app-scaffold`)
**Depends On**: None

## Purpose and Context

Complete the Tauri removal boundary inside `frontend/` (`GPUI-DESIGN-05`) by removing `@tauri-apps/api` and the obsolete `desktopTransport.ts` (`dashboard_request`) adapter while preserving the SolidJS browser dashboard served by `ai-usage-gauge serve` over standard browser `fetch()`.

## Non-Goals

- Do NOT modify any Rust files, `Cargo.toml`, `Cargo.lock`, `mise.toml`, or `scripts/` (owned by sibling/later plans).
- Do NOT change dashboard UI behavior, routes, timeout semantics, or `X-AI-Usage-Gauge-Mutation: 1` authentication headers in `frontend/src/api.ts`.
- Do NOT remove `frontend/` or disable `ai-usage-gauge serve` browser support.

## Target Files and Contracts

- `frontend/package.json`: remove `"@tauri-apps/api": "^2"` from `dependencies`.
- `frontend/bun.lock` (and remove obsolete `frontend/bun.lockb` if Bun 1.4.4 maintains text `bun.lock` exclusively, or update lockfiles cleanly via `bun install`): regenerate lockfile with zero `@tauri-apps/api` entries so `bun install --frozen-lockfile` succeeds cleanly.
- `frontend/src/desktopTransport.ts`: delete file.
- `frontend/tests/desktopTransport.test.ts`: delete file.
- `frontend/src/api.ts`:
  - Remove `import { dashboardFetch } from "./desktopTransport";`.
  - Replace `await dashboardFetch(path, { ...init, signal: controller.signal })` in `requestJSON` with standard browser `await fetch(path, { ...init, signal: controller.signal })`.
  - Preserve `AbortController` caller-signal propagation, timeout cancellation (`DashboardRequestTimeoutError`), non-OK JSON error parsing (`DashboardRequestError`), `204` handling, and `mutationJSON` setting `X-AI-Usage-Gauge-Mutation: 1` and `Content-Type: application/json`.

## Existing Code to Imitate

- `frontend/src/api.ts:requestJSON` and `mutationJSON` for exact error/timeout/header contracts.
- `frontend/tests/api.test.ts` for fetch mocking and cancellation/error assertions.

## Key Pitfalls and Invariants

- Make sure `bun install` followed by `bun install --frozen-lockfile` succeeds without modifying `frontend/bun.lock` a second time (CI runs `bun install --frozen-lockfile`).
- Do NOT leave any stale `@tauri-apps/api`, `isTauri`, `desktopTransport`, `dashboardFetch`, or `dashboard_request` string anywhere in `frontend/package.json`, `frontend/bun.lock`, `frontend/src/`, or `frontend/tests/`.
- `frontend/node_modules` and `frontend/dist` are declared in `artifactRoots` (and `writePaths`) because `bun install` and `bun run build` mutate them.

## Test Cases and Verification

- Test cases:
  - Existing `frontend/tests/api.test.ts` and all remaining `frontend/tests/*.test.ts` pass against direct `fetch()`.
  - Typecheck (`bun run check`) and production build (`bun run build`) succeed with zero `@tauri-apps/api` references.
- Verification commands:
  - `test ! -e frontend/src/desktopTransport.ts && test ! -e frontend/tests/desktopTransport.test.ts` (exit 0)
  - `rg -n '@tauri-apps/api|dashboard_request|desktopTransport|dashboardFetch' frontend/package.json frontend/bun.lock frontend/src frontend/tests; test $? -eq 1` (zero matches)
  - `cd frontend && bun install --frozen-lockfile && bun run check && bun test && bun run build` (exit 0)

## Completion Criteria

- [x] `@tauri-apps/api` is absent from `frontend/package.json` and `frontend/bun.lock`.
- [x] `frontend/src/desktopTransport.ts` and `frontend/tests/desktopTransport.test.ts` are deleted.
- [x] `frontend/src/api.ts` uses standard browser `fetch()` exclusively while preserving abort/timeout/mutation-header behavior.
- [x] `bun install --frozen-lockfile`, `bun run check`, `bun test`, and `bun run build` all exit 0.

## Progress Log

- 2026-12-11: Plan created.

- 2026-12-11: Removed the Tauri frontend dependency, binary lockfile and IPC transport; switched requests to browser fetch. Frozen install, typecheck, 144 tests and production build passed. Formal review and integration remain pending.
