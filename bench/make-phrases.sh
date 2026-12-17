#!/bin/bash
# Renders bench/phrases.txt to NN.wav with the offline macOS voices, alternating two voices like host and guest.
# Usage: bench/make-phrases.sh <out-dir>
set -euo pipefail
out="$1"
mkdir -p "$out"
cp "$(dirname "$0")/phrases.txt" "$out/phrases.txt"
n=0
while IFS= read -r line; do
  n=$((n + 1))
  voice=$([ $((n % 2)) -eq 1 ] && echo Daniel || echo Samantha)
  say -v "$voice" -o "$out/$(printf %02d $n).wav" --data-format=LEF32@16000 "$line"
done < "$(dirname "$0")/phrases.txt"
