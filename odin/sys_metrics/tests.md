# System metrics tests

The package tests cover the plan §7 scenarios: single u32 wrap; reset guard and next delta; repeated zero deltas; core count changes and invalid sources; the strict 2.5-second gap boundary; cpu_reset field preservation and rebaseline; half-up rounding; nice accounting; inactive per-core data; memory conservation, saturated app, overflow, invalid and zero swap; 61 one-second samples; gaps; long expiry; 200 samples without live eviction; and frame copy independence.
