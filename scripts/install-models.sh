#!/usr/bin/env bash
# install-models.sh -- the ONLY online step. Idempotent. Stages every model exactly where the
# app reads it, so the app itself never downloads anything and makes no non-localhost calls at
# runtime (the M6 offline guarantee).
#
# Downloads (all one-time):
#   1. Ollama cleanup model:  qwen3:4b-instruct                            (default cleanup)
#   2. WhisperKit CoreML:     argmaxinc/whisperkit-coreml (large-v3-turbo) (default ASR)
#      -> ~/Documents/huggingface/models/argmaxinc/whisperkit-coreml/<variant>
#   3. Parakeet CoreML:       FluidInference/parakeet-tdt-0.6b-v3-coreml   (optional speed mode)
#      -> ~/Library/Application Support/FluidAudio/Models/parakeet-tdt-0.6b-v3
set -euo pipefail

WHISPER_VARIANT="openai_whisper-large-v3-v20240930_turbo"
WHISPER_DEST="$HOME/Documents/huggingface/models/argmaxinc/whisperkit-coreml"
PARAKEET_DEST="$HOME/Library/Application Support/FluidAudio/Models/parakeet-tdt-0.6b-v3"

hr() { printf '%s\n' "----------------------------------------------------------------"; }

# --- helper: fetch a Hugging Face repo (or a folder of one) to a local dir --
fetch_hf() {
  local repo="$1" dest="$2" pattern="${3:-}"
  echo "  -> $repo  =>  $dest"
  mkdir -p "$dest"
  if command -v huggingface-cli >/dev/null 2>&1; then
    if [ -n "$pattern" ]; then
      huggingface-cli download "$repo" --local-dir "$dest" --include "$pattern"
    else
      huggingface-cli download "$repo" --local-dir "$dest"
    fi
  elif command -v git >/dev/null 2>&1; then
    echo "     (huggingface-cli not found -- falling back to git clone; needs git-lfs)"
    if [ -d "$dest/.git" ]; then
      git -C "$dest" pull --ff-only
    else
      GIT_LFS_SKIP_SMUDGE=0 git clone "https://huggingface.co/$repo" "$dest"
    fi
  else
    echo "     ! neither huggingface-cli nor git found -- cannot fetch $repo"
    return 1
  fi
}

# --- 1. cleanup LLM via Ollama ---------------------------------------------
hr; echo "[1/3] Ollama cleanup model: qwen3:4b-instruct"
if command -v ollama >/dev/null 2>&1; then
  if ollama list 2>/dev/null | grep -q "^qwen3:4b-instruct"; then
    echo "  already present -- skipping pull"
  else
    ollama pull qwen3:4b-instruct
  fi
else
  echo "  ! ollama not found on PATH -- install Ollama, then re-run. Skipping for now."
  echo "    (dictation works without it; transcripts are just inserted unpolished)"
fi

# --- 2. WhisperKit large-v3-turbo (the default ASR engine) ------------------
hr; echo "[2/3] WhisperKit CoreML ($WHISPER_VARIANT)"
if [ -d "$WHISPER_DEST/$WHISPER_VARIANT" ] && [ -n "$(ls -A "$WHISPER_DEST/$WHISPER_VARIANT" 2>/dev/null)" ]; then
  echo "  already staged at $WHISPER_DEST/$WHISPER_VARIANT -- skipping"
else
  fetch_hf "argmaxinc/whisperkit-coreml" "$WHISPER_DEST" "$WHISPER_VARIANT/*" || true
fi

# --- 3. Parakeet (FluidAudio, optional speed mode) ---------------------------
hr; echo "[3/3] Parakeet CoreML (optional speed mode)"
if [ -d "$PARAKEET_DEST" ] && [ -n "$(ls -A "$PARAKEET_DEST" 2>/dev/null)" ]; then
  echo "  already staged at $PARAKEET_DEST -- skipping"
else
  fetch_hf "FluidInference/parakeet-tdt-0.6b-v3-coreml" "$PARAKEET_DEST" || true
fi

# --- report ------------------------------------------------------------------
hr; echo "Report:"
if command -v ollama >/dev/null 2>&1; then
  echo "  ollama cleanup model: $(ollama list 2>/dev/null | grep -c '^qwen3:4b-instruct' | sed 's/1/OK/;s/^0/MISSING/')"
fi
for d in "$WHISPER_DEST/$WHISPER_VARIANT" "$PARAKEET_DEST"; do
  if [ -d "$d" ] && [ -n "$(ls -A "$d" 2>/dev/null)" ]; then
    echo "  $(du -sh "$d" 2>/dev/null | awk '{print $1}')  $d"
  else
    echo "  MISSING  $d"
  fi
done
hr
echo "Done. Every step skips what is already staged (idempotent). Re-run after any failure."
