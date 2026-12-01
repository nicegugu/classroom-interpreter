#!/bin/zsh
# Generate offline test lecture audio with macOS `say` (16 kHz mono WAV).
# The TTS text spells some terms the way a lecturer would pronounce them;
# the reference transcript (lecture_ref.txt) keeps the canonical spelling.
set -euo pipefail
cd "${0:A:h}/../test"

sed -e 's/LayerNorm/layer norm/g' \
    -e 's/AdamW/Adam W/g' \
    -e 's/LLaMA/llama/g' \
    -e 's/KV cache/K V cache/g' \
    -e 's/top-p/top P/g' \
    -e 's/BPE/B P E/g' \
    -e 's/GELU/gee-loo/g' \
    -e 's/LoRA/Lora/g' \
    -e 's/RAG,/rag,/g' \
    -e 's/BERT/Bert/g' \
    lecture_ref.txt > lecture_tts.txt

for voice in Samantha Daniel; do
  out="lecture_${voice:l}.wav"
  say -v "$voice" -r 175 -f lecture_tts.txt -o "$out" --file-format=WAVE --data-format=LEI16@16000
  echo "wrote test/$out ($(afinfo "$out" | awk -F': ' '/estimated duration/{print $2}'))"
done
