#!/bin/bash
#SBATCH -p normal
#SBATCH -J reply-export
#SBATCH --cpus-per-task=4
#SBATCH --mem=15G
#SBATCH -t 00:30:00
#SBATCH -o logs/export-%j.log
set -euo pipefail
umask 077
test -s trained.json
export HF_HUB_OFFLINE=1 HF_HOME="$PWD/cache" OMP_NUM_THREADS=4
export LD_LIBRARY_PATH="$PWD/engine:${LD_LIBRARY_PATH:-}"
mkdir -p release
sha256sum best-adapter/adapter_config.json best-adapter/adapter_model.safetensors screened.jsonl teacher.done review.done > SHA256TRAIN
PYTHONPATH="$PWD/ggufenv/lib/python3.12/site-packages" trainenv/bin/python llama-src/convert_hf_to_gguf.py merged --outfile release/ReplyLocal-Qwen.gguf --outtype q8_0 --no-mtp
cp trained.json merged/LICENSE release/
cd release
sha256sum ReplyLocal-Qwen.gguf LICENSE trained.json > SHA256SUMS
cat SHA256SUMS
