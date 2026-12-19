#!/bin/bash
# Run inside a private scratch directory containing the Training files.
set -euo pipefail
umask 077
mkdir -p logs
exec 9>.submit.lock
flock -n 9 || { echo 'Another submission is in progress.' >&2; exit 1; }
python3 -m unittest discover
if [[ -s release/SHA256SUMS ]]; then
    echo 'This run already has an export. Use a new directory for a new run.' >&2
    exit 1
fi
for record in setup.job synth.job preflight.job train.job export.job; do
    if [[ -s "$record" ]]; then
        id=$(cat "$record")
        active=$(squeue -h -u "$USER" -o '%i')
        if grep -Fxq "$id" <<< "$active"; then
            echo "This run is already queued ($id)." >&2
            exit 1
        fi
    fi
done
export SCENARIOS="${SCENARIOS:-32768}"
if [[ -f scenarios.count && "$(cat scenarios.count)" != "$SCENARIOS" ]]; then
    echo 'Use the original SCENARIOS count to resume this run.' >&2
    exit 1
fi
echo "$SCENARIOS" > scenarios.count
options=(--parsable)
submit() {
    local stage="$1" record="$2" job
    job=$(sbatch "${options[@]}" "$stage.sbatch")
    job="${job%%;*}"
    echo "$job" > "$record.job"
    echo "$stage $job"
    options=(--parsable --dependency="afterok:$job" --kill-on-invalid-dep=yes)
}
if [[ ! -x engine/llama-server || ! -x trainenv/bin/python || ! -s logs/sha || ! -d ggufenv || ! -d llama-src ]]; then
    submit setup setup
fi
if [[ ! -s teacher.done || ! -s review.done || ! -s screened.jsonl ]]; then
    submit synthesize synth
fi
if [[ ! -s trained.json ]]; then
    submit preflight preflight
    submit train train
fi
submit export export
