# Odin port review loop

Run from the repository root with the reference tree and pinned toolchain prepared.

```sh
riela workflow run usage-windows-loop --workflow-definition-dir .riela/workflows --output jsonl
python3 -B .riela/workflows/usage-windows-loop/routes.py
```

The second command runs isolated mock histories for approval, three kinds of
rework, and persistent rejection. Run only one live writer per checkout.
Use `--entry-step verify` after an existing implementation finishes. This
starts with real checks and keeps the earlier design and reports in place.

Astra designs. Neon can return the design to Astra. Muse Ember 1.1 implements,
tests, and handles failed checks or review findings. The command node saves
the latest result in `.raven/port-check.log`. Neon inspects the evidence
and the source. Only explicit approval reaches the terminal step. Require
both a completed run and `rootOutput.accepted == true`. The default execution
budget is 22 steps including retries with an eight-hour wall clock limit. On exhaustion, inspect the last log and
review before resuming. Infrastructure failures require separate diagnosis.

The workflow does not publish changes or launch the GUI.
