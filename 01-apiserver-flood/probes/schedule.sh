#!/bin/bash
# Runs on the control plane. Appends time,milliseconds,result to ~/schedule.csv.
set -u
limit=60

kube() {
  timeout 10 kubectl "$@" 2> /dev/null
}

has_node() {
  [ -n "$(kube get pod "$1" -o jsonpath='{.spec.nodeName}')" ]
}

schedule_pod() {
  local deadline=$((SECONDS + limit))
  while ((SECONDS < deadline)); do
    kube run "$1" --image=registry.k8s.io/pause:3.10.2 --labels=app=schedule-probe > /dev/null
    has_node "$1" && return
    sleep 0.2
  done
  return 1
}

delete_pods() {
  kube delete pods -l app=schedule-probe --grace-period=1 --wait=false > /dev/null
}

trap exit HUP INT TERM
trap 'delete_pods || echo "Could not delete the pods labelled app=schedule-probe" >&2' EXIT

while true; do
  sleep 30 &
  time=$(date -u +%FT%TZ)
  start=$(date +%s%3N)
  result=failed
  # A new name each time: a pod left over from an outage would look scheduled at once
  schedule_pod "schedule-probe-$start" && result=scheduled
  ms=$(($(date +%s%3N) - start))
  ((ms > limit * 1000)) && result=failed
  echo "$time,$ms,$result" >> ~/schedule.csv
  delete_pods
  wait
done
