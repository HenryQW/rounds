#!/usr/bin/env bash
# Two open questions in the Bouncer data folder of the eval workspace (BOUNCER_DATA=./data, BOUNCER_REPO=r).
set -euo pipefail
mkdir -p data/r
cat > data/r/questions.md <<'Q'
N-1 | local_a | Post the PR comment yourself? | Pick: yes | Default: no | at: 2026-12-02T10:00:00Z
N-2 | local_b | Which base for the hotfix? | Options: A=dev; B=staging | Pick: B | at: 2026-12-02T10:05:00Z
Q
