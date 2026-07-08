# Dictation OS

A local, free replacement for Wispr Flow on macOS. Push a trigger, speak, and the cleaned text
gets pasted into whatever app you are in. Everything runs on-device: on-device speech recognition
(WhisperKit large-v3-turbo, with an optional faster Parakeet mode) plus a local Ollama model for
cleanup. Nothing is sent to the cloud, there is no subscription, and there is no per-use cost.

Two triggers, matching how Wispr Flow is used today:
- **Middle mouse button** as a toggle (press to start, press again to stop)
- **fn held down** as push-to-talk (release to finish)

Plus: voice snippets ("slash gold" expands to any text you define), a 30-day local history,
live-reloading config files, and a floating baby-elephant indicator while you dictate. For the
design and reasoning read `PRD.md` (and `V2-DESIGN.md` for fast mode + the character indicator).

## Requirements
- macOS 26 (Tahoe) or newer, Apple Silicon
- Current Command Line Tools (Swift 6.2+ + macOS 26 SDK). Check with `swift --version`;
  install/update with `xcode-select --install` or `softwareupdate --list`. Full Xcode is NOT required.
- [Ollama](https://ollama.com) running locally (optional but recommended; without it,
  transcripts are inserted unpolished)
- For the model download step: `huggingface-cli` (`pip install -U "huggingface_hub[cli]"`)
  or git with git-lfs

## Install: from clone to working dictation

```sh
git clone <this-repo> && cd dictation-app

# 1. One-time: create the self-signed signing certificate "dictation-dev".
#    Follow scripts/make-cert.md (Keychain Access, ~2 minutes). The stable identity is what
#    makes macOS remember the permissions across rebuilds.

# 2. The ONLY online step: pull/stage all models where the app reads them. Idempotent.
bash scripts/install-models.sh

# 3. Release build -> Dictation.app -> codesign -> /Applications
bash scripts/build-app.sh

# 4. Launch (menu-bar app: look for the mic icon top right; no Dock icon, no window)
open /Applications/Dictation.app
```

On first launch a setup window lists the three macOS permissions with live status and grant
buttons:

| Permission | Used for | Without it |
|---|---|---|
| Microphone | recording your dictation | nothing can be transcribed |
| Input Monitoring | the fn push-to-talk trigger | fn trigger is dead |
| Accessibility | middle-click trigger + auto-paste | text only lands on the clipboard |

Grants for Input Monitoring/Accessibility usually take effect after a restart; the setup window
offers one. Recommended: set the Globe key to "No Action" (System Settings → Keyboard) so holding
fn does not trigger the emoji picker. First launch warms the speech model (~2-3 min once per
machine; afterwards ~2 s). Then: focus any text field, middle-click, speak, middle-click — the
text appears.

## Daily use
- **Dictate:** middle-click toggle, or hold fn and release when done. A small floating pill shows a
  baby elephant that listens ("Ganz Ohr…") while recording, with a ring that pulses to your voice,
  and thinks ("Denkt nach…") while processing.
- **Snippets:** menu → "Open snippets file…". Each entry maps a spoken trigger ("slash gold") to
  an expansion text; `aliases` catch mis-hearings; changes apply instantly. Spoken alone, the
  expansion replaces the whole dictation; spoken mid-sentence, it expands in place.
- **Settings:** menu → "Open config file…" (`~/Library/Application Support/dictation-os/config.json`).
  Trigger button, hold threshold, cleanup models, history retention — all live-reloaded. The menu
  has quick toggles for cleanup, the 30b quality model, Fast mode (Parakeet), and start-at-login.
- **Fast mode (Parakeet):** off by default. Toggling it swaps the speech engine to Parakeet, which
  is much faster (~0.2 s vs ~0.8 s) but mis-hears mixed German/English technical terms that
  WhisperKit gets right, and the cleanup cannot repair a mis-heard word. Best for quick pure-German
  notes; leave it off for mixed-language work. The choice persists across launches.
- **History:** menu → "History" (last 10, click to copy; 30 days retained locally; deletable).
- **If something fails:** the app never loses audio below a hard permission block. ASR errors keep
  the recording; menu → "Re-process last recording" retries it. If Ollama is down, raw text is
  inserted and the menu shows "cleanup offline".

## Tests + dev
```sh
bash scripts/test.sh              # unit suite (Swift Testing; wrapper needed under CLT-only)
bash scripts/build-app.sh         # rebuild + reinstall (permissions survive, identity is stable)
swift run asr-bakeoff <dir>       # the M0 engine comparison CLI, kept for regression runs
```
After every build, verify the launch: `open -n /Applications/Dictation.app --stderr /tmp/d.log`
and check the log shows `[perms]`, `[taps]`, `[cleanup] ready`, `[asr] ... warm`.

## Privacy
At runtime the app makes no network calls except to `localhost:11434` (Ollama). Models are
staged once by `install-models.sh` and loaded strictly from disk (`download: false` is hard-coded
into the engine). Verified in M6 by sampling the running app's open network connections during
real dictations: zero non-localhost connections. Dictation text and history never leave the Mac.
