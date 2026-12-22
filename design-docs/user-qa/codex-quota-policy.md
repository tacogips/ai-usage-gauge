# User QA: Codex Quota Future-Filter & Window Tolerance (`review-data` B7, B8)

1. **Future-dated observation precedence (`review-data` B7)**:
   - Current contract (`odin/gauge_app/quota.md`): selects the latest timestamp across enabled Codex files first, then rejects if `> 60 s` ahead of the refresh clock.
   - Question: Should a single future-dated row continue to hide valid older observations (fail-closed per `quota.md`), or should rows `> 60 s` in the future be filtered out *before* taking the maximum?
   - Default in design until answered: preserve `quota.md` fail-closed contract.

2. **Codex window duration tolerance (`review-data` B8)**:
   - Current contract (`odin/gauge_app/quota.md`, `odin/usage_sources/codex_quota.odin:49`): accepts exact `300` (5h) and `10080` (weekly) minutes only.
   - Question: Should we accept a small tolerance (e.g., `299..=301` and `10079..=10081`) if real Codex logs emit `299`/`10079`, or keep exact matching?
   - Default in design until answered: preserve exact `300`/`10080` matching unless real Codex logs confirm `299`/`10079`.
