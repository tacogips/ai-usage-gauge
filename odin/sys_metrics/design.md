# System metrics contract

The headless package uses fixed-size values and imports no other packages. It performs no I/O, allocation, clock reads or threading. The caller supplies monotonic nanoseconds and owns every value. Raw counters and VM data produce Cpu and Mem; point_of and frame_build copy their inputs.

CPU baselines on an invalid source, first sample, core-count change, reset, gap over 2.5 seconds, or any wrapped state delta above 2^31. Counter subtraction wraps at 32 bits. Zero-delta cores are absent; aggregate permille uses present cores and rounds half up independently. cpu_reset clears only has_prev.

Memory requires valid VM and total sources, positive page size and total at most 2^50. Each pages-to-bytes multiplication and derived sum is checked. App is saturated internal minus purgeable; cached is external plus purgeable; used is app plus wired plus compressed clamped to total; available is the remainder. Swap is independent and valid exactly when used <= total <= 2^50, including 0/0.

History stores up to 60 points, oldest first, expiring ages at least 60 seconds before insertion. A full ring evicts its oldest point. The caller's at-least-one-second monotonic cadence ensures no live point is evicted. Frame assembly copies history and does not mutate it.
