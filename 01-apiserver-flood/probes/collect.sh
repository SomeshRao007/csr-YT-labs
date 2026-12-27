#!/bin/bash
# Usage: collect.sh MONITOR_IP NAME START END
# START and END are UTC, like 2027-01-05T10:00:00Z. Writes ../results/NAME/.
set -euo pipefail
[ $# -eq 4 ] || { sed -n '2,3s/^# //p' "$0" >&2; exit 1; }

monitor=ubuntu@$1
start=$(date -u -d "$3" +%FT%TZ)
end=$(date -u -d "$4" +%FT%TZ)
out=$(dirname "$0")/../results/$2
step=5
# Prometheus returns at most 11,000 points per series
max_range=$((10000 * step))

queries() {
  cat <<'EOQ'
api_latency_p50        histogram_quantile(0.50, sum by (le, verb) (rate(apiserver_request_duration_seconds_bucket{verb!="WATCH"}[30s])))
api_latency_p99        histogram_quantile(0.99, sum by (le, verb) (rate(apiserver_request_duration_seconds_bucket{verb!="WATCH"}[30s])))
api_requests           sum by (code) (rate(apiserver_request_total[30s]))
apf_rejected           sum by (priority_level) (rate(apiserver_flowcontrol_rejected_requests_total[30s]))
apf_queued             sum by (priority_level) (apiserver_flowcontrol_current_inqueue_requests)
apf_seats              sum by (priority_level) (apiserver_flowcontrol_current_executing_seats)
apiserver_memory       max by (node) (process_resident_memory_bytes{job="apiserver"})
apiserver_memory_host  max by (node) (lab_apiserver_resident_memory_bytes)
apiserver_restarts     max by (node) (lab_apiserver_restarts)
etcd_latency_p99       histogram_quantile(0.99, sum by (le, operation) (rate(etcd_request_duration_seconds_bucket[30s])))
etcd_db_size           max by (node) (etcd_mvcc_db_total_size_in_bytes)
node_cpu               1 - avg by (node) (rate(node_cpu_seconds_total{mode="idle"}[30s]))
control_plane_sent     sum by (node) (rate(node_network_transmit_bytes_total{node="control-plane", device=~"en.*|eth.*"}[30s]))
coredns_responses      sum by (rcode) (rate(coredns_dns_responses_total[30s]))
coredns_latency_p99    histogram_quantile(0.99, sum by (le, node) (rate(coredns_dns_request_duration_seconds_bucket[30s])))
coredns_memory         max by (node) (process_resident_memory_bytes{job="coredns"})
coredns_start_time     max by (node) (process_start_time_seconds{job="coredns"})
up                     max by (job, node) (up)
EOQ
}

probe_log() {
  ssh -n "${@:2}" "cat $1" | awk -F, -v start="$start" -v end="$end" '$1 >= start && $1 <= end'
}

query_range() {
  local from to last
  from=$(date -d "$start" +%s)
  last=$(date -d "$end" +%s)
  echo time,series,value
  while ((from <= last)); do
    to=$((from + max_range < last ? from + max_range : last))
    jq -nr --arg query "$1" '"query=\($query | @uri)"' |
      ssh "$monitor" curl -sSf -d @- -d "start=$from" -d "end=$to" -d "step=$step" http://127.0.0.1:9090/api/v1/query_range |
      jq -r '.data.result[] | (.metric | to_entries | map("\(.key)=\(.value)") | join(" ")) as $series
        | .values[] | "\(.[0] | todate),\($series),\(.[1])"' || return
    from=$((to + step))
  done
}

status=0
missed() {
  echo "Could not collect $1" >&2
  status=1
}

mkdir -p "$out"
probe_log /var/log/lab-probe/kubectl.csv "$monitor" > "$out/kubectl.csv" || missed kubectl
probe_log /var/log/lab-probe/http.csv "$monitor" > "$out/http.csv" || missed http
probe_log schedule.csv -J "$monitor" ubuntu@10.50.1.10 > "$out/schedule.csv" || missed schedule
probe_log dns.csv -J "$monitor" ubuntu@10.50.1.13 > "$out/dns.csv" || missed dns

while read -r name query; do
  query_range "$query" > "$out/$name.csv" || missed "$name"
done < <(queries)
exit $status
