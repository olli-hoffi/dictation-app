# V2-DESIGN.md -- dictation-os v2

Two additions on top of the finished v1 (M0-M6, see `SESSION-LOG.md`): an optional **fast ASR
mode** (Parakeet) and a **character recording indicator** (a chibi baby elephant that reacts to
your voice). This document is the design of record for v2. It extends `PRD.md`; it does not
re-negotiate any v1 architecture.

Status: **shipped 2026-07-08** on branch `build/dictation-os-v2`, verified on device. See
`SESSION-LOG.md` (Session 7) and `V2-PLAN.md`. One deliberate change from this design: the indicator
is a generated soft-3D elephant image (Codex gpt-image-2), not a hand-drawn SwiftUI shape -- the
hand-drawn version looked too rough. Not yet merged into `master`.

## Prerequisite -- land v1 first

v1 is complete but lives only on the dictation branch, while the checked-out main tree still shows
"M0 + M1 done". Before building v2:

1. Merge the dictation branch (the one carrying the M2-M6 commits, tip includes this spec) into
   `main`. Local merge only; push stays gated on Oliver's confirmation.
2. Update the stale main-tree docs to "v1 complete": the Status block in `CLAUDE.md`, the top of
   `SESSION-LOG.md`, and the milestone line in `INDEX.md`.
3. Add `.superpowers/` to `.gitignore` (brainstorming mockups, not source).
4. Branch v2 off the landed state and build there.

Rationale: building v2 on an un-landed v1 lets the two states drift. Landing is cheap and
reversible (a local merge); the push is the only one-way step and waits for confirmation.

## Feature 1 -- Fast mode (Parakeet)

An optional speed engine, off by default. WhisperKit stays the accuracy default because it is the
only engine that gets Oliver's DE+EN code-switching terms right (the M0 finding). Parakeet is
roughly 5x faster but mis-hears exactly those terms, and the LLM cleanup cannot repair a mis-heard
word. So fast mode is a deliberate speed-for-accuracy trade the user opts into, most useful for
quick pure-German notes.

### Behavior
- A menu toggle **"Fast mode (Parakeet)"** sits next to the existing cleanup toggles, unchecked by
  default. Toggling it writes `asr.engine` into `config.json`; the existing `DirectoryWatcher`
  live-reload picks the change up (no restart).
- On a real engine change the coordinator warms the target engine (menu shows "warming up ASR...")
  and swaps once warm. The previously used engine stays warm in memory, so switching back is
  instant. Only the active engine is warmed at launch, so cold-start is never paid twice.
- The README gains an honest note on the trade-off.

### Changes by file
- `Sources/DictationCore/Transcriber.swift` -- change the protocol requirement to
  `transcribe(samples:forcedLanguage:) async throws -> Transcript` (forcedLanguage is a `String?`).
  Add a protocol extension overload `transcribe(samples:)` that calls it with `nil` so the bake-off
  and any language-agnostic caller stay unchanged. WhisperKit already uses forcedLanguage; Parakeet
  ignores it.
- `Sources/DictationCore/SettingsStore.swift` -- add `engine: String = "whisperkit"` to
  `Settings.ASR`, with the same tolerant per-field decoding as the other keys (unknown or garbage
  value falls back to the default, never throws).
- New `Sources/DictationCore/ASREngineKind.swift` -- a tiny pure enum
  `ASREngineKind { case whisperKit, parakeet }` with `init(configValue: String)` that maps the
  string and defaults unknown input to `.whisperKit`. Pure and unit-tested; it holds the "which
  engine" decision so the app layer stays thin.
- New `Sources/DictationApp/ParakeetEngine.swift` -- ported from
  `Sources/asr-bakeoff/Engines.swift` (FluidAudio), conformed to the updated `Transcriber`
  (accepts and ignores forcedLanguage). Its model path is the FluidAudio app-support location
  already documented in the session log.
- `Sources/DictationApp/AppCoordinator.swift` -- stop hard-wiring `WhisperKitEngine`. Hold both
  engines (lazily) behind `any Transcriber`, choose the active one from `ASREngineKind`, warm the
  active one at launch, and on a config reload that changes the kind, warm the target then swap.
  The language re-run logic (allowedLanguages / forcedLanguage) applies to the WhisperKit path
  only; Parakeet returns its own detected language or nil.
- `Sources/DictationApp/MenuBarController.swift` -- add the "Fast mode (Parakeet)" toggle with a
  live checkmark, mirroring the existing cleanup/quality toggles.
- `scripts/install-models.sh` + `README.md` -- Parakeet is already staged by install-models.sh;
  document the toggle and the trade-off.

### Tests
- `ASREngineKind` mapping (valid values, unknown, empty) as pure unit tests in
  `Tests/DictationCoreTests/`.
- `Settings.ASR` tolerant decode of `engine` (present, missing, garbage).
- Parakeet transcription itself and the live swap are on-device checks (like WhisperKit), verified
  through the existing smoke test and a short bake-off-style run.

## Feature 2 -- Character recording indicator

Replace the utilitarian dot-plus-text pill with a small chibi baby elephant that listens while
recording and thinks while processing, and reacts to the user's voice level. The elephant is a
quiet nod to Olli's Wildlife (Namib-Ochre accents).

### The panel (unchanged shell)
Keep the proven `NSPanel` from `FloatingIndicator.swift`: borderless, non-activating, statusBar
level, `ignoresMouseEvents`, `canJoinAllSpaces`, bottom-center of the screen under the mouse,
fade in/out. It never takes focus or clicks; the menu-bar icon and the macOS orange mic dot stay
the authoritative signals. Only the panel's content changes, and the size grows a little to fit
the character (about 190x46).

### Rendering
A new SwiftUI view `ElephantIndicatorView`, hosted in the panel via `NSHostingView` (the same
pattern the onboarding window already uses). The elephant is drawn as vector `Shape`/`Path` layers
(head, two ears, trunk, eyes, cheeks) so it animates cleanly and stays crisp at any scale. The
view takes a `Mode` and a `level` (0...1) as inputs.

### States
- **hidden** -- panel faded out (as today). Animations stop when hidden.
- **recording ("Ganz Ohr...")** -- ears perked, a gentle vertical bob, eyes open with a slow
  blink. A soft ring behind the elephant pulses with the smoothed mic level (louder voice, larger
  and brighter ring). Label text: `Ganz Ohr...`.
- **processing ("Denkt nach...")** -- body still, eyes look up, three thinking dots animate. Label
  text: `Denkt nach...`.
- **optional micro-delight (nice-to-have, not required for exit)** -- on a successful insert, one
  quick happy ear-flap or wink, then fade to hidden.

### Visual spec
- Base grey body and ears: `#9AA4B0`.
- Inner ears: Namib Ochre `#C4792A`.
- Cheeks: Namib Ochre Bright `#E89F4D` (soft, ~80% opacity).
- Eyes: `#22262C` with a white sparkle; big, chibi proportions (oversized head and ears, small
  body) for the "cute" read.
- Label: system font, medium, `labelColor` on the existing HUD-blur pill.
- Motion is subtle and smooth (SwiftUI animations, spring/ease), never frantic. Respect
  `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion` by damping the bob/ring when reduce
  motion is on.

### Audio-reactivity wiring
- `Sources/DictationApp/AudioRecorder.swift` -- compute a level from each converted 16 kHz mono
  buffer (RMS, mapped to 0...1 with a light attack/decay smoothing so it does not jitter). Expose
  it as `var onLevel: ((Float) -> Void)?`, called on the main queue and throttled to about 20-30
  Hz. This reuses the buffer the recorder already produces; no second audio path.
- `Sources/DictationApp/AppCoordinator.swift` -- forward `onLevel` to the indicator only while in
  the recording state; drop to zero on stop.
- `Sources/DictationApp/FloatingIndicator.swift` -- gains a `func level(_ v: Float)` that feeds the
  hosted SwiftUI view (via an `ObservableObject` view model). `show(_:)` keeps its current
  signature.

### Tests
- Level mapping (RMS to 0...1, smoothing, silence to ~0, clipping to 1) as a pure function in
  DictationCore, unit-tested. The recorder calls it.
- The view rendering and on-device look are verified by launch + eyeball (there is no unit test for
  "is it cute"). The headless launch smoke test must still pass (banner, perms, taps, asr warm) and
  show the panel without stealing focus.

## Exit criteria (v2)
1. **Fast mode:** the menu toggle flips the engine live; Parakeet transcribes on-device; WhisperKit
   remains the default and the accuracy path; switching back is instant; the trade-off is
   documented. Unit tests for `ASREngineKind` and the settings decode are green.
2. **Indicator:** the chibi elephant shows in both states, its ring reacts to the voice level, it
   never steals focus or clicks, animations stop when hidden, reduce-motion is respected, zero
   crashes, and it looks good on-device (Oliver's eyeball).
3. The full existing suite still passes (85 tests plus the new ones), and the headless launch smoke
   test passes after `build-app.sh`.

## Out of scope (YAGNI)
- No settings UI beyond the two menu toggles and `config.json` (unchanged from the v1 decision).
- No per-language automatic engine switching (fragile: language is only known after transcription).
- No new sounds, no dock icon, no multiple mascots or themes. One elephant, two states.
- The micro-delight wink is optional and may be dropped if it costs more than it delights.

## Deferred / open
- English copy variants ("Listening..." / "Thinking...") could be a later config value; v2 ships the
  German strings above.
- A future "quality vs speed" hint in the menu could show the current engine's trade-off inline;
  not needed for v2.
