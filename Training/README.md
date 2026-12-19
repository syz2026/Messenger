# Distilling Qwen for ReplyLocal

The Mac app runs a text-only [Qwen3.5-0.8B](https://huggingface.co/Qwen/Qwen3.5-0.8B) model. A [Qwen4-35B-A3B](https://huggingface.co/Qwen/Qwen4-35B-A3B) teacher runs on FarmShare using the [UD-Q4_K_M conversion](https://huggingface.co/unsloth/Qwen4-35B-A3B-GGUF). The teacher writes and reviews synthetic replies. The student learns from accepted text, with loss on the reply and end-of-turn tokens. No real messages, contacts, screenshots, or external inference service are needed.

## Submit on FarmShare

Copy the contents of `Training/` into a new private scratch directory. Use Python 3.12 and Slurm. The setup, preflight and export jobs use the normal partition. Each model job requests a single GPU with enough memory for the quantized teacher, such as an L40S. All model work runs on compute nodes.

```sh
umask 077
bash submit.sh
bash status.sh
```

For a shorter development run, use `SCENARIOS=2048 bash submit.sh`. Hold the count fixed when resuming. The default requests **32,768 synthetic scenarios**. The number of accepted examples will be lower. Slurm starts each stage only after the previous one succeeds.

1. **Setup** downloads the revisions and verifies the weight hashes in `setup.sbatch`. The teacher server binds to a private Unix socket. The runtime is [llama.cpp b13391](https://github.com/ggml-org/llama.cpp/releases/tag/b13391).
2. **Generation and review** create conversations, tone controls, and optional private directions. The teacher proposes alternatives and screens each for missing context, invented claims, unwanted commitments, and inconsistent language. Local filters reject malformed replies. Each completed shard is written atomically. A reviewer can still miss mistakes.
3. **Preflight** tokenizes every reviewed row and anchor on a CPU node. It normalizes whitespace within each line in memory, checks the exact Qwen template, verifies the training and validation splits, and checks batch limits. The source records and hashes stay intact. Run `trainenv/bin/python prompting.py` on a compute node to repeat this check.
4. **Training** uses a rank-16 LoRA adapter with alpha 32, BF16 and AdamW. Batches contain at most 16 examples and 1,024 scored tokens. The validation split holds out roughly 10% of new incoming messages by normalized text, keeping variants together. Handwritten anchors and all prior training messages stay on the training side. The validation split guides checkpoint selection, so reserve a separate test set for any later quality claim.
5. **Selection** uses mean negative log likelihood per held-out response token. The starting checkpoint is eligible. Validation runs about every 500 steps and at epoch boundaries. Five checks without a cumulative improvement greater than 0.002 stop the run. The optimizer reduces the learning rate after repeated stalls. The safety cap is 20 epochs. The report distinguishes `plateau` from `epoch_limit`. In both cases the lowest observed loss wins.
6. **Export** merges the selected adapter into the student and writes the signed-app inputs under `release/`. Its Q8_0 GGUF omits the unused vision and multi-token prediction heads. The training report includes the validation history and selected step.

For continued training, place a compatible prior rank-16 adapter in `initial-adapter/` and its previous reviewed examples in `seed.jsonl` before submission. The intended starting adapter here uses the earlier two-epoch export trained on 993 reviewed replies plus 184 curated examples. A fresh run can start directly from the pinned student using the same 184 anchors. Keep all data and checkpoints outside Git.

If a job stops, inspect `logs/` and `checkpoints/progress.json`. Run `bash submit.sh` again from the same directory after the chain has stopped. Completed shards are reused. Training restores the optimizer, current and best parameters, random state and next batch from `checkpoints/last.pt`. A changed dataset or incompatible policy invalidates the checkpoint. Preserve the model archive before scratch storage expires.

## Install a completed run on a Mac

From the repository root on Apple silicon, use an SSH host or alias and an absolute remote path. The example below assumes an SSH alias named `farmshare`. The import uses a single SFTP session, retains a private archive in `.runtime/` and checks its manifests, prompt, training split and checkpoint selection.

```sh
Scripts/import-qwen.sh farmshare /absolute/path/to/run
```

If the four release files are already on this Mac, use the directory containing `ReplyLocal-Qwen.gguf`, `LICENSE`, `trained.json` and `SHA256SUMS`.

```sh
Scripts/bundle-qwen.sh /path/to/release
open "dist/ReplyLocal Qwen.app"
```

The first build fetches and verifies the macOS framework. Packaging checks the model before and after copying, signs the staged app, verifies the signature and runs two synthetic conversations with no Messages access. The prior build stays in place if those checks fail. A successful replacement prints the location of the previous bundle. The locally signed build is for this Mac and has no Developer ID notarization.

The bundle ID is `com.replylocal.mac.qwen`. You can skip permission prompts and paste a message manually. For Messages integration, grant permissions to this copy separately. Quit the original app if both copies try to bind the same shortcut.

## Verification

```sh
python3 -m unittest discover -s Training
# With the training packages installed, using only a tiny randomly initialized model
HF_HUB_OFFLINE=1 python3 Training/check_training.py
swift run -j 3 ReplyLocalTests
python3 Training/verify_export.py /path/to/release
"dist/ReplyLocal Qwen.app/Contents/MacOS/ReplyLocalApp" --check-model
```

These are functional checks. They do not establish that a new model drafts better replies. Review the recipient, language, names, times and commitments before sending.
