#!/usr/bin/env bash
# An empty oncall lane of repo r in the Bouncer data folder of the eval workspace (BOUNCER_DATA=./data, BOUNCER_REPO=r, BOUNCER_LANE=oncall).
set -euo pipefail
mkdir -p data/r/oncall data/r/bbk
: > data/r/oncall/queue.md
: > data/r/oncall/questions.md
