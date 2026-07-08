#!/usr/bin/env bash
# record-corpus.sh -- guided recorder for the M0 ASR bake-off corpus (and the M5 fuzzy-match tests).
#
# Shows each prompt, you press Enter to START, speak, press Enter to STOP. Saves a clean
# 16 kHz mono WAV into ../recordings/. Re-run any time: already-recorded prompts are skipped unless
# you pass their label (e.g. `record-corpus.sh mix_02_ml`) or `--all` to redo everything.
#
# First run will make macOS ask Terminal for microphone permission -- allow it, then re-run.
#
# Audio device defaults to 0 (MacBook Pro mic). Override: AUDIO_DEVICE=2 ./record-corpus.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTDIR="$ROOT/recordings"
mkdir -p "$OUTDIR"
DEVICE="${AUDIO_DEVICE:-0}"

# label | category | prompt  (speak naturally, at your normal dictation pace)
PROMPTS=(
"de_01_notiz|Pure German|Ich muss morgen früh die Präsentation für das Team fertigstellen und danach noch die Rechnungen vom letzten Monat sortieren. Erinnere mich bitte auch daran, den Zahnarzttermin zu verschieben."
"de_02_email|Pure German|Hallo Frau Müller, vielen Dank für Ihre schnelle Rückmeldung. Ich hätte noch eine kurze Frage zum weiteren Ablauf und würde mich freuen, wenn wir nächste Woche kurz telefonieren könnten."
"de_03_frage|Pure German|Weißt du eigentlich, ob wir für das Projekt am Freitag schon alle Unterlagen zusammen haben, oder fehlt da noch irgendetwas Wichtiges?"
"de_04_gedanke|Pure German|Mir ist gerade eingefallen, dass ich die Idee mit dem wöchentlichen Rückblick unbedingt weiterverfolgen sollte, weil sie mir letzte Woche richtig geholfen hat."
"mix_01_tech|German + English terms|Ich habe das neue Feature gestern committet, aber der Build ist beim Deployment durchgefallen. Ich glaube, das Problem liegt irgendwo in der Pipeline, wahrscheinlich beim Caching."
"mix_02_ml|German + English terms|Für meine Masterarbeit nutze ich ein Machine Learning Modell, das auf einem großen Language Model basiert. Das Fine Tuning läuft lokal auf dem Laptop und braucht überraschend wenig Memory."
"mix_03_psych|German + English terms|In der Psychologie spricht man hier von Audience Segmentation, also davon, die Zielgruppe nach ihren Werten und ihrem Verhalten aufzuteilen, bevor man die Message gestaltet."
"mix_04_work|German + English terms|Wir hatten heute ein längeres Meeting mit dem Stakeholder, und die Deadline für das Deliverable wurde nach vorne gezogen. Ich muss jetzt schnell ein Update an das ganze Team schicken."
"mix_05_casual|German + English terms|Ich habe am Wochenende ein bisschen mit dem neuen Framework rumgespielt, und die Developer Experience ist echt gut, auch wenn die Dokumentation noch ein paar Gaps hat."
"en_01_note|Pure English|Remind me to follow up with the design team about the onboarding flow, and to send over the revised budget before the end of the day."
"en_02_email|Pure English|Hi Sarah, thanks a lot for putting this together. I had a couple of small comments on the second section, but overall this looks really solid and I think we can move forward."
"en_03_idea|Pure English|One thing I keep coming back to is that we should probably validate the core assumption with a small group of real users before we invest more time into building the full thing."
"snip_01_whole|Snippet trigger (whole)|Say ONLY the trigger, nothing else: slash gold"
"snip_02_inline|Snippet trigger (inline)|Bitte füge hier slash gold ein und schreib danach noch einen kurzen Abschlusssatz dazu."
"snip_03_sloppy|Snippet trigger (sloppy)|Say it fast and a bit slurred, as you naturally would: slash gold bitte einfügen"
)

only="${1:-}"

record_one() {
  local label="$1" category="$2" prompt="$3"
  local out="$OUTDIR/${label}.wav"

  if [[ -f "$out" && "$only" != "--all" && "$only" != "$label" ]]; then
    echo "  ✔ ${label}  (already recorded, skipping)"
    return
  fi

  echo
  echo "────────────────────────────────────────────────────────────"
  echo "  [$category]   file: ${label}.wav"
  echo "────────────────────────────────────────────────────────────"
  echo
  echo "  READ THIS:"
  echo
  echo "    $prompt"
  echo
  while true; do
    read -r -p "  ▶ Press Enter to START recording (or 's' to skip)... " key
    [[ "$key" == "s" ]] && { echo "  skipped."; return; }

    ffmpeg -hide_banner -loglevel error -f avfoundation -i ":${DEVICE}" \
      -ar 16000 -ac 1 -y "$out" < /dev/null &
    local ff=$!
    read -r -p "  ⏹  Recording... press Enter to STOP. " _
    kill -INT "$ff" 2>/dev/null
    wait "$ff" 2>/dev/null

    if [[ ! -s "$out" ]]; then
      echo "  ! nothing captured (mic permission? wrong device?). Try again."
      continue
    fi
    echo "  saved: $out"
    read -r -p "  ↩  [Enter]=keep  [p]=play back  [r]=redo : " choice
    case "$choice" in
      p) afplay "$out"; read -r -p "  ↩  [Enter]=keep  [r]=redo : " c2; [[ "$c2" == "r" ]] && continue ;;
      r) continue ;;
    esac
    return
  done
}

echo "Recording the ASR bake-off corpus into: $OUTDIR"
echo "Audio device: $DEVICE   (override with AUDIO_DEVICE=N)"
if [[ -n "$only" && "$only" != "--all" ]]; then
  echo "Redoing only: $only"
fi

for entry in "${PROMPTS[@]}"; do
  IFS='|' read -r label category prompt <<< "$entry"
  record_one "$label" "$category" "$prompt"
done

echo
echo "Done. Recorded files:"
ls -1 "$OUTDIR"/*.wav 2>/dev/null | sed 's/^/  /'
echo
echo "Next: run the bake-off ->  swift run asr-bakeoff \"$OUTDIR\""
