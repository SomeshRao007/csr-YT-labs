# Shared by recover.sh and rollout.sh, which set $lab and $monitor.
# shellcheck shell=bash disable=SC2154

on_monitor() {
  ssh -n -o ConnectTimeout=10 "$monitor" "$@"
}

# Usage: on_node LAST_PART_OF_THE_IP COMMAND...
on_node() {
  ssh -n -o ConnectTimeout=10 -J "$monitor" "ubuntu@10.50.1.$1" "${@:2}"
}

kube() {
  on_node 10 kubectl --request-timeout=30s "$@"
}

kube_apply() {
  ssh -o ConnectTimeout=10 -J "$monitor" ubuntu@10.50.1.10 kubectl --request-timeout=30s apply -f -
}

# The flood that broke the cluster at 50,000 pods
agent_manifest() {
  sed '/name: CALLERS/{n;s/"1"/"10"/}' "$lab/manifests/agent.yaml"
}

# Keeps trying for 5 minutes, because the API server may refuse the first calls
retry() {
  local deadline=$((SECONDS + 300))
  until "$@"; do
    ((SECONDS < deadline)) || return 1
    sleep 2
  done
}

agents_gone() {
  local worker count
  for worker in 11 12 13; do
    # pgrep exits 1 when it counts 0, and a failed SSH prints nothing
    count=$(on_node "$worker" pgrep -cx telemetry-agent) || true
    [ "$count" = 0 ] || return 1
  done
}

# Does not need the controller manager, which is often down during the flood
delete_agent_pods() {
  retry kube -n telemetry delete pods -l app=telemetry-agent --wait=false
}
