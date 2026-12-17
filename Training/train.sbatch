#!/bin/bash
#SBATCH -p gpu
#SBATCH -J reply-student
#SBATCH --gres=gpu:1
#SBATCH -c 6
#SBATCH --mem=24G
#SBATCH -t 1-12:00:00
#SBATCH -o logs/student-%j.log
set -euo pipefail
umask 077
export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 HF_HOME="$PWD/cache" TOKENIZERS_PARALLELISM=false
export PYTORCH_ALLOC_CONF=expandable_segments:True
grep -q '^04b1c301231dd422b8860db31311ab2721511346a32cb1e079c4c4e5f1fe4696 ' logs/sha
test -s teacher.done
test -s review.done
trainenv/bin/python -u train.py
