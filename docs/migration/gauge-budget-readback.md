# Gauge budget readback

## Problem

Two resident app tests expect the budget card to read `$2 / $10`. The dashboard now shows `$2.00 / $10`. The tests are `neon_offer_invalid_budget_preserves_live_scene` and `neon_ready_projection_response_and_budget`.

## Display contract

The new display is intended. The budget card formats spend with `usd_short`, which rounds half up to cents. It formats the cap with `usd`, which keeps the exact stored value. The dashboard scene test `resident_formatting_keeps_figures_whole` expects the same split and shows `$123.46 / $500`.

`ready_projection` copies the stored spend and limit without rounding. Rounding happens only when the label is formatted.

## Invariant

For the shared fixture with a spend of 2 and a cap of 10, the card reads `$2.00 / $10`. This also holds after an invalid snapshot is refused.

A spend of 2.005 reads `$2.01 / $10`. The stored and projected spend keep a magnitude of 2005 and a scale of 3.

## Change

Only `odin/resident_app/neon_contract_test.odin` changes besides this note. A file constant named `budget_fixture_label` holds the shared label, and all three earlier assertions use it. The test `neon_ready_projection_response_and_budget` gains a fractional cent probe through the production projection and then restores its original spend. No test or condition is removed.

## Verification

The verify step runs both focused tests with no optimization and with speed optimization, then the resident app gate.
