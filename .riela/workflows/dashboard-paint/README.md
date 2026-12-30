# Render the Gauge dashboard with the Gekko scene painter

Implement odin/dashboard_paint and migrate odin/dashboard_scene/example/main.odin to the real vendor/gekko/scene_paint draw path. Read the dashboard_scene and Gekko designs and source, preserve input/resize behavior. No changes to other code or dependencies. No app-side GPU or native access, including renderer fields, command buffers, encoder or render pass. Present all fills with the exact committed labels at their baseline and clip with correct tint, scale, font family and size, including Japanese. Use the same request for capture and live draw. Retain one painter per window, avoid per-frame scratch allocations, reject overflow explicitly without truncation, obey generation and lifetime rules, never retain borrowed strings past scene publication. Ensure scale and scene identity stay correct across resizes and failed replacements. Document any missing Gekko capability.
Verify normal, empty, loading, error, undersized, hover, wheel and resize views. Test 1x/2x with real BGRA comparisons against independently computed label ink and a fills-only negative control. Include a bounded real window smoke process that exits automatically. Require no leaks and injected-failure recovery. Provide odin/dashboard_paint/check.py with fresh debug and optimized tests, example build, public consumer, real pixel and smoke checks and baseline-first targeted negative controls. Prove new arithmetic or ownership decisions in Lean via Raven and exercise state transitions with Quint Rust replay against actual production behavior. Use private Raven run directories for outputs. The coordinator supplies the real development dependency in this isolated checkout. Never substitute mocks.

Use odin/dashboard_paint/ for all new design, review and evidence documents. Read prior review and `dashboard-paint-check.log` in the directory that `raven home` prints on retries. Follow AGENTS.md, odin-coding and odin-package-design. No git writes. Keep scratch in the Raven output directory. No dependencies outside existing submodules. If your own commands are refused keep writing the assigned files and mark checks unverified. The command node runs verification independently.

A rejected design review goes to the Neon `design-revision` step, which revises
the design and returns it to independent design review.

## Clip regression

Use [the narrow chart fixture](clip.odin.in) in the package test. The default
seven-day view fits. Vertical scrolling against the viewport can only cut ink
outside the image, which the pixel oracle cannot observe. Select 30 days by
pointer and scroll over the cost plot. Subtract the target offset from the
current offset because wheel deltas reduce it. Keep the 20 pt right margin
inside the capture. Require nonzero clipped ink and unchanged picks at both
scales. The widened-clip mutant must draw outside the independent coverage mask.
