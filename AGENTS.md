# Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem,
implement the smallest change that satisfies it, then run `mise run test`.
Keep generated traces and binaries under .raven. Check in a minimized failing
trace under tests when it becomes a regression test.

Use the homebrew-release skill for Odin CLI archives, GitHub Releases for
Homebrew, tap formula updates and installation checks.

Use the [Odin package design skill](.agents/skills/odin-package-design/SKILL.md)
for package boundaries. Keep runtime code independent of verification tooling.
Use `mise run build:port-raven` and `.raven/raven` for application checks.
Use the standalone Quint CLI with the Rust simulator and TLC for model checking.

Use `python3 -B scripts/odin_paths.py --logical` to display paths through
the configured root, including `~/.builds` symlinks. The default form returns
the same directory with links resolved for tools that require it. Always
quote the result. Run checks directly in the current background job without
opening a terminal window or creating a `.command` launcher.

Checks compile unoptimized. Only the release check, `mise run test:release` (`ODIN_CHECK_RELEASE=1`), adds `-o:speed`.
Take the modes from `scripts/check_modes.py`, never from a list in a script; `mise run verify:check-modes` enforces this.
