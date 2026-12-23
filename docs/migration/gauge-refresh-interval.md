# Refresh interval contract

Design for `40f2d76`, approved and implemented. The verify step has not run yet.
New tests are in `refresh_contract_test.odin` in each of the three packages.
`general_title` now takes a caller-owned label buffer.

## Invariant

Follow `odin/gauge_app/design.md` and `proofs/Verified.lean` in that package.
`validRefreshSecs` accepts whole seconds from 1 through 3600 inclusive.
The default is 60. From valid settings, an omitted interval preserves the
current value. A rejected edit leaves the entire applied record unchanged
as in `applySettingsPatch_all_or_none`. Zero is never a valid interval.

## Current path and proposed change

1. Headless `gauge_app` owns the rule. In `types.odin` name
   `DEFAULT_REFRESH_SECS = 60`, `MIN_REFRESH_SECS = 1` and
   `MAX_REFRESH_SECS = 3600`. Use the default in `default_settings` and
   `config.odin`. Use one private inclusive check after `parse_u32` in
   CLI and edited panel input, in `settings.odin` for a supplied patch,
   and in `prefs.odin` before narrowing and after decoding. Format the
   panel error from the bounds into existing owned storage.
2. The host in `gauge_app/app` restores saved settings over defaults.
   `live_from_saved` overlays explicit CLI values for this launch.
   `panel_open` seeds draft text from live settings. Apply commits only
   edited fields to saved settings. General reset in `app/usage.odin`
   already reads the gauge default and checks both live and saved values.
   Keep that path and the separate tray action unchanged.
3. The host imports both packages. Neither imports the other. Gauge uses
   `usage_snapshot/windows` while resident uses `usage_windows` and
   `tray_model`. None is a shared interval owner. Have `panel_to_resident`
   copy the three gauge values into trailing scalar fields of the existing
   `Settings_Panel`. Keep `app_next`'s live `refresh_secs` and draft text
   distinct. Include the fields in `panel_changed`. No new import, public
   helper, schema, retained pointer or mutable global is needed.
4. In resident `usage.odin` use the supplied default for enabled, checked
   and both title widths. In `settings.odin` format the hint from the
   supplied bounds with comma grouping. Keep text alive through label
   consumption. For old panels with omitted policy only, retain the
   existing resident default symbol and fixed hint as display fallbacks.
   Never compare a zero live value to a missing zero default. This preserves
   existing callers without giving resident a validation role.

Keep changes local to these paths and tests. Preserve active host and core
work on draft reopening, panel attempts, worker ownership and deadlines.
Leave cadence, lifecycle, pricing, budgets, quota, dashboards, plans and
generated files untouched.

## Acceptance after approval

Use synthetic offline fixtures and literal expectations independent of
production constants, formatters and defaults. Extend tests selected by
the pinned runners. Check actual execution in their logs.

| Path | Required observations |
| --- | --- |
| CLI | Omission yields 60 with `has_refresh=false`. Explicit 60 sets it. Accept 1, 0001, 30 and 3600. Reject missing, empty, signed, spaced, fractional, alphabetic, 0, 3601, 4294967295, 4294967296 and over ten digits with `.Refresh`. Duplicate flag gives `.Usage`. |
| Panel and patch | Open at 60, edit through real keys, apply 1, 30, 60 and 3600. Preserve unedited fields and pending text on reopen. Empty, malformed, 0 and 3601 give `Refresh interval must be 1-3600 seconds` and no commit. Test direct patches at both endpoints and reject 0, 3601 and maximum u32 with `.Interval`, including a valid sibling edit to detect partial application. |
| Storage | Keep `settings-v1`, version 1, exactly ten bytes. Assert full literal records and decode independently. Bytes 4–5 for 1, 60 and 3600 are hex `01 00`, `3c 00` and `10 0e`. Reject 0 and 3601 both ways with `.Refresh`, reject oversized input before narrowing and leave decode destination intact. |
| Host | Missing record starts at 60 without writing. Saved 30 wins on omission. Explicit 60 wins live only. An unrelated edit must preserve saved 30. Invoke the reset handler directly with live 60 and saved 30, then relaunch at 60. Reset follows only the interval draft and preserves other edits. Check repeated reset, discard, invalid Apply and failed save leave committed values intact. Verify host projection carries 60, 1 and 3600 even with live 30 and a different draft. |
| Resident | At 60 expect disabled and checked with `Default 60 s` and `Refresh: default 60 s`. At 1, 30, 3600 and legacy zero expect enabled and unchecked with `Reset to 60 s` and `Reset refresh to 60 s`. Check `Refresh (sec)` and `Enter 1 to 3,600 seconds.` including an all-zero panel. Repeat with omitted policy at 60. Inject display-only values 45, 2 and 1200 to require titles using 45, hint `Enter 2 to 1,200 seconds.` and redraw on each policy change. |

## Verification ownership

The coordinator runs the following once after integration, then the complete
release suite. Use pinned tools, isolated scratch under `.raven` and foreground
execution. Record each final exit status and complete log path. Missing
coverage, incomplete logs and unrelated failures must be reported.

```sh
git diff --check HEAD
mise run --jobs 1 verify:gauge-app ::: verify:resident-app
```

Keep Lean proofs and differentials, Quint directed and seeded Rust runs,
ITF replay, TLC baseline and failing witness, and pristine and mutant
controls intact. Confirm separate `verify:settings-persistence` coverage
in release evidence for `Prefs.lean`, `prefs.qnt`, replay mutations and
host persistence tests. These cover commit and override behavior. Native
tests establish parsing, exact bytes and rendered text. Do not change
models, oracles, pins or test filters to obtain a pass.
