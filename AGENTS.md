# Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem
and implement the smallest change that satisfies it. Verify in the stages below.
Keep generated traces and binaries under .raven. Check in a minimized failing
trace under tests when it becomes a regression test.

Threads, `defer` cleanup, allocations and foreign callbacks follow the memory
safety rules of the odin-coding skill, with details in `.agents/odin-safety/GUIDE.md`.
Run `mise run verify:safety` after changing Odin code.

Compile checks and tests with `-o:none`. Use `-o:speed` only for the release
check (`ODIN_CHECK_RELEASE=1`), benchmarks and shipped binaries.
Take the modes from `scripts/check_modes.py`, never from a list in a script; `mise run verify:check-modes` enforces this.

Use the homebrew-release skill for Odin CLI archives, GitHub Releases for
Homebrew, tap formula updates and installation checks.
Build and publish macOS releases for Apple Silicon (arm64) only. Intel Macs
are unsupported.

Use the [Odin package design skill](.agents/skills/odin-package-design/SKILL.md)
for package boundaries. Keep runtime code independent of verification tooling.
Bootstrap Raven with `mise run build:cli`, then run
`mise exec -- bin/raven builds prepare --project .` and `mise exec -- bin/raven init`.
`mise run builds:prepare` runs that sequence. Use `mise run build:port-raven` and
`.raven/raven` for application checks. Run `mise run verify:formal` for the project
and `mise exec -- bin/raven verify --list` to inspect discovery.
Raven checks models with Veil and finds expected violations with the Rust
simulator (`raven quint refute`). `raven veil install --check` must report that
the shared installation is ready. Keep an explicit TLC gate only where Raven has
no verdict.

Use `python3 -B scripts/odin_paths.py --logical` to display paths through
the configured root, including `~/.builds` symlinks. The default form returns
the same directory with links resolved for tools that require it. Always
quote the result. Run checks directly in the current background job without
opening a terminal window or creating a `.command` launcher.

## When to verify

Check the idea early and the whole project once. Do not run the complete
`mise run test` after every change.

1. **Design.** For a new or changed state machine, write the Quint model and its
   invariant, simulate it, then model check it. For a verified algorithm, write
   the Lean theorem to be proved. Do this before writing the Odin code: a wrong
   model costs minutes here and a rewrite later.
2. **While coding.** Run `odin check` on the changed package, its own tests, and
   the safety or package checks of this file that apply.
3. **When a part is finished.** Run only the models and proofs of that part, and
   replay its traces against the real Odin code.
4. **Final version, before a merge or release.** Run the complete `mise run test`
   once. Repeat it if anything it checks changes afterwards; a change to prose
   alone needs no repeat.

An intermediate review runs the checks of the change, not the complete test. Name
the checks left for stage 4 in the report. If a change reaches shared code, also
run the tests of the packages that import it.

Use models and proofs where they pay off: several states, concurrency, recovery
after a crash, and calculations that must be exact. Plain commands, formatting
and configuration need ordinary tests only.
