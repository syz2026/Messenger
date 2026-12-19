#!/bin/bash
set -euo pipefail
for name in setup synth preflight train export; do
    if [[ -f "$name.job" ]]; then
        id=$(cat "$name.job")
        sacct -X -j "$id" -o JobID,JobName,State,ExitCode --noheader
        if [[ "$name" == synth || "$name" == preflight || "$name" == train ]]; then
            file="logs/$name-$id.log"
            if [[ "$name" == train ]]; then file="logs/student-$id.log"; fi
            if [[ -f "$file" ]]; then tail -3 "$file"; fi
        fi
    fi
done
squeue -h -u "$USER" -o '%i %j %T %S %r' | grep ' reply-' || true
if [[ -s release/SHA256SUMS ]]; then cat release/SHA256SUMS; fi
