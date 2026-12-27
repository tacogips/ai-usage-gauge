# User QA: System monitor defaults

Context: `design-docs/specs/design-system-monitor.md`. Q1–Q5 each have a default that the implementation uses until the user decides otherwise. Q6 is a scope amendment with **no default**: it needs explicit approval before the affected plan is dispatched.

1. **Q1: Default visibility.** Default `system-monitor-v1 = 0b001001`: the CPU and Memory popover rows are on, and the menu bar strip gauges are off. The issue asks for live popover rows, and adding strip items without asking would change every existing user's menu bar. Consequence: with the default, the app samples once per second while it runs. Turning all six toggles off (with the dashboard System panel collapsed or closed) stops sampling.
2. **Q2: Popover-open query in Gekko.** Gekko `status_item` does not expose whether the popover is open. With enabled popover rows, the tray republishes (`si.update`) whenever the projected output changes: a percentage, a GiB tenth of used memory, or a swap value, even while the popover is closed. Byte-identical output never republishes. Default: **no Gekko change**. Measure the cost after implementation. A later, separately approved Gekko extension (`popover_is_open(h) -> bool`) could limit updates to the open popover.
3. **Q3: Definition of memory "used".** Default: Activity Monitor style (app + wired + compressed). Alternative: btm style (total − available). The dashboard shows every component either way.
4. **Q4: Per-process list (btm process table).** Default: out of scope for this release.
5. **Q5: Menu bar fill for AI-usage items (revision 4).** The strip percentage now shows the remaining rate (design §8.4). Default: the pie, credit and Budget disc **fill also shows the remaining share**, so the icon reads like the dropdown bar, full when unused. Alternative: keep the fill on used and flip only the label. The design rejects that because one icon would show two opposite quantities. With no budget set, the empty disc (`unset`) and the `unknown` placeholder are unchanged.
6. **Q6: Scope amendment A-S5-1 for the Settings wave (revision 12, session 5). Needs explicit approval; there is no default.** The effective input limits `plan-sysmon-resident-settings` (1B) to `usage.odin`, `settings_layout.odin`, `system_ids_test.odin` and `system_settings_test.odin`. The amendment adds exactly four files, none of which 1A writes:
   - `odin/resident_app/settings.odin`, for the `CPU`/`Memory` labels and the help-text position;
   - `odin/resident_app/types.odin`, for the single line `PANEL_MAX_LABELS :: 72`;
   - `odin/resident_app/settings_test.odin` and `odin/resident_app/usage_keyboard_test.odin`, for expectations only.

   Reason (design §21, D24): the four listed files cannot produce the Settings rows required by §7. Without the amendment the rows have no labels, the help text overlaps the CPU row at 960×720, the 65th and 66th labels are silently dropped, and the focused tests `usage_grid`, `usage_keyboard_navigation` and `budget_submitted_pointer_and_keyboard` fail.

   Visible consequence if approved: the help line under the menu-bar grid is hidden at the default 960×720 size and shows again from 738 pt of height, because the existing rule needs 24 pt below the last visible row.

   Effect on the workflow:
   - Until the user approves, 1B is **not dispatched** (`scopeAmendment.approved == false`). 1A runs on its own.
   - Wave 2 (gauge-app) waits for 1B.
   - If declined, 1B is recorded as `blocked-awaiting-scope-approval`. It is not shipped with a reduced scope or weakened gates.
   - Answer: approve or decline A-S5-1.

   **Answer (session 6, 2026-12-27): APPROVED (`approved: true`).** The effective `workflowInput` of execution `opus-terra-design-and-implement-review-loop-session-6` explicitly approves A-S5-1 and authorizes exactly the four paths above in 1B `writePaths`. Design §21 dispatch rule applies unchanged: a checkpoint amendment sets `scopeAmendment.approved` to `true` and appends exactly these four paths to `writePaths` in `impl-plans/active/plan-sysmon-resident-settings.md` and `impl-plans/active/sysmon-cpu-mem-20261227-dispatch.json`. It also records the `orchestration-changes.txt` lines. After that, 1B dispatches once the wave-0 baseline has been captured.
7. **Q7: Scope amendment A-S7-1 for the one `verify:safety` finding in `odin/tray_host` (session 7, 2026-12-27). Needs explicit approval; there is no default.** `mise run verify:safety` (an intake acceptance signal and an AGENTS.md rule) exits 1 at HEAD `20e3d72` with 8 findings. The checker rules came from template commit `9e1c38a`, and none of the findings comes from this session's changes (`tmp/sysmon-cpu-mem-20261227/reconcile/verify-safety-baseline-compare.log`: IDENTICAL_FINDINGS). The checkpoint amendment (integration-review INT-S7-02) moves the 7 findings in `odin/gauge_app/` into `plan-sysmon-gauge-app`. The 8th finding is `odin/tray_host/consumer/main.odin:63 DEFER-RESULT` ("assigning `code` in a defer does not change the returned value"). It sits in `odin/tray_host`, which the session-7 `workflowInput` declares read-only.
   - Option (a), **approve A-S7-1**: add exactly `odin/tray_host/consumer/main.odin` to `plan-sysmon-gauge-app` `writePaths`. The fix makes a failed `th.invalidate` change the exit code without assigning `code` inside a defer. No other `odin/tray_host` file changes.
   - Option (b), **waive**: record exactly this one finding as an accepted baseline for session 7. `afterGaugeApp` step 1 then passes when `check.py` reports only this line, and the remaining `verify:safety` steps (`test_check.py`, `odin check src`, the safety examples) are run separately and pass.
   - Until the user answers, the worker never edits `odin/tray_host/**` (`scopeAmendment.approved == false`). `afterGaugeApp` step 1 stays blocked and Step 8 (archive and commit) does not start. The other gauge-app work proceeds.
   - Answer: approve A-S7-1, or waive the finding.
