# Codex quota from local usage files

Pass a Codex JSONL session file with `--codex`. During each normal refresh
the worker reads quota observations from the same stream it already scans.
It does not start a CLI or make a network request. `--rate-limits` continues
to select a separate JSON cache for every provider. The file is read only
when `--rate-limits` names it (or the user approved it during setup);
a `rate-limits.json` that merely sits in the state directory is ignored.

Only a complete Codex token_count message can supply an observation.
A null info field can accompany a valid quota without a billable event.
The window duration determines its identity. 300 minutes is five hours
and 10080 minutes is a week. Keep zero and exhaustion distinct from missing
data. Opposite windows with the same duration are ambiguous and the
observation is ignored. A single observation supplies all visible windows.

A file retains its latest observation alongside the scanner cursor.
Replacement or removal drops that state. The selected log candidate is
the latest timestamp across the enabled files. The cache wins ties at
second precision. Candidates more than 60 seconds ahead of the refresh
clock are ineligible. The renderer marks data older than 300 seconds
or past a known reset as stale. This feature does not discover other
sessions or aggregate independent accounts.

Run `mise run verify:codex-quota` for Lean ordering proofs, Quint replay,
field validation, partial-line handling, incremental refresh and truncation.
Run `mise run verify:dashboard-panels` to check the live cache-to-log switch.
Synthetic cached remaining quota starts at 83%. A newer token_count row
changes that to 64% on the reopened window. Local spend is checked
independently.
