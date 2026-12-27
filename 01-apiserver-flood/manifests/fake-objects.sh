#!/bin/bash
set -euo pipefail

NODES=1000
SERVICES=500
# One kubectl sends its requests one after another
PARALLEL=10

usage() {
  cat >&2 <<USAGE
Usage: $0 COMMAND
  nodes COUNT             create fake nodes, $NODES for the pods below
  services COUNT          create headless Services, $SERVICES for the pods below
  pods FROM TO            create fake pods number FROM to TO
  churn PODS_PER_SECOND   replace fake pods until stopped with Ctrl+C
  clean                   delete everything
USAGE
  exit 1
}

node_manifest() {
  local name
  name=$(printf 'fake-%04d' "$1")
  cat <<YAML
---
apiVersion: v1
kind: Node
metadata:
  name: $name
  annotations:
    kwok.x-k8s.io/node: fake
  labels:
    type: kwok
spec:
  # All fake nodes share one range, so the 256 ranges of the cluster don't run out
  podCIDR: 10.244.255.0/24
  # Calico sizes Typha by the number of schedulable nodes
  unschedulable: true
  taints:
    - key: kwok.x-k8s.io/node
      value: fake
      effect: NoSchedule
status:
  # KWOK drops the IP if the hostname is missing
  addresses:
    - type: InternalIP
      address: 198.18.$(($1 / 250)).$(($1 % 250 + 1))
    - type: Hostname
      address: $name
YAML
}

service_manifest() {
  local app
  app=$(printf 'fake-%03d' "$1")
  cat <<YAML
---
apiVersion: v1
kind: Service
metadata:
  name: $app
  namespace: fake
spec:
  clusterIP: None
  # Keeps the DNS records if a fake node misses its heartbeats
  publishNotReadyAddresses: true
  selector:
    app: $app
  ports:
    - name: http
      port: 8080
YAML
}

pod_manifest() {
  local index=$(($1 - 1)) app node
  # The extra term puts the pods of one Service on different nodes
  app=$(printf 'fake-%03d' $(((index + index / NODES) % SERVICES + 1)))
  node=$(printf 'fake-%04d' $((index % NODES + 1)))
  cat <<YAML
---
apiVersion: v1
kind: Pod
metadata:
  name: $(printf 'fake-%05d' "$1")
  namespace: fake
  labels:
    app: $app
    app.kubernetes.io/name: $app
    app.kubernetes.io/part-of: shop
    app.kubernetes.io/version: 1.4.2
spec:
  nodeName: $node
  hostNetwork: true
  automountServiceAccountToken: false
  terminationGracePeriodSeconds: 0
  tolerations:
    - operator: Exists
  containers:
    - name: web
      image: registry.example.com/shop/web:1.4.2
      args: [--config=/etc/web/config.yaml, --listen=:8080]
      ports:
        - name: http
          containerPort: 8080
      env:
        - name: ENVIRONMENT
          value: production
        - name: LOG_LEVEL
          value: info
        - name: DATABASE_HOST
          value: postgres.shop.svc.cluster.local
        - name: CACHE_URL
          value: redis://redis.shop.svc.cluster.local:6379/0
        - name: REQUEST_TIMEOUT
          value: 30s
        - name: POD_NAME
          valueFrom:
            fieldRef:
              fieldPath: metadata.name
      resources:
        requests:
          cpu: 100m
          memory: 128Mi
        limits:
          memory: 256Mi
      readinessProbe:
        httpGet:
          path: /healthz
          port: http
        periodSeconds: 10
YAML
}

# Usage: send KIND FROM TO KUBECTL_ARGUMENTS...
send() {
  local kind=$1 from=$2 to=$3 pids=() offset pid
  shift 3
  for ((offset = 0; offset < PARALLEL && from + offset <= to; offset++)); do
    for ((i = from + offset; i <= to; i += PARALLEL)); do
      "${kind}_manifest" "$i"
    done | kubectl "$@" -f - > /dev/null &
    pids+=($!)
  done
  for pid in "${pids[@]}"; do
    wait "$pid"
  done
}

create_pods() {
  # Kubernetes deletes pods whose node does not exist
  kubectl get node "$(printf 'fake-%04d' "$NODES")" > /dev/null
  send pod "$1" "$2" create
}

last_pod() {
  local name
  name=$(kubectl get pods -n fake -o name | tail -n 1)
  name=${name:-fake-0}
  echo $((10#${name##*-}))
}

churn() {
  local last from=1 to
  last=$(last_pod)
  while true; do
    to=$((from + $1 - 1 < last ? from + $1 - 1 : last))
    sleep 1 &
    # Keep trying while the API server is down
    send pod "$from" "$to" replace --force --request-timeout=30s || true
    wait
    from=$((to < last ? to + 1 : 1))
  done
}

clean() {
  # Much faster than leaving the pods to the namespace deletion
  send pod 1 "$(last_pod)" delete --ignore-not-found --wait=false
  kubectl delete namespace fake --ignore-not-found
  kubectl delete nodes -l type=kwok --wait=false > /dev/null
}

case "${1:-} $#" in
  "nodes 2") send node 1 "$2" create ;;
  "services 2") send service 1 "$2" create ;;
  "pods 3") create_pods "$2" "$3" ;;
  "churn 2") churn "$2" ;;
  "clean 1") clean ;;
  *) usage ;;
esac
