# Riela migration queue

Run provider ingestion, snapshots, resident application wiring and dashboard
composition and storage in order. With an existing resident application and the Gekko
appearance API pinned, run the surface stage separately in its own checkout
with `sh scripts/migration/start.sh --surface-only`. This does not certify
the upstream resident implementation. Merge only after both reviews.

The composition gate runs the production resident window test under Metal
validation in debug and optimized builds, checks the child status, and
requires one explicit success line and the single-test summary. The package
also supplies the pure Lean and Quint decisions and their Odin replay.
Use `mise exec -- python -B scripts/migration/verify.py dashboard_surface --strict`
to rerun the gate after building Raven. Strict checks print a private log path
on stderr and leave the workflow's last verification log intact.
Start with a fresh checkout, pinned submodules and full history.

Run from the repository root.

```sh
sh scripts/migration/start.sh
```

The queue holds a checkout lock and records one JSONL log per session
under .raven/usage-migration. A rejected design goes back to Astra.
Riela 0.3.15 runs implementation and revisions with Muse Ember 1.1
(`muse-agent`, `muse-ember-1.1`). Install the Muse CLI and sign in before
starting the queue. A separate Ember step writes independent tests. Neon reviews the code.
Only a completed session with a positive acceptance result advances.
An explicitly failed session is retried after a minute. Cancellation
or a missing final event requires inspection of the existing session.
Check the log and live process before any restart. There is no automatic
commit, merge or deployment. The coordinator verifies each candidate
against the current migration branch and integrates it separately.

## Evidence for a run

The queue checks both evidence tables against the Rust commit in
`scripts/migration_inventory.py` after acquiring the lock. Fetch main if
that commit is absent in a single-branch checkout. Each invocation exports
a fresh reference tree under .raven/usage-migration and logs its commit and
directory. Retries share that tree. Review the stage report against
[the migration plan](../../docs/migration/README.md) and keep uncovered
cases open even after the three ingestion stages pass.

When changing workers on an existing checkout, wait for the prior job to
finish or stop at the transition to verification. Check the approved design
and proof against their reviewed revision, then run
`mise exec -- python -B scripts/migration/ingest.py --recheck-sources`.
The checkout lock still applies. The first source job starts with real
verification. Failed checks go to Ember. Snapshot and application stages
start with their own design reviews as usual.

## Storage

Run `sh scripts/migration/start.sh --storage-only` in a fresh checkout with
the reviewed resident and dashboard code. This stage tests crash recovery,
cache invalidation and preference retention against generated data. Recheck
with `mise exec -- python -B scripts/migration/verify.py usage_storage --strict`
after building the pinned Raven CLI. The verifier builds and tests the
application entry point in debug and optimized modes.
