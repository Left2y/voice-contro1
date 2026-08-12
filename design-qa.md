# Notch silhouette, hover motion, and slider-track design QA — build 34

- Source visual truth: `/var/folders/68/tf7zc_25455b0rnr6j6bkj140000gn/T/codex-clipboard-f434da72-a1a0-4a52-93ed-ace3d4587c92.png`
- Hover-motion evidence: `/Users/cyleft/Desktop/iShot_2026-07-31_21.33.52.mp4`
- Build 31 residual-jump evidence: `/Users/cyleft/Desktop/iShot_2026-08-01_01.18.52.mp4`
- Slider leading-edge evidence: `/var/folders/68/tf7zc_25455b0rnr6j6bkj140000gn/T/codex-clipboard-03c158ac-6e52-4fce-93b4-8a5d5deb4105.png`
- Pressed-thumb evidence: `/var/folders/68/tf7zc_25455b0rnr6j6bkj140000gn/T/codex-clipboard-88ad883b-08b4-4a42-9488-f52645d873ef.png`
- Source-motion overview: `/tmp/voice-contro1-hover-overview.png`
- Source-motion detail: `/tmp/voice-contro1-hover-expand-frames.png`
- Build 31 stable-state screenshot: `/tmp/voice-contro1-build31-notch-stable.png`
- Build 28 implementation screenshot: `/tmp/voice-contro1-build28-notch-centered.png`
- Combined comparison: `/tmp/voice-contro1-build28-reference-comparison.png`
- Previous implementation evidence: `/tmp/voice-contro1-build27-notch.png`
- State: compact notch surface
- Source pixels: 838 × 168
- Implementation capture: 1960 × 360 at 2× backing scale, normalized to 980 × 180 points for comparison
- Viewport: centered 980 × 180 point crop of the built-in display

## Full-view comparison

The silhouette source and implementation show different products and content widths, so
the comparison is intentionally limited to the black surface silhouette. The
build 28 surface keeps the same centered top attachment, restrained concave
upper shoulder, vertical side tangent, and broader convex lower corner seen in
the reference. The physical 32 pt MacBook notch height is retained instead of
copying the taller reference bar.

## Focused geometry comparison

The top strip is itself the focused comparison region. Pixel-boundary
inspection confirms that the reference's upper shoulder is materially smaller
than its lower corner. Build 28 reproduces that hierarchy with a 7 pt cubic
shoulder and a 12 pt native continuous lower corner. The expanded surface eases
continuously to 22 pt rather than switching radius mid-animation.

## Hover-motion comparison

The supplied recording exposes the failure between approximately 2.00 s and
2.12 s: the opaque input window reaches the peek height before the decorative
shell, leaving a rectangular black body outside the partially expanded curve.
Build 29 removes both independent sources of that mismatch:

- SwiftUI content is hosted inside a no-intrinsic-size AppKit container, so a
  compact/peek content swap cannot resize the input window by itself.
- A display-linked driver computes one eased progress value per refresh. It
  writes the shell frame first, derives the safe input frame from that exact
  shell frame, and keeps their top edge and physical-notch center identical.
- Compact and peek content use a short opacity handoff; expanded controls do
  not receive a SwiftUI geometry transition, preserving native slider/menu
  tracking.

Automated intermediate-frame coverage verifies the paired frames at runtime,
including the formerly failing pre-animation fitting-size boundary. The final
perceived motion still requires the user's real trackpad/display gate.

Build 30 additionally fixes the internal header discontinuity visible near
0.6 s in the recording. Compact mode previously swapped its 36 × 22 pixel
matrix for a separate 19 × 16 monitor plus a `VOICE` label in peek mode,
while both side slots were recomputed against the wider window. The pixel
matrix therefore restarted and both it and the route count appeared to jump.
Compact and peek now share one persistent header view, one audio monitor, and
one fixed frame centred on the physical notch. Only the lower application
preview is inserted during hover.

Build 31 removes the remaining double interpolation. The compact/peek state
change no longer starts a SwiftUI layout/fade animation while the AppKit
windows are resizing. The persistent header is a non-animating top overlay;
the lower preview is placed behind it and revealed only by the synchronised
window clip. A 61-sample transition regression verifies that the header frame
is byte-for-byte identical at every sampled intermediate size.

The build 31 user recording nevertheless revealed a separate SwiftUI layout
failure at hover onset. Frame-by-frame measurement of the route dot showed its
vertical position moving from y=26 to y=0, then y=12, y=16, y=24 and back to
y=26. The 62-point peek preview was still inside the `Button` label, so its
new ideal height was immediately centred and clipped inside the compact
32-point button before the AppKit window had time to grow.

Build 32 separates input and presentation completely. The `Button` label is a
stable, full-size transparent rectangle; the persistent header and peek
preview are a non-hit-testable visual overlay. The preview uses an offset from
the fixed header instead of contributing any layout height. Hover therefore
cannot change the input label's ideal size or displace the header during the
first transition frames.

## Slider matrix edge coverage

The build 32 track inset the pixel matrix by 6 points at both ends. At Retina
scale this produced the 12-pixel empty leading cap visible in the supplied
screenshot. Build 33 gives the matrix the complete track width, distributes a
sub-pixel pitch correction across all columns so the first and last cells meet
the two bounds exactly, and clips the result to the existing capsule path.
Only the inert Canvas changed; the native SwiftUI Slider remains the sole input
layer and keeps its previous frame, binding, and tracking behavior.

The build 33 pressed-state screenshot also showed the hidden native control's
pressed material leaking above the waveform, while the translucent custom
glass sampled the filled/unfilled boundary directly underneath it. Build 34
places the native Slider behind the opaque, non-hit-testable Canvas and raises
only the custom thumb's white content from 0.06 to 0.22 during tracking. The
circle therefore remains visually continuous without replacing or covering
the native input view.

## Required fidelity surfaces

- Fonts and typography: not part of this scoped silhouette change; existing
  Voice Contro1 typography is unchanged. The reference product's labels are not
  copied.
- Spacing and layout rhythm: passed for the target surface. The shell remains
  centered on the measured hardware notch and grows symmetrically. Compact
  content keeps its existing width and height constraints.
- Colors and visual tokens: passed. The surface remains true black, matching
  the reference. Desktop wallpaper and menu-bar colors are environmental and
  excluded.
- Image quality and asset fidelity: not applicable to the shell geometry. The
  reference's cat, signal, and text assets are intentionally not part of this
  implementation.
- Copy and content: not part of the selected target; existing Voice Contro1
  content is preserved.

## Comparison history

1. Build 27 — blocked.
   - Finding: P1, the 14 pt upper and lower corners read as two similarly sized
     circles pressing against one another.
   - Fix: reduced the upper shoulder to 7 pt, changed the compact lower corner
     to 12 pt, and retained cubic/continuous curvature.
2. Build 28 — passed.
   - Evidence: `/tmp/voice-contro1-build28-reference-comparison.png`.
   - No actionable P0, P1, or P2 visual mismatch remains within the selected
     silhouette scope.
3. Build 29 — candidate.
   - Fixed the recorded hover desynchronisation and added live intermediate-
     frame regression coverage.
   - Stable-state evidence: `/tmp/voice-contro1-build29-notch-stable.png`.
4. Build 30 — candidate.
   - Removed the compact/peek header replacement and locked the pixel matrix
     and route count to identical screen coordinates.
   - Stable-state evidence: `/tmp/voice-contro1-build30-notch-stable.png`.
5. Build 31 — candidate.
   - Removed SwiftUI's competing compact/peek layout animation and isolated
     the persistent header as a fixed overlay.
   - Stable-state evidence: `/tmp/voice-contro1-build31-notch-stable.png`.
6. Build 32 — candidate.
   - Removed visual content from the interactive `Button` label and isolated
     the peek preview from all compact layout measurement.
   - Automated gates: 31 focused interaction/placement tests, 170 full tests,
     170 AddressSanitizer tests, static analysis, and universal Release build
     all passed with zero failures.
   - Pending: real trackpad inspection of compact ↔ peek motion.
7. Build 33 — candidate.
   - Removed the 6-point matrix inset and clipped edge cells to the rounded
     track, eliminating the empty leading cap without changing input geometry.
   - Automated gates: 40 focused tests, 171 full tests, 171 AddressSanitizer
     tests, static analysis, and universal Release build all passed with zero
     failures.
   - Pending: real-display inspection and real-trackpad interaction gate.
8. Build 34 — candidate.
   - Masks the native pressed appearance below the Canvas and gives the custom
     glass thumb a uniform, restrained white pressed state.
   - Automated gates: 40 focused tests, 171 full tests, 171 AddressSanitizer
     tests, static analysis, and universal Release build all passed with zero
     failures.
   - Pending: real-display pressed-thumb and real-trackpad interaction gate.

## Follow-up polish

- P3: final perceived curvature still depends on the user's display scaling
  and wallpaper contrast; retain the current constants until the real-display
  visual gate is accepted.
- Real trackpad click, drag, and click-through validation is a separate release
  gate and is not claimed by this visual QA.

historical build 34 result: blocked pending real trackpad motion validation

## Build 35 public Beta inheritance

Build 35 keeps the build 34 visual and input implementation unchanged while
adding fail-safe device preflight, typed recovery feedback, sleep/wake audio
recovery, and release verification. Its automated gates passed on 2026-08-12:

- 178 full tests, 5 environment-gated skips, 0 failures.
- 178 AddressSanitizer tests, 5 environment-gated skips, 0 failures.
- Static analysis succeeded without code diagnostics.
- Universal Release contains `arm64` and `x86_64` and reports `0.6.0 (35)`.
- Four permission-gated Core Audio tests passed, including distinct-amplitude
  route identity and the 60-second callback soak.

The installed build 35 candidate inherited this document's real-display and
real-trackpad gate. The user accepted that gate on 2026-08-12 after testing the
installed candidate. This acceptance covers first-click expansion, multi-route
Slider interaction, output-menu interaction, and transparent-edge behavior;
automated hit-testing remains supporting evidence rather than a substitute.

final result: build 35 real trackpad validation accepted by user

## Build 36 compact route status

Build 36 changes only the collapsed status source. Controlled, starting, and
recovering routes now take priority over a temporarily stale running-output
snapshot, so three controlled routes cannot render as `0 路`. The input window,
Slider, menu, shape, and motion implementations are unchanged from build 35.

- Three focused status cases passed, including `controlled=3, running=0`.
- 181 full tests and 181 AddressSanitizer tests passed with 5 environment-gated
  skips and 0 failures.
- Static analysis and the Universal `arm64 + x86_64` Release build passed.
- Installed candidate reports `0.6.0 (36)` and passes the local artifact gate.

final result: pending installed build 36 compact-count visual confirmation

## Build 38 current-device battery status

Build 38 appends a compact battery percentage to the existing output-device
status only when the current Core Audio route is Bluetooth/Bluetooth LE and a
same-name connected device exposes a valid system battery value. It adds no
new control or hit-test region: the existing status label changes text and
symbol, while Slider, menu, window, shape, and motion geometry stay unchanged.

- Six focused tests cover model publication, main and component values,
  invalid/disconnected data, and transport filtering.
- 193 full tests and 193 AddressSanitizer tests ran with 188 passes, 5
  environment-gated skips, and 0 failures.
- Static analysis and the Universal `arm64 + x86_64` Release build passed.
- Pending: compare an AirPods/Beats reading with macOS Control Center and
  inspect truncation using a long Bluetooth device name on both surfaces.

final result: build 38 battery hardware and long-name visual gate pending
