# Decisions & Scope Notes: v0.9.0 Pure GPUI Migration (`../emaki`)

Date: 2026-12-11
Source: Step 3 Design Review (`GPUI-DESIGN-01` .. `GPUI-DESIGN-05`) on `design-docs/specs/design-pure-gpui-migration.md`.

## Decision 1: Clean-Checkout Linux CI Provisioning for Sibling `../emaki` Path Dependency (`GPUI-DESIGN-01`)

- **Context**: The accepted v0.9.0 requirement mandates `emaki-gpui = { path = "../emaki/crates/emaki-gpui" }` in the workspace and keeping `cargo test --locked --workspace` passing. Because Cargo loads every workspace member manifest and resolves all path dependencies before filtering by `-p ai-usage-core -p ai-usage-cli`, `.github/workflows/linux-amd64-build.yml` cannot resolve `Cargo.lock` from a single-repo checkout of `ai-usage-gauge` alone.
- **Selected Design**:
  1. Update `.github/workflows/linux-amd64-build.yml` Rust toolchain from `1.98.1` to `1.100.0` (matching `mise.toml` and `emaki-gpui`'s `rust-version = "1.100"`).
  2. Check out `ai-usage-gauge` into `${{ github.workspace }}/ai-usage-gauge` and check out `tacogips/emaki` at the exact pinned commit SHA matching `Cargo.lock` (baseline `4153547fcbb444fc787ddab77b59d562a441f6bc`) into `${{ github.workspace }}/emaki`.
  3. Build browser assets in `ai-usage-gauge/frontend`, run `cargo test --locked -p ai-usage-core -p ai-usage-cli`, `cargo build --locked --release -p ai-usage-cli --target x86_64-unknown-linux-gnu`, and `scripts/smoke-dashboard.sh --port 18083 --binary dist/linux-amd64/bin/ai-usage-gauge --installed-assets` from `working-directory: ai-usage-gauge` (so Linux compiles only headless packages), stage the archive at `ai-usage-gauge/dist/ai-usage-gauge-linux-amd64.tar.gz`, and point `actions/upload-artifact` to `ai-usage-gauge/dist/ai-usage-gauge-linux-amd64.tar.gz` with `if-no-files-found: error`.
- **Open Credential Prerequisite (if `tacogips/emaki` is private)**:
  - If `https://github.com/tacogips/emaki` is public, `actions/checkout` requires no credentials.
  - If `https://github.com/tacogips/emaki` is private, GitHub Actions requires configuring a read-only fine-grained PAT or deploy key secret (e.g., `EMAKI_READ_TOKEN`) on the `ai-usage-gauge` repository to execute the sibling checkout in CI. If granting CI read access to `tacogips/emaki` is not desired, an explicit future scope decision would be required to either move `crates/ai-usage-app` to a separate workspace manifest or publish/vendor `emaki-gpui` (both of which diverge from the current v0.9.0 path-dependency + `--workspace` gate).
- **Status**: Resolved in design (`design-docs/specs/design-pure-gpui-migration.md`); repository visibility / optional `EMAKI_READ_TOKEN` secret confirmation noted for CI rollout.
