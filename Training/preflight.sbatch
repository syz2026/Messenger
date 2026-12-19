#!/bin/bash
#SBATCH -p normal
#SBATCH -J reply-check
#SBATCH --cpus-per-task=2
#SBATCH --mem=7G
#SBATCH -t 00:30:00
#SBATCH -o logs/preflight-%j.log
set -euo pipefail
umask 077
export HF_HUB_OFFLINE=1 HF_HOME="$PWD/cache" TOKENIZERS_PARALLELISM=false
export OMP_NUM_THREADS=2
test -s teacher.done
test -s review.done
trainenv/bin/python -u prompting.py
