#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
fetch() {
  local base="$1" file="$2" dest="$3"
  if [[ ! -s "$dest" ]]; then
    mkdir -p "$(dirname "$dest")"
    local part
    part=$(mktemp "$dest.XXXXXX.part")
    if ! curl --proto '=https' --proto-redir '=https' -fSsL --retry 3 --max-time 180 "https://huggingface.co/$base/$file" -o "$part" ||
       ! awk -v target="$dest" -v tmp="$part" '$2==target{print $1 "  " tmp}' Resources/MODELS.sha256 | shasum -a 256 -c - >/dev/null; then
      /bin/rm -f "$part"
      echo "Failed to download or verify $dest" >&2
      exit 1
    fi
    mv "$part" "$dest"
  fi
}
potion=minishlab/potion-base-8M/resolve/bf8b056651a2c21b8d2565580b8569da283cab23
tua=MaximusAILabs/TUA-1/resolve/a179c4ca9a16cb3f5f1aa2e6dcf4209d73a4f494
for file in model.safetensors tokenizer.json; do fetch "$potion" "$file" "Resources/Models/potion/$file"; done
for file in LICENSE model.safetensors config.json cu/assets/NOTICE cu/assets/needle2_embeddings.npy cu/assets/needle2_tokenizer.vocab; do
  fetch "$tua" "$file" "Resources/Models/tua/$(basename "$file")"
done
shasum -a 256 -c Resources/MODELS.sha256
