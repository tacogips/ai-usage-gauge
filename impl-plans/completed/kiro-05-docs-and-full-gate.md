# Plan kiro-05-docs-and-full-gate: User Documentation, Live Kiro Verification, and Full Workspace Gate

- **planId**: `kiro-05-docs-and-full-gate`
- **dependsOn**: `["kiro-01-core-types-and-fetcher", "kiro-02-frontend-dashboard", "kiro-03-cli-rate-limits", "kiro-04-tauri-tray-and-icons", "kiro-06-core-file-length-splits"]`
- **writePaths**:
  - `README.md`
  - `llms.txt`
  - `frontend/dist`
  - `target`
- **sharedPaths**: `[]`
- **artifactRoots**:
  - `frontend/dist`
  - `target`
- **designReferences**:
  - `design-docs/specs/design-subscription-rate-limits.md` ("Verification and Rollout Contract (Amazon Kiro)")
  - `design-docs/specs/architecture.md`
  - `design-docs/specs/command.md`

## Intent and Repository Context

Update user-facing documentation (`README.md` and `llms.txt`) to accurately document Amazon Kiro (`kiro-cli`) subscription usage support across the core library, CLI, macOS menu-bar tray app, and SolidJS dashboard, then run the full workspace verification gate (rustfmt, clippy, workspace tests, frontend check/test/build, Rust file line-count check, emoji check, and live `kiro-cli 3.8.0` verification on this machine without exposing credentials).

Existing repository code/docs to imitate:
- `README.md`: top summary, FAQ, Overview, "Subscription usage and display controls" (data sources, credit formatting, menu-bar/dashboard controls, illustrative `GET /api/rate-limits` JSON example), and CLI commands section.
- `llms.txt`: concise machine-readable overview and key facts matching `README.md`.

## Non-Goals

- Do NOT modify any Rust source/test files or TypeScript source/test files in this plan (if a workspace gate uncovers a defect in an earlier plan's files, report it as a blocker/finding rather than silently editing unowned paths).
- Do NOT touch, revert, stage, or commit `.agents/skills/apple-notarization-setup/SKILL.md` or `.agents/skills/macos-cask-release/SKILL.md`.
- Do NOT run `git commit` or `git push` (workflow finalization performs the single local commit on `main` after review).
- Do NOT print, read, log, or embed any credentials or tokens from `~/.kiro` or `~/Library/Application Support/kiro-cli` in logs, docs, or output.
- Do NOT use emojis anywhere in `README.md`, `llms.txt`, or command output.

## Target Files, Symbols, and Contracts

1. **`README.md`**:
   - Update top summary, "What it shows" table, FAQ, and Overview to include Amazon Kiro (`kiro-cli`) alongside Claude Code, Codex (ChatGPT), and Gemini (Antigravity CLI) for subscription usage (noting Kiro reports monthly covered plan credits and reset date via `kiro-cli`, while token/cost history scanning remains Claude Code, Codex, and Antigravity).
   - Update **Subscription usage and display controls**:
     - Document Kiro credit display (covered plan credits used/limit/percent and reset date, e.g. `0.25 / 1,928 credits (0%)`, plus graceful handling of bonus/trial and add-on credits).
     - Document Kiro data source: invokes local `kiro-cli` (`kiro-cli chat --v2 --no-interactive "/usage"`, with fallback for older CLIs) in an isolated temp directory with bounded timeout, sending no LLM prompts and never reading or storing credentials from `~/.kiro` or `~/Library/Application Support/kiro-cli`.
     - Document the 60-second throttle for Kiro, persisted stale fallback (`~/.local/ai-usage-gauge/rate-limits.json`, mode `0600`) with reset-boundary expiry across startup, throttled reuse, and fallback, and cross-process locked updates.
     - Document `Kiro credit` (`kiroCredit`) in the dashboard's **Subscription usage** panel and in the macOS menu bar's **Usage icons** and **Ratio text** submenus (template Kiro icon filling bottom to top).
     - Add a synthetic `"kiro"` provider entry to the illustrative `GET /api/rate-limits` JSON example (using synthetic values only, never real user data).
   - Document `ai-usage-gauge rate-limits [--json]` and `ai-usage-gauge client dashboard rate-limits` in the CLI section.

2. **`llms.txt`**:
   - Update the summary and key facts to include Amazon Kiro (`kiro-cli`) covered plan credits, menu-bar Kiro icon/fill, dashboard `kiroCredit` chart, and CLI `rate-limits` command, keeping the file concise and emoji-free.

3. **`frontend/dist`**:
   - Re-verified via `cd frontend && bun run build` during the full gate.

## Key Invariants and Pitfalls

- **Synthetic examples only**: never copy real live account numbers or session details into `README.md` or `llms.txt`; use clean synthetic examples.
- **Live verification safety**: when running `cargo run --locked -p ai-usage-cli -- rate-limits --json` on this machine, verify only the structured JSON schema (`"provider": "kiro"`, `"status": "ok"`, non-null `"planType"`, numeric `"credits"` fields, `"resetsAt"` present, and zero credential/token strings in output); never inspect `~/.kiro` or `~/Library/Application Support/kiro-cli`.
- **Pre-existing skill files**: confirm `git status --short` leaves `.agents/skills/apple-notarization-setup/SKILL.md` and `.agents/skills/macos-cask-release/SKILL.md` untouched.

## Verification Commands and Acceptance Criteria

Run all verification commands in the foreground:

```bash
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace
cd frontend && bun run check && bun test && bun run build
cargo run --locked -p ai-usage-cli -- rate-limits --json
git ls-files --cached --others --exclude-standard -z -- '*.rs' | xargs -0 wc -l | awk '$2 != "total" && $1 >= 1000 { print; failed = 1 } END { exit failed }'
rg -n '[\p{Extended_Pictographic}]' README.md llms.txt design-docs/specs/design-subscription-rate-limits.md design-docs/specs/architecture.md design-docs/specs/command.md crates/ai-usage-core/src/rate_limits/kiro.rs src-tauri/src/tray_runtime.rs; test $? -eq 1
git status --short
```

Done when:
- `cargo fmt --all -- --check`, `cargo clippy --locked --workspace --all-targets -- -D warnings`, and `cargo test --locked --workspace` all exit `0`.
- `frontend` typecheck (`bun run check`), tests (`bun test`), and build (`bun run build`) all exit `0`.
- Live `ai-usage-gauge rate-limits --json` exits `0` and includes `"provider": "kiro"` with `"status": "ok"`, parsed `planType`, `credits` (`unit: "credits"`), and `resetsAt`, with zero credentials or tokens emitted.
- The workspace-wide Rust file-length scan (`git ls-files --cached --others --exclude-standard -z -- '*.rs' | xargs -0 wc -l | awk '$2 != "total" && $1 >= 1000 { print; failed = 1 } END { exit failed }'`) exits `0` with zero violations across all Rust files in the repository.
- Emoji scan returns exit `1` (zero matches).
- `git status --short` shows only intended feature/doc/plan files plus the two untouched pre-existing modified skill files.

## Amendment 2026-12-02 (blocked-wave-scope-or-contract, round 1)

- Authorized the repository's configured default Cargo output directory `target` (gitignored via `.gitignore`) in `writePaths` and `artifactRoots`, replacing `tmp/cargo-target/kiro-05-docs-and-full-gate`.
- Removed `CARGO_TARGET_DIR` redirection from the verification commands so Cargo writes directly to `target`. Never stage or commit `target/`.

## Progress Log

Record progress only in this worker's own progress note; read each target file fresh before editing, verify pre/post content hashes to detect drift, never modify `impl-plans/active/` or run concurrent git operations, and keep all edits strictly within `writePaths`.

- 2026-12-02: Updated README.md and llms.txt for Kiro subscription credits, local CLI collection, expiry, display controls, and CLI commands. Rebuilt frontend/dist.
- Implementation gates passed: workspace fmt, clippy, 167 Rust tests, frontend check, 147 tests and build, live Kiro JSON schema check, workspace Rust length scan, and emoji scan. Sanitized evidence is under `tmp/kiro-usage-20261202/kiro-05-docs-and-full-gate/`.
- Formal integrity and adversarial reviews, integration review, and local commit remain downstream.
