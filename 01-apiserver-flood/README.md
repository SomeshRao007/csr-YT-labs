# API server flood

Can one badly configured DaemonSet take down a Kubernetes 1.38 control plane?

**Video:** not published yet · **Source incident:** [OpenAI, 11 Dec 2024](https://status.openai.com/incidents/ctrsv3lwd797/write-up)

**Yes.** With 50,000 pods in the cluster, a DaemonSet on 3 nodes that lists every pod broke it in all four runs. Read the [observations](results/README.md) for the numbers.

## Setup

Terraform builds a self-managed kubeadm cluster on EC2, plus a monitor machine outside it that keeps recording when the control plane dies.

| Machine | Default type | Runs |
|---|---|---|
| control-plane | m6a.xlarge | API server, etcd, scheduler |
| worker-1, worker-2 | m6a.large | CoreDNS |
| worker-3 | m6a.large | Load generators |
| monitor | t3.medium | Prometheus, Grafana, kubectl probe, SSH jump host |

It costs about $0.37 an hour in Mumbai (`ap-south-1`), so destroy it after every session.

You need Terraform 1.11 or later, the AWS CLI with credentials, an S3 bucket in `ap-south-1` for the state, and a quota of 12 vCPUs for "Running On-Demand Standard instances".

```bash
ssh-keygen -t ed25519 -f ~/.ssh/apiserver-flood
ssh-add ~/.ssh/apiserver-flood
export TF_VAR_my_ip=$(curl -s https://checkip.amazonaws.com)

cd terraform
terraform init -backend-config="bucket=YOUR_BUCKET"
terraform apply
```

The cluster is ready about 3 minutes after the apply ends. To watch a machine boot, run `sudo tail -f /var/log/cloud-init-output.log` on it.

`terraform output` prints the SSH commands and the Grafana address. Grafana is read-only, has no login, and opens only from your IP.

For a cheaper cluster to test the setup:

```bash
terraform apply -var control_plane_type=t3.medium -var worker_type=t3.small -var monitor_type=t3.small
```

If your IP changes, export `TF_VAR_my_ip` again and apply. For any other change, destroy first: Terraform would replace some machines and leave the rest attached to a cluster that no longer exists.

## Check it

On the control plane:

```bash
kubectl get nodes
kubectl get pods -A -o wide
```

All four nodes are `Ready`, and CoreDNS runs on worker-1 and worker-2. In Grafana, every line in "Targets up" is green.

`kubectl get tigerastatus` shows `tiers` as degraded. That is expected: it needs the Calico API server, which this lab leaves out.

## Break it

Load the cluster with fake nodes and pods. They come from [KWOK](https://kwok.sigs.k8s.io/), so only the API server and etcd see them. Copy the files over from your laptop, with the monitor's address from `terraform output`:

```bash
scp -r -J ubuntu@MONITOR_IP manifests probes/schedule.sh ubuntu@10.50.1.10:
scp -J ubuntu@MONITOR_IP probes/dns.sh ubuntu@10.50.1.13:
```

On the control plane, in `manifests/`:

```bash
kubectl apply -k kwok
kubectl wait --for=condition=Established crd/stages.kwok.x-k8s.io
kubectl apply -f https://github.com/kubernetes-sigs/kwok/releases/download/v0.8.0/stage-fast.yaml
kubectl apply -f demo-app.yaml -f fake-objects.yaml -f dns-load.yaml
./fake-objects.sh nodes 1000
./fake-objects.sh services 500
./fake-objects.sh pods 1 10000
```

Start the probes: `~/schedule.sh` on the control plane and `~/dns.sh` on worker-3. The monitor already probes `kubectl` and the demo app.

Then start the flood and raise the number of callers per node:

```bash
kubectl apply -f agent.yaml
kubectl -n telemetry set env ds/telemetry-agent CALLERS=10
```

For the step that breaks it, delete the DaemonSet, grow the cluster, and start the same flood again:

```bash
./fake-objects.sh pods 10001 50000
```

Two other ways to break it, at 10,000 pods with `CALLERS=100`:

- **The human mistake:** `kubectl apply -f flowschemas.yaml -l flood=exempt` stops the API server from throttling the agent.
- **A small control plane:** `terraform apply -var apiserver_memory_limit=2Gi` on a new cluster.

To save a run, note its start and end in UTC. Then, on your laptop in `probes/`:

```bash
./collect.sh MONITOR_IP my-run 2027-01-05T10:00:00Z 2027-01-05T10:05:00Z
./summary.sh ../results/my-run
```

## What happened

| Pods | Callers per node | `kubectl get nodes`, p50 | Result |
|---|---|---|---|
| 10,000 | 0 | 0.3 s | Healthy |
| 10,000 | 10 | 3.0 s | Slow |
| 10,000 | 100 | 5.4 s | Slow, throttled by the API server |
| 10,000 | 100, agent `exempt` | 1.0 s, worst 27 s | **Broken** |
| 10,000 | 100, 2 GiB memory limit | 3.8 s | **Broken** |
| 50,000 | 10 | 7 to 8 s | **Broken**, 4 runs out of 4 |

The demo app answered every probe in every flood run. DNS did too, except for 1% timeouts when we added heavy DNS load and pod churn. It failed completely only after CoreDNS was restarted with the API server off.

The [observations](results/README.md) explain how each one broke, what stayed up, and what the lab can't tell you.

## Get out of it

Run these on your laptop in `probes/`. Each one waits for the cluster and adds its timings to `results/recovery.csv`:

```bash
./recover.sh MONITOR_IP flood
./recover.sh MONITOR_IP revoke
./recover.sh MONITOR_IP reset
```

Run `./recover.sh` alone to see all six ways out. `reset` also clears the restart back-off, so the next run starts clean.

| What we did during the flood | Flood off after |
|---|---|
| Take away the agent's permission | 8 s |
| Delete the DaemonSet and its pods by hand | 17 s |
| Delete only the DaemonSet | 26 s in one run, 360 s in another |
| Close port 6443 with a firewall rule on the control plane | 32 s |
| Close port 6443 with the security group | Didn't stop it |

## Prevent it

- **Fix the agent:** `MODE=own-node` in `agent.yaml` makes each pod ask only for its own node's pods.
- **Cap it:** `kubectl apply -f flowschemas.yaml -l flood=cap`
- **Roll out one node at a time:** `./rollout.sh MONITOR_IP`, in `probes/`, puts the bad agent on one node and takes it off again when the `ApiServerOverloaded` alert fires.

All three kept the control plane working at 50,000 pods.

## Clean up

```bash
terraform destroy
ssh-keygen -R 10.50.1.10
aws resourcegroupstaggingapi get-resources --region ap-south-1 --tag-filters Key=lab,Values=apiserver-flood
```

The control plane keeps its address but gets a new host key, so the second command forgets the old one. The third may list deleted resources for a while after the destroy.
