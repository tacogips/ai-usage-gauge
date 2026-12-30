# Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem,
implement the smallest change that satisfies it, then run `mise run test`.
Keep generated traces and binaries out of the checkout. Check in a minimized failing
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
Bootstrap Raven with `mise run builds:prepare`. The binary is `bin/raven`, which
`mise exec -- raven` finds. Run `mise run verify:formal` for the project and
`mise exec -- raven verify --list` to inspect the plan.

## Models

- What must hold: `mise exec -- raven quint verify MODEL --invariant NAME`. What must be
  violated, a witness or a mutant: `mise exec -- raven quint refute MODEL NAME`.
- Exit 0 is the expected verdict, 1 the opposite, 2 usage, 3 no verdict. Exit 3 is never
  a pass. A changed verdict is a finding: report it, do not adjust the model.
- At most two heavy searches at once, three minutes each.
- Exhaustive checks belong in `raven.json`. `tests/test_formal_plan.py` lists them.
- `raven veil install --check` must say `ready`. Installing Veil is a step of the machine,
  not of this project. Do not set RAVEN_VEIL_HOME here.

## Fewer runs

- While coding: `odin check` and the tests of the changed package.
- Part finished: only its models and proofs, with `mise exec -- raven verify PATH`.
- Review: read the logs. Repeat only what is missing, failed or outdated.
- Same inputs, options and Raven commit already passed: reuse the result.
- Complete test suite: once, before the merge.

## Output

Write disposable files to `$RAVEN_RUN_DIR` below `raven builds run -- PROGRAM`.
Write lasting output to the directory that `raven home --create` prints. Python
scripts take both from `scripts/raven_paths.py`. Quote the path.
In a checkout with old `.raven` links run `bin/raven builds unlink` once.

Use `python3 -B scripts/odin_paths.py --logical` to display paths through
the configured root, including `~/.builds` symlinks. The default form returns
the same directory with links resolved for tools that require it. Always
quote the result. Run checks directly in the current background job without
opening a terminal window or creating a `.command` launcher.
