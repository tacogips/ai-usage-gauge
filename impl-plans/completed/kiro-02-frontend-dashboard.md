# Plan kiro-02-frontend-dashboard: SolidJS Dashboard Kiro Support and Asset Rebuild

- **planId**: `kiro-02-frontend-dashboard`
- **dependsOn**: `[]`
- **writePaths**:
  - `frontend/src/api.ts`
  - `frontend/src/rateLimits.ts`
  - `frontend/src/RateLimitPanel.tsx`
  - `frontend/src/PieChartPanel.tsx`
  - `frontend/tests/rateLimits.test.ts`
  - `frontend/dist`
- **sharedPaths**: `[]`
- **artifactRoots**:
  - `frontend/dist`
- **designReferences**:
  - `design-docs/specs/design-subscription-rate-limits.md` ("SolidJS Dashboard Integration")

## Intent and Repository Context

Integrate Amazon Kiro (`provider: "kiro"`, `PieChartID: "kiroCredit"`, and optional `RateLimitCredits.resetsAt`) into the SolidJS dashboard (`frontend/`) and rebuild `frontend/dist/` so Tauri embeds the updated dashboard assets. Because TypeScript compiles independently of Rust and the wire contract is fixed in the accepted design, this plan runs in Wave 1 in parallel with `kiro-01-core-types-and-fetcher`.

Existing repository code to imitate:
- `frontend/src/api.ts:PieChartID`, `RateLimitCredits`, `ProviderRateLimits`.
- `frontend/src/rateLimits.ts:pieChartIds`, `isCreditChart`, `formatCredits`, `rateLimitWindowFor`, `rateLimitCreditsFor`, `formatResetCompact`.
- `frontend/src/RateLimitPanel.tsx:RateLimitPanel` (provider lines with compact usage + reset countdown + status label).
- `frontend/src/PieChartPanel.tsx:labels`, `shortLabels`, `VendorIcon` (inline SVG pattern used by Gemini).
- `frontend/tests/rateLimits.test.ts`: bun unit tests for selection normalization, credit mapping/formatting, and reset formatting.

## Non-Goals

- Do NOT modify `frontend/src/App.tsx`, `frontend/package.json`, `frontend/bun.lock`, `frontend/node_modules/`, or any Rust/doc files. (`App.tsx` already threads `PieChartID[]` and `RateLimitsResponse` generically.)
- Do NOT run `bun install` (dependencies in `frontend/node_modules/` are already installed).
- Do NOT touch `.agents/skills/apple-notarization-setup/SKILL.md` or `.agents/skills/macos-cask-release/SKILL.md`.
- Do NOT change Codex's balance-only credit formatting (`"62,500 credits left"`) or Claude's USD credit formatting (`"$12.34 / $50 used (25%)"`).

## Target Files, Symbols, and Contracts

1. **`frontend/src/api.ts`**:
   - Append `"kiroCredit"` to `PieChartID`:
     ```ts
     export type PieChartID = "budget" | "claude5h" | "claudeWeekly" | "claudeCredit" | "codex5h" | "codexWeekly" | "codexCredit" | "gemini5h" | "geminiWeekly" | "kiroCredit";
     ```
   - Add optional `resetsAt?: string | null;` to `RateLimitCredits`.
   - Append `"kiro"` to `ProviderRateLimits["provider"]`:
     ```ts
     provider: "claude" | "codex" | "gemini" | "kiro";
     ```

2. **`frontend/src/rateLimits.ts`**:
   - Append `"kiroCredit"` to `pieChartIds` in canonical position 10.
   - Update `isCreditChart(id: PieChartID)` to return `true` for `"claudeCredit" | "codexCredit" | "kiroCredit"`.
   - Note that `rateLimitWindowFor` already resolves `id.replace(/(5h|Weekly|Credit)$/, "")`, which maps `"kiroCredit"` -> `"kiro"`.
   - Update `formatCredits(credits: RateLimitCredits)` for `credits.unit === "credits"`:
     - When `credits.used != null && credits.limit != null`, format:
       `${credits.used.toLocaleString("en-US", { maximumFractionDigits: 2 })} / ${credits.limit.toLocaleString("en-US", { maximumFractionDigits: 2 })} credits${percent ? ` (${percent})` : ""}`.
     - Otherwise preserve the existing balance-only / fallback branch (`${credits.balance.toLocaleString("en-US", { maximumFractionDigits: 2 })} credits left` or `"available"`).

3. **`frontend/src/RateLimitPanel.tsx`**:
   - Refactor the provider list to support credit-only providers cleanly (each provider declares its ordered `[label, PieChartID][]` items):
     - Claude Code: `[["Weekly", "claudeWeekly"], ["5h", "claude5h"], ["Credit", "claudeCredit"]]`
     - Codex: `[["Weekly", "codexWeekly"], ["5h", "codex5h"], ["Credit", "codexCredit"]]`
     - Gemini: `[["Weekly", "geminiWeekly"], ["5h", "gemini5h"]]`
     - Kiro: `[["Credit", "kiroCredit"]]`
   - For each selected item, resolve its reset timestamp as `data().window?.resetsAt ?? (isCreditChart(id) ? rateLimitCreditsFor(id, props.response()).credits?.resetsAt : undefined)` and render `<span class="rate-limit-reset">{formatResetCompact(resetsAt, now())}</span>` when present.

4. **`frontend/src/PieChartPanel.tsx`**:
   - Add `kiroCredit: "Kiro credit"` to `labels`.
   - Add `kiroCredit: "Credit"` to `shortLabels`.
   - In `VendorIcon`, add an explicit `if (props.id.startsWith("kiro"))` branch (before the Gemini default SVG) returning a crisp 36x36 inline `<svg class="pie-toggle-icon" viewBox="0 0 36 36" aria-hidden="true">` with `fill="currentColor"` representing Kiro's distinctive rounded ghost silhouette (matching the Tauri tray icon).

5. **`frontend/tests/rateLimits.test.ts`**:
   - Add deterministic tests for `"kiroCredit"` and Kiro credits while keeping all existing tests passing.

6. **`frontend/dist`**:
   - Rebuilt via `cd frontend && bun run build` so `src-tauri` embeds the updated frontend bundle.

## Key Invariants and Pitfalls

- **VendorIcon fallback bug**: `PieChartPanel.tsx:VendorIcon` previously fell through to the Gemini 4-point star for any ID not starting with `"claude"`, `"codex"`, or `"budget"`. An explicit `props.id.startsWith("kiro")` branch is required before the Gemini fallback.
- **Credit-only provider rendering**: `RateLimitPanel.tsx` previously assumed every provider has `weekly` and `five` windows (`selected(weekly, five, credit)`). Ensure Kiro renders when only `"kiroCredit"` is selected and displays its `credits.resetsAt` countdown.
- **No `appMarkupGuards.test.ts` regressions**: do not alter `App.tsx` or break existing markup guards.
- **No emojis** in labels, comments, or tests.

## Test Cases (`frontend/tests/rateLimits.test.ts`)

- `normalizePieCharts(["kiroCredit", "claude5h", "kiroCredit"])` -> `["claude5h", "kiroCredit"]`.
- `isCreditChart("kiroCredit")` -> `true`.
- `rateLimitCreditsFor("kiroCredit", responseWithKiro)` -> returns Kiro's `credits` (including `resetsAt`) and `provider.provider === "kiro"`.
- `formatCredits({ unit: "credits", enabled: true, unlimited: false, used: 0.25, limit: 1928, balance: 1927.75, usedPercent: 0 })` -> `"0.25 / 1,928 credits (0%)"`.
- `formatCredits({ unit: "credits", enabled: true, unlimited: false, used: 500, limit: 1928, balance: 1428, usedPercent: 25.93 })` -> `"500 / 1,928 credits (26%)"`.
- `creditFraction({ unit: "credits", enabled: true, unlimited: false, used: 500, limit: 1928, usedPercent: 25.93 })` -> `0.2593`.
- Existing Codex balance-only test (`{ unit: "credits", enabled: true, unlimited: false, balance: 62500 }`) -> still `"62,500 credits left"`.

## Verification Commands and Acceptance Criteria

```bash
cd frontend && bun run check
cd frontend && bun test
cd frontend && bun run build
```

Done when:
- All three commands exit `0` with zero TypeScript errors and all bun unit tests passing (including `appMarkupGuards.test.ts` and new Kiro tests).
- `frontend/dist/index.html` and compiled JS assets are regenerated cleanly.

## Progress Log

Record progress only in this worker's own progress note; read each target file fresh before editing, verify pre/post content hashes to detect drift, never modify `impl-plans/active/` or run concurrent git operations, and keep all edits strictly within `writePaths`.

### Implementation progress (2026-12-02)

- Implemented Kiro wire types, credit-only provider display and reset countdown, credit formatting, chart selection, labels, and SVG icon.
- Added deterministic Kiro credit tests; retained existing Codex and Claude formatting coverage.
- `cd frontend && bun run check`: exit 0; `cd frontend && bun test`: exit 0, 147 passed; `cd frontend && bun run build`: exit 0 and regenerated `frontend/dist`. Complete logs are in `tmp/kiro-usage-20261202/kiro-02-frontend-dashboard/`.
- Implementation acceptance criteria met on the shared working tree. Independent review and final integration remain downstream.
