#!/bin/bash
# Usage: recover.sh MONITOR_IP COMMAND
#   flood          start the agent with 10 callers per node
#   admin          delete the DaemonSet with admin.conf
#   super-admin    delete the DaemonSet with super-admin.conf
#   revoke         take away the agent's permission to list pods
#   delete-pods    delete the DaemonSet, then its pods by hand
#   cut-off-aws    close port 6443 to the workers in the security group, delete both, reopen
#   cut-off-host   the same with a firewall rule on the control plane
#   reset          remove the agent, reopen the port and wait until the cluster is healthy
# Each recovery adds a line to ../results/recovery.csv. cut-off-aws and reset need TF_VAR_my_ip.
# After an interrupted recovery, run reset.
set -euo pipefail

lab=$(dirname "$(readlink -f "$0")")/..
. "$lab/probes/cluster.sh"
good_samples=6
give_up=600
block_limit=120

usage() { sed -n '2,12s/^# \{0,1\}//p' "$0" >&2; exit 1; }

monitor_time() {
  on_monitor date -u +%FT%TZ
}

delete_daemonset() {
  retry kube -n telemetry delete daemonset telemetry-agent --ignore-not-found --wait=false
}

delete_daemonset_as_super_admin() {
  retry on_node 10 sudo kubectl --kubeconfig /etc/kubernetes/super-admin.conf --request-timeout=30s \
    -n telemetry delete daemonset telemetry-agent --ignore-not-found --wait=false
}

revoke() {
  retry kube delete clusterrolebinding telemetry-agent --ignore-not-found --wait=false
}

agents_refused() {
  # Exits 1 when the answer is no
  [ "$(kube auth can-i list pods --as=system:serviceaccount:telemetry:telemetry-agent || true)" = no ]
}

delete_daemonset_and_pods() {
  delete_daemonset && delete_agent_pods
}

security_group_rule() {
  terraform -chdir="$lab/terraform" "$1" -input=false -auto-approve \
    -target=aws_vpc_security_group_ingress_rule.workers_to_apiserver > /dev/null
}

close_security_group() { security_group_rule destroy; }
open_security_group() { security_group_rule apply; }

close_host_firewall() {
  on_node 10 sudo iptables -w -I INPUT -p tcp --dport 6443 -s 10.50.1.11,10.50.1.12,10.50.1.13 -j DROP
}

open_host_firewall() {
  # shellcheck disable=SC2016
  on_node 10 'for ip in 10.50.1.11 10.50.1.12 10.50.1.13; do
    while sudo iptables -w -D INPUT -p tcp --dport 6443 -s $ip -j DROP 2> /dev/null; do :; done
  done'
}

# Prints when the current streak of fast answers began, if it is long enough
kubectl_ok_since() {
  on_monitor tail -n 300 /var/log/lab-probe/kubectl.csv |
    awk -F, -v start="$1" -v want="$good_samples" '
      $1 < start { next }
      $3 != 0 || $2 >= 1000 { good = 0; next }
      !good++ { first = $1 }
      END { if (good < want) exit 1; print first }'
}

# Open connections can survive a new rule, so check that the block really worked
report_block() {
  local start deadline=$((SECONDS + block_limit))
  start=$(monitor_time)
  while ((SECONDS < deadline)); do
    kubectl_ok_since "$start" > /dev/null && { echo "The block stopped the flood"; return; }
    sleep 2
  done
  echo "The block did NOT stop the flood within $block_limit s"
}

# Usage: cut_off CLOSE OPEN. Always reopens, or the workers would stay cut off.
cut_off() {
  local status=0
  { "$1" && report_block && delete_daemonset_and_pods; } || status=1
  retry "$2" || { echo "Port 6443 may still be closed to the workers, run reset" >&2; status=1; }
  return "$status"
}

cut_off_aws() { cut_off close_security_group open_security_group; }
cut_off_host() { cut_off close_host_firewall open_host_firewall; }

components_ready() {
  kube -n kube-system wait pod -l tier=control-plane --for=condition=Ready --timeout=5s > /dev/null
}

# Usage: measure NAME ACTION FLOOD_IS_OFF
measure() {
  local name=$1 action=$2 flood_is_off=$3
  local start since began=$SECONDS accepted=failed off=no kubectl_ok=no components=no
  start=$(monitor_time)
  "$action" && accepted=$((SECONDS - began))
  echo "$name: accepted_s=$accepted, waiting for the cluster"
  while ((SECONDS - began < give_up)); do
    [ "$off" = no ] && "$flood_is_off" && off=$((SECONDS - began))
    [ "$off" != no ] && [ "$components" = no ] && components_ready && components=$((SECONDS - began))
    kubectl_ok=no
    since=$(kubectl_ok_since "$start") && kubectl_ok=$(($(date -d "$since" +%s) - $(date -d "$start" +%s)))
    [ "$components" != no ] && [ "$kubectl_ok" != no ] && break
    sleep 2
  done
  [ -s "$results" ] || echo "method,start,accepted_s,flood_off_s,kubectl_ok_s,components_ok_s" > "$results"
  echo "$name,$start,$accepted,$off,$kubectl_ok,$components" | tee -a "$results"
}

nodes_ready() {
  local nodes
  nodes=$(kube get nodes --no-headers) || return 1
  [ -n "$nodes" ] && ! grep -qv ' Ready' <<< "$nodes"
}

reset() {
  local start
  retry open_security_group
  retry open_host_firewall
  delete_daemonset_and_pods
  retry kube label nodes worker-1 worker-2 worker-3 telemetry-agent-
  # Clears the restart back-off of the scheduler and controller manager
  retry on_node 10 sudo systemctl restart kubelet
  start=$(monitor_time)
  retry agents_gone
  retry components_ready
  retry nodes_ready
  retry kubectl_ok_since "$start" > /dev/null
  echo "Cluster is healthy"
}

[ $# -eq 2 ] || usage
monitor=ubuntu@$1
results=$lab/results/recovery.csv

case "$2" in
  flood) agent_manifest | kube_apply ;;
  admin) measure "$2" delete_daemonset agents_gone ;;
  super-admin) measure "$2" delete_daemonset_as_super_admin agents_gone ;;
  revoke) measure "$2" revoke agents_refused ;;
  delete-pods) measure "$2" delete_daemonset_and_pods agents_gone ;;
  cut-off-aws) measure "$2" cut_off_aws agents_gone ;;
  cut-off-host) measure "$2" cut_off_host agents_gone ;;
  reset) reset ;;
  *) usage ;;
esac
