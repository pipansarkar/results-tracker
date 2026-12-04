#!/usr/bin/env bash
# One pipeline run on the Oracle VM: update code, run the tests (a failure
# skips the run, as on GitHub), then run the pipeline. Never two at once.
set -uo pipefail
APP=$HOME/results-tracker
CONF=$HOME/.config/results-tracker
LOG=$HOME/pipeline-logs/$(date +%F).log
exec 9>/tmp/results-pipeline.lock
flock -n 9 || { echo "$(date '+%F %T') previous run still going; skipped" >> "$LOG"; exit 0; }
exec >> "$LOG" 2>&1
echo "===== $(date '+%F %T') start $*"
cd "$APP"
old=$(sha1sum backend/requirements.txt)
git pull -q --ff-only || echo "git pull failed; using the current code"
[ "$old" = "$(sha1sum backend/requirements.txt)" ] || .venv/bin/pip install -q -r backend/requirements.txt
set -a; . "$CONF/env"; set +a
export GOOGLE_APPLICATION_CREDENTIALS="$CONF/service-account.json"
export BACKFILL_MINUTES=25 MAX_SUMMARIES=80 SUMMARY_MINUTES=16 RUN_MINUTES=65
cd backend
if ! ../.venv/bin/python -m pytest -q tests > /tmp/pipeline-tests.txt 2>&1; then
  tail -30 /tmp/pipeline-tests.txt; echo "TESTS FAILED: run skipped"; exit 1
fi
../.venv/bin/python run.py "$@"
echo "===== $(date '+%F %T') end (exit $?)"
find "$HOME/pipeline-logs" -name '*.log' -mtime +14 -delete
