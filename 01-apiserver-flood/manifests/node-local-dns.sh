#!/bin/bash
# Installs the upstream NodeLocal DNSCache on the real nodes
set -euo pipefail

curl -fsSL https://raw.githubusercontent.com/kubernetes/kubernetes/v1.38.0/cluster/addons/dns/nodelocaldns/nodelocaldns.yaml |
  sed -e 's/__PILLAR__LOCAL__DNS__/169.254.20.10/g' \
    -e 's/__PILLAR__DNS__SERVER__/10.96.0.10/g' \
    -e 's/__PILLAR__DNS__DOMAIN__/cluster.local/g' \
    -e 's/^      hostNetwork: true$/&\n      nodeSelector:\n        kubernetes.io\/os: linux/' |
  kubectl apply -f -
