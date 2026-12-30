# Settings resize publication

Status is proposed. Implementation waits for Neon approval. The base is `4ccccd8`.

## Evidence

The reported run is the `-o:none` native Budget fixture. It stopped at step 10 with stage `resize complete`, 17 ticks, 14 ready ticks and 12 of 12 GPU frames submitted and completed.

The design author could not read `budget-native.log`. The `.raven` link resolves outside the directories this session may read. Everything below comes from source and the reported summary. No build or test ran. The failing assertion is not yet identified.

### Lost assertion message

Gekko `tick_trampoline` sets `runtime.default_context()` before the fixture tick. The driver therefore runs without the test runner logger. A failed `testing.expect` there returns false, prints nothing to the test report and closes the window. Only the later step count assertion reports.

Step 10 has no stage updates. Its stage still reads `resize complete` for any of its failures.

### Resize order

| Order | Event | Effect |
| --- | --- | --- |
| 1 | `resize_content_by` calls `setContentSize` | Live view bounds change |
| 2 | `windowDidResize:` | Gekko marks metrics stale and requests display |
| 3 | A later frame cycle | Gekko publishes metrics and `h_resize` runs |

Only step 3 revokes Settings input in `resident_app`. A fixture tick or `ordinary_turn` can run between steps 1 and 3. `settings_submitted` then compares the candidate with the old `settings_w` and `settings_h`. It accepts queued accessibility presses, mailbox keys, pointer input and keyboard activation against geometry the window no longer has. A busy machine can make this order more likely.

This is a production defect by source reading. It does not depend on the fixture.

### Fit with the reported failure

The likely path is as follows. Step 9 queues a press and resizes. The next tick calls `do_next` before the frame cycle. The host receives the press and saves. The panel change clears the accessibility tree. Step 9 sees small bounds and no controls, so it passes for the wrong reason. Step 10 then finds one extra dispatch and a changed epoch.

This path is a hypothesis. Reproduce it before any production edit.

### Weak fixture checks

- Step 10 waits for any newer GPU submission. An older frame in flight can satisfy that wait. The check named "submitted small frame" may not see a small frame.
- Step 10 clears feedback just before its own drain. The `feedback_len` check cannot see a save made by an earlier tick. It is valid for its own drain only.

These are oracle defects. They are separate from the production defect and need their own fix.

## Contract

Published size is `settings_w` and `settings_h` as written by `h_resize`. Live size is the current bounds of the view from the public `win.native_view`. Gekko builds metrics from the same bounds, so exact comparison is correct.

1. Settings input is accepted only when live size equals published size and a matching submitted frame exists.
2. The first observation of a mismatch revokes the submitted frame before any input is delivered.
3. Revocation clears pressed targets, the accessibility tree, `settings_visible`, the candidate and the mailbox panel keys. It advances `settings_geometry`.
4. `h_resize` and the mismatch path share one revocation procedure.
5. Recovery needs a new submitted frame at the current size. Revoked input is never replayed.
6. A frame below `SETTINGS_MIN_WIDTH` or `SETTINGS_MIN_HEIGHT` exposes no controls and delivers nothing.
7. A notification that does not change the size revokes nothing. Accepted presses survive identical repaints as before.

A resize away and back with no drain in between leaves the submitted geometry correct. A press queued before it may still be delivered.

## Production change

The change is in `odin/resident_app/dashboard.odin`.

- Add a pure decision that compares published and live size. A non-finite live size is a mismatch.
- In `settings_submitted`, apply the size check after the existing lifecycle guards and before candidate promotion. On a mismatch, revoke whenever any revocable Settings interaction state is present, specifically `settings_visible`, `settings_candidate.sequence != 0`, `ax_visible`, `mb.panel_key_count > 0`, `usage_pressed != 0` or `settings_pressed != .None`. Return false on mismatch.
- The unsubmitted draft branch of `h_key` also requires matching sizes. Because draft keys are never queued during a mismatch, revoking on mismatch clears stale pre-resize draft keys without erasing post-resize draft text.
- A missing native view is a mismatch in production builds. Headless tests use an explicit `ODIN_TEST` live size seam. Zero `Window` fakes keep their current behavior through that seam.

No Gekko or other dependency change is needed. Do not read `Window.metrics_stale` or other window fields. Scale changes without a size change stay with the existing publication path and are outside this fix.

## Fixture and diagnostics

Edits are limited to `budget_fixture_darwin.odin` and `budget_fixture_test.odin`.

- Capture `context.logger` on entry to `budget_fixture_attempt`. Restore only the logger around both driver events. The allocator does not change. Put the call in one helper so a headless test can prove delivery from a default context.
- Set a distinct stage before each assertion in steps 9 to 14.
- Each of those failures reports the step, stage, live size, published size, submitted size, `win.current_metrics`, geometry, visibility, accessibility generation, pending keys, dispatch count, epoch, feedback text and GPU snapshot.
- At steps 9 and 12, call `budget_fixture_next` immediately after the resize, in the same tick. Assert that bounds already changed, controls are gone, dispatch and epoch are unchanged and the saved record is unchanged. This forces the race without relying on window server speed.
- Keep the later asynchronous path and every existing assertion.
- At steps 10 and 13, wait until the submitted size equals the live small size before checking. This is a stricter condition than the current one. The 20 second timeout does not change.
- At steps 11 and 14, assert that recovery produced no dispatch before any new press.

If bounds have not changed when `resize_content_by` returns, the premise is wrong. Stop and revise this design.

## Proof, model and replay

| Artifact | Content |
| --- | --- |
| `proofs/SettingsGeometry.lean` | A transition with published size, live size, frame visibility and queued input. Prove that delivery implies equal sizes, that a mismatch empties the queue, and that nothing is delivered again before a new submission. Emit decision vectors |
| `model/settings_geometry.qnt` | Resize, publish, submit, queue and drain in any order. Invariant states that no input is delivered at mismatched or undersized geometry, or after revocation |
| Directed witnesses | Drain before publish, pointer key before resize, unsubmitted draft key before resize, recovery after enlarge, identical repaint keeping a press, resize away and back |
| Odin replay | Each witness drives the production decision and `do_next` with the live size seam. It must not import `quint-odin`. It decodes ITF JSON with `core:encoding/json` or reads decoded steps prepared by `check.py`, runs under a dedicated replay stage, and reports its trace and step counts |

All paths in the table are under `odin/resident_app`. Add the verification stages to `odin/resident_app/check.py`, which `verify:resident-app` already runs. `mise.toml` and the test aggregate stay unchanged.

- Register `odin/resident_app/proofs/SettingsGeometry.lean` in `tests/test_lean_inventory.py` under `GATES`, mapped to `odin/resident_app/check.py` as a `proof` entry.
- Run `.raven/raven lean prove` and `.raven/raven lean audit-file axioms` on `odin/resident_app/proofs/SettingsGeometry.lean`, then check the emitted decision vectors.
- Run standalone Quint checks on `odin/resident_app/model/settings_geometry.qnt` in `check.py`, covering `quint typecheck`, directed `quint test --backend rust`, random `quint run --backend rust`, and model checking with `quint verify --backend tlc`.
- Exclude the `odin/resident_app` replay `*_test.odin` file from `check.py`'s default `discover_tests` app suite, alongside `SMOKE_FILES`, so `test-app-debug` and `test-app-speed` do not run a build-define-gated no-op. Run it only in the dedicated replay stage, where a missing trace or a zero trace or step count fails the stage.

The control removes the mismatch revocation in a mirrored tree. Both the headless regression and the replay must then fail on their own assertions, not on a compile error.

## Acceptance

Work in this order and record complete logs.

| Step | Required result |
| --- | --- |
| Restore the logger and add diagnostics only | The native failure names its exact assertion |
| Add the immediate drain and headless regression on unchanged production | Both fail for dispatch at stale geometry |
| Apply the production change | Both pass |
| Headless cases | Queued accessibility press, queued mailbox key, unsubmitted draft key, pointer down and up, first mouse and Space across a resize deliver nothing. Each works again after a new frame. Both axes are covered |
| Native fixture | Passes with `-o:none` and `-o:speed`, with bad memory fatal and all current steps including reopen |
| Proof, model, replay and control | All pass and the control fails as intended |
| Workflow verification node | `verify:menu-usage` and `verify:resident-app` pass |

The headless regression belongs in `budget_accessibility_test.odin`, so both verification tasks run it.

If the diagnostic run names an assertion this mechanism cannot explain, return to Neon before changing production. One passing native run does not replace the forced interleaving test. No blind retry, longer timeout, dropped assertion or skipped mode is acceptable.
