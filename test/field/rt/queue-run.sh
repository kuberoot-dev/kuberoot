#!/bin/bash
# Runs the stand's work queue one command at a time, in order, for as long
# as it lives: /work/field-rt/queue.txt holds one shell command per line
# (run from /work/field-rt); lines may be appended while it runs. Each
# finished line goes to queue.done with its exit code and times, so a
# restarted runner continues after the last finished line.
# Usage: nohup queue-run.sh > logs/queue-run.log 2>&1 &
cd /work/field-rt
touch queue.txt queue.done
while :; do
  n=$(wc -l < queue.done)
  line=$(sed -n "$((n + 1))p" queue.txt)
  if [ -z "$line" ]; then
    [ -e queue.stop ] && exit 0
    sleep 30; continue
  fi
  start=$(date -u +%FT%TZ)
  echo "=== $start start [$((n + 1))] $line"
  bash -c "$line"
  rc=$?
  # A line that cannot be marked done would run again and again (a full
  # disk did this): stop instead.
  printf '%s\t%s\t%s\t%s\n' "$start" "$(date -u +%FT%TZ)" "$rc" "$line" >> queue.done ||
    { echo "=== $(date -u +%FT%TZ) cannot write queue.done: stopped"; exit 1; }
  echo "=== $(date -u +%FT%TZ) done rc=$rc [$((n + 1))]"
done
