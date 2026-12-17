# Vendored `usage_windows` copy

This directory is a verbatim copy of the production (non-test) sources of
`odin/usage_windows` (`bigint`, `blocks`, `buckets`, `calendar`,
`dashboard`, `decimal`, `filter`, `instant`, `rolling`, `scalar`, `sort`,
`totals`, `types`), with exactly one mechanical change: the three
`@(raven_checked)` attribute lines in `scalar.odin` are removed (and the
header comment adjusted).

Reason: the stock verification gate (`scripts/migration/verify.py`, which
this stage may not modify) runs plain `odin test odin/usage_snapshot` and
rebuilds the Quint replay runner with plain `odin build`, neither of which
passes `-custom-attribute:raven_checked,raven_wrap`. Importing
`odin/usage_windows` directly therefore fails to compile under the gate
with `Unknown attribute element name 'raven_checked'`. The vendored copy
keeps identical algorithms and types (package name unchanged) while
compiling with no special flags; the `*_fits` guards that backed the
checked annotations remain and are still tested by callers.

To refresh: re-copy the production files from `odin/usage_windows`, strip
`@(raven_checked)` lines again, and re-run `odin/usage_snapshot/check.py`.

Stage 3 (gauge_app) rename: the package clause is `usage_snapshot_windows`,
not `usage_windows`. Odin rejects two same-named packages in one program,
and the resident entry must link this copy together with the production
`odin/usage_windows` (via resident_app/tray_model/dashboard_scene). All
imports already alias this package as W, so the rename is mechanical and
algorithm-neutral; the drift audit strips package-clause lines.
