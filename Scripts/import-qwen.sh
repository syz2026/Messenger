#!/bin/bash
# Download a completed private run in one SFTP session and stage it for local packaging.
set -euo pipefail
if [[ $# -ne 2 || ! "$1" =~ ^[[:alnum:]][[:alnum:].@_-]*$ || ! "$2" =~ ^/[[:alnum:]._/-]+$ ]]; then
    echo 'Usage: Scripts/import-qwen.sh [user@]host /absolute/path/to/run' >&2
    exit 2
fi
umask 077
cd "$(dirname "$0")/.."
mkdir -p .runtime
run=$(mktemp -d .runtime/import.XXXXXXXX)
mkdir "$run/release" "$run/best-adapter"
(
    cd "$run"
    sftp -oBatchMode=no -b - "$1" <<SFTP
cd $2
get release/SHA256SUMS release/SHA256SUMS
get release/trained.json release/trained.json
get release/LICENSE release/LICENSE
get SHA256TRAIN
get screened.jsonl
get review.done
get teacher.done
get best-adapter/adapter_config.json best-adapter/adapter_config.json
get best-adapter/adapter_model.safetensors best-adapter/adapter_model.safetensors
get release/ReplyLocal-Qwen.gguf release/ReplyLocal-Qwen.gguf
SFTP
)
python3 Training/verify_export.py "$run"
echo "Verified archive retained at $run"
bash Scripts/bundle-qwen.sh "$run/release"
