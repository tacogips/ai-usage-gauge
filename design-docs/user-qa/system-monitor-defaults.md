# User QA: System monitor defaults

Context: `design-docs/specs/design-system-monitor.md`. Each question has a default that the implementation uses until the user decides otherwise.

1. **Q1: Default visibility.** Default `system-monitor-v1 = 0b001001`: the CPU and Memory popover rows are on, and the menu bar strip gauges are off. The issue asks for live popover rows, and adding strip items without asking would change every existing user's menu bar. Consequence: with the default, the app samples once per second while it runs. Turning all six toggles off (with the dashboard System panel collapsed or closed) stops sampling.
2. **Q2: Popover-open query in Gekko.** Gekko `status_item` does not expose whether the popover is open. With enabled popover rows, the tray republishes (`si.update`) whenever the projected output changes: a percentage, a GiB tenth of used memory, or a swap value, even while the popover is closed. Byte-identical output never republishes. Default: **no Gekko change**. Measure the cost after implementation. A later, separately approved Gekko extension (`popover_is_open(h) -> bool`) could limit updates to the open popover.
3. **Q3: Definition of memory "used".** Default: Activity Monitor style (app + wired + compressed). Alternative: btm style (total − available). The dashboard shows every component either way.
4. **Q4: Per-process list (btm process table).** Default: out of scope for this release.
