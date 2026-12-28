# Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem,
implement the smallest change that satisfies it, then run `mise run test`.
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
Use the standalone Quint CLI with the Rust simulator and TLC for model checking.

Use `python3 -B scripts/odin_paths.py --logical` to display paths through
the configured root, including `~/.builds` symlinks. The default form returns
the same directory with links resolved for tools that require it. Always
quote the result. Run checks directly in the current background job without
opening a terminal window or creating a `.command` launcher.
