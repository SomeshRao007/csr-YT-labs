#!/bin/bash
# Usage: rollout.sh MONITOR_IP
# Rolls the agent out one node at a time. When the ApiServerOverloaded alert
# fires, it stops and takes the agent off every node.
set -euo pipefail
[ $# -eq 1 ] || { sed -n '2,4s/^# //p' "$0" >&2; exit 1; }

lab=$(dirname "$(readlink -f "$0")")/..
. "$lab/probes/cluster.sh"
monitor=ubuntu@$1
soak=120

# Prints inactive, pending or firing, and nothing without an answer or the alert
alert_state() {
  on_monitor curl -sSf http://127.0.0.1:9090/api/v1/rules |
    jq -r '.data.groups[].rules[] | select(.name == "ApiServerOverloaded") | .state' || true
}

# An overloaded API server refuses the label, so watch the alert between attempts
add_node() {
  for _ in {1..10}; do
    kube label node "$1" telemetry-agent=on && return
    [ "$(alert_state)" != firing ] || return 1
    sleep 2
  done
  return 1
}

# A pending alert at the end has to clear or fire first
stays_calm() {
  local deadline=$((SECONDS + soak))
  while true; do
    case "$(alert_state)" in
      inactive) ((SECONDS < deadline)) || return 0 ;;
      pending) ;;
      *) return 1 ;;
    esac
    sleep 5
  done
}

phased_manifest() {
  agent_manifest | sed 's/^\( *\)serviceAccountName: telemetry-agent$/&\n\1nodeSelector:\n\1  telemetry-agent: "on"/'
}

roll_back() {
  echo "$(date -u +%T) stopping, rolling back"
  if retry kube label nodes -l telemetry-agent=on telemetry-agent- && delete_agent_pods && retry agents_gone; then
    echo "$(date -u +%T) the agent is gone from every node"
  else
    echo "The rollback did not finish, run recover.sh reset" >&2
  fi
}

[ "$(alert_state)" = inactive ] || { echo "ApiServerOverloaded is not inactive, not starting" >&2; exit 1; }
phased_manifest | kube_apply
for node in worker-1 worker-2 worker-3; do
  echo "$(date -u +%T) starting on $node"
  { add_node "$node" && stays_calm; } || { roll_back; exit 1; }
done
echo "Rolled out to every node"
