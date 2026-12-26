# API server flood

Can one badly configured DaemonSet take down a Kubernetes 1.38 control plane?

**Video:** not published yet · **Source incident:** [OpenAI, 11 Dec 2024](https://status.openai.com/incidents/ctrsv3lwd797/write-up)

The cluster and its monitoring are ready. The flood itself comes next.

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

## Clean up

```bash
terraform destroy
ssh-keygen -R 10.50.1.10
aws resourcegroupstaggingapi get-resources --region ap-south-1 --tag-filters Key=lab,Values=apiserver-flood
```

The control plane keeps its address but gets a new host key, so the second command forgets the old one. The third may list deleted resources for a while after the destroy.
