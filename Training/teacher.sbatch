#!/bin/bash
#SBATCH -p gpu
#SBATCH -J reply-teacher
#SBATCH --gres=gpu:1
#SBATCH -c 6
#SBATCH --mem=22G
#SBATCH -t 00:55:00
#SBATCH -o logs/teacher-%j.log
set -eo pipefail
umask 077
source /etc/profile.d/z00_lmod.sh
module load cuda/12.9.0
export LD_LIBRARY_PATH="$PWD/engine:$CUDA_HOME/lib64:$CUDA_HOME/targets/x86_64-linux/lib:${LD_LIBRARY_PATH:-}"
set -u
grep -q '^d37d19099ff3c2eebc58c0bea9e0919fb4a1a4697d61e6081660762489b5f433 ' logs/sha
grep -q '^419b93856e79a6f2338160d98d3b6b75042c57786af92c3010405b7b808dc4b4 ' logs/sha
nvidia-smi --query-gpu=name,memory.total --format=csv
ldd engine/libggml-cuda.so | grep -E 'blas|cuda'
d=$(mktemp -d /tmp/rlq4.XXXXXXXX)
model=(models/teacher/UD-Q4_K_M/*00001-of-00002.gguf)
engine/llama-server -m "${model[0]}" --alias replylocal-teacher --host "$d/teacher.sock" --offline -ngl 999 -fa on -c 12288 -np 12 -b 1024 -ub 512 -t 5 --jinja --reasoning off --chat-template-kwargs '{"enable_thinking":false,"reasoning_effort":"off"}' > "logs/server-$SLURM_JOB_ID.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" || true; rmdir "$d" 2>/dev/null || true' EXIT
for i in {1..240}; do
  kill -0 "$pid" || { tail -28 "logs/server-$SLURM_JOB_ID.log"; exit 1; }
  [[ -S "$d/teacher.sock" ]] && break
  sleep 1
done
python3 -u teacher.py "$d/teacher.sock"
