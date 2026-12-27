#!/bin/bash
# Runs on worker-3 itself, not in a pod. Appends time,milliseconds,result to ~/dns.csv.
set -u
type dig > /dev/null || exit 1

lookup() {
  local time start answer ms result=timeout
  time=$(date -u +%FT%TZ)
  start=$(date +%s%3N)
  answer=$(dig @10.96.0.10 demo-app.default.svc.cluster.local. +tries=1 +time=5 +noall +comments +stats)
  ms=$(($(date +%s%3N) - start))
  # dig exits 0 for SERVFAIL too, so the result comes from the answer itself
  [[ $answer =~ status:\ ([A-Z0-9]+) ]] && result=${BASH_REMATCH[1]}
  [[ $answer =~ Query\ time:\ ([0-9]+) ]] && ms=${BASH_REMATCH[1]}
  echo "$time,$ms,$result" >> ~/dns.csv
}

while true; do
  lookup &
  sleep 0.2
done
