#!/bin/bash
#SBATCH -p normal
#SBATCH -J reply-setup
#SBATCH --cpus-per-task=4
#SBATCH --mem=12G
#SBATCH -t 01:30:00
#SBATCH -o logs/setup-%j.log
# Run from a new private training directory with Python 3.12 available.
set -euo pipefail
umask 077
export HF_HOME="$PWD/cache" PIP_CACHE_DIR="$PWD/pip-cache"
mkdir -p models engine
python3.12 -m venv trainenv
trainenv/bin/pip install torch==2.9.1 --index-url https://download.pytorch.org/whl/cu128
trainenv/bin/pip install transformers==5.19.0 peft==0.21.2 accelerate==1.16.0 safetensors==0.8.0
trainenv/bin/python - <<'PY'
from huggingface_hub import snapshot_download
snapshot_download("Qwen/Qwen3.5-0.8B",revision="2fc06364715b967f1860aea9cf38778875588b17",
                  local_dir="models/student", max_workers=3)
snapshot_download("unsloth/Qwen4-35B-A3B-GGUF",revision="3260a77d6f04ad2a5b227b1915b6a1d148140fad",
                  local_dir="models/teacher",allow_patterns=["UD-Q4_K_M/*.gguf"],max_workers=2)
PY
cat > logs/sha <<'SUMS'
04b1c301231dd422b8860db31311ab2721511346a32cb1e079c4c4e5f1fe4696  models/student/model.safetensors-00001-of-00001.safetensors
d37d19099ff3c2eebc58c0bea9e0919fb4a1a4697d61e6081660762489b5f433  models/teacher/UD-Q4_K_M/Qwen4-35B-A3B-UD-Q4_K_M-00001-of-00002.gguf
419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4  models/teacher/UD-Q4_K_M/Qwen4-35B-A3B-UD-Q4_K_M-00002-of-00002.gguf
SUMS
sha256sum -c logs/sha
archive=llama-b13391-bin-ubuntu-cuda-12.8-x64.tar.gz
curl --retry 3 -fL "https://github.com/ggml-org/llama.cpp/releases/download/b13391/$archive" -o "$archive"
echo "21b05213b848854320d73ebaf38955bd9b03061a61591411c0486302fba6ab06  $archive" | sha256sum -c -
tar -xzf "$archive" -C engine --strip-components=1
git clone --depth 1 --branch b13391 https://github.com/ggml-org/llama.cpp.git llama-src
python3.12 -m venv ggufenv
ggufenv/bin/pip install ./llama-src/gguf-py sentencepiece protobuf
PREFLIGHT=1 HF_HUB_OFFLINE=1 trainenv/bin/python train.py
