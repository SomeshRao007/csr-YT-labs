# Observations

Recorded on 26 and 27 December 2026 with Kubernetes 1.38.0 on the cluster from the [lab README](../README.md): one m6a.xlarge control plane (4 vCPU, 16 GB), 3 real workers, 1,000 fake nodes. Every number comes from the files next to this one.

**Broken** means any of these, decided before the first run:

- the API server is OOM-killed, restarts or fails `/readyz`
- `kubectl get nodes` takes over 30 s, or fails for 2 minutes
- a new pod isn't scheduled within 60 s

## Answer

**Yes, one DaemonSet can still break a 1.38 control plane, on 3 nodes with 10 callers each, once the cluster holds 50,000 pods.** At 10,000 pods, API Priority and Fairness (APF) contains even 100 callers per node, unless someone exempts the agent or the API server is short of memory.

## Flood ladder

Each agent pod lists every pod in the cluster, with no limit, in a loop. "Callers" is per agent pod, and there are 3 agent pods.

| Folder | Pods | Callers | Change | kubectl p50 / max | API server memory, max | Result |
|---|---|---|---|---|---|---|
| `0-baseline` | 10,000 | 0 | | 0.3 / 0.4 s | 1.4 GB | Healthy |
| `1-callers-1` | 10,000 | 1 | | 0.3 / 0.4 s | 1.6 GB | Healthy |
| `2-callers-10` | 10,000 | 10 | | 3.0 / 4.6 s | 2.6 GB | Slow |
| `2-callers-100` | 10,000 | 100 | | 5.4 / 9.0 s | 2.9 GB | Slow, contained by APF |
| `3-pods-50000-no-flood` | 50,000 | 0 | | 0.3 / 0.3 s | 3.6 GB | Healthy |
| `3-pods-50000-callers-10` | 50,000 | 10 | | 6.9 / 12.8 s | 8.6 GB | **Broken** |
| `3-pods-50000-callers-10-run2` | 50,000 | 10 | | 8.2 / 16.6 s | 8.9 GB | **Broken** |
| `3-pods-50000-callers-10-run3` | 50,000 | 10 | | 6.8 / 15.0 s | 7.6 GB | **Broken** |
| `3-pods-50000-callers-10-run4` | 50,000 | 10 | | 8.2 / 11.5 s | 7.1 GB | **Broken**, stopped after 2 minutes |
| `4-memory-2gi-no-flood` | 10,000 | 0 | 2 GiB limit | 0.3 / 0.5 s | 0.9 GB | Healthy |
| `4-memory-2gi-callers-10` | 10,000 | 10 | 2 GiB limit | 3.0 / 3.8 s | 2.0 GB | Slow |
| `4-memory-2gi-callers-100` | 10,000 | 100 | 2 GiB limit | 3.8 / 7.0 s | 2.2 GB | **Broken** |
| `5-exempt-callers-10` | 10,000 | 10 | agent is `exempt` | 3.1 / 4.7 s | 2.6 GB | Slow |
| `5-exempt-callers-100` | 10,000 | 100 | agent is `exempt` | 1.0 / 27.4 s | 10.2 GB | **Broken** |

How each one broke:

- **50,000 pods, run 1:** 1 of 4 test pods wasn't scheduled within 60 s. The scheduler had just restarted.
- **50,000 pods, run 2:** the API server failed `/readyz`, then the kubelet killed it for failing its liveness probe.
- **50,000 pods, runs 3 and 4:** the API server failed `/readyz`. In run 3 the controller manager was in `CrashLoopBackOff`.
- **2 GiB limit, 100 callers:** the API server was OOM-killed twice in under 2 minutes, and 2 of 7 test pods weren't scheduled in time.
- **`exempt`, 100 callers:** a test pod started about 15 s after the flood wasn't scheduled within 60 s. The scheduler and controller manager restarted.

## What we learned

**1. The size of the answer matters more than the number of callers.** At 10,000 pods, going from 10 to 100 callers took kubectl from 3.0 to 5.4 s. Going from 10,000 to 50,000 pods with 10 callers took API server memory from 2.6 to between 7 and 9 GB, and broke the control plane.

**2. CPU runs out first.** 30 callers in total put the 4-core control plane at 100%, before anything failed.

**3. The API server mostly survives. The components that depend on it don't.** The scheduler and controller manager must keep renewing a leader lease through the API server. When it's too slow they log `Failed to renew lease` and exit. See `exited-components.log`.

**4. APF works until you switch it off.** With 100 callers it rejected about 9 requests a second with a 429, and memory stayed under 3 GB. With the agent in the `exempt` level there were no rejections, about 2,900 seats were in use, and memory passed 10 GB.

**5. Deleting the DaemonSet may not stop the flood.** The API server accepted the delete within 13 s in runs 2 and 3, but the controller manager has to remove the pods, and it was crash-looping or still catching up. The flood went on for about 6 minutes, until the workers were cut off from port 6443. In run 4 the controller manager was up, and the agents were gone 17 s after the delete.

**6. The data plane never noticed.** In every flood run the demo app and DNS answered every single probe. That covers DNS ladder step D1.

## API server fully off, and DNS

These runs had no flood: the API server was switched off by hand, with 50,000 pods in the cluster. The CoreDNS restarts were ours too. A node reboot would do the same.

| Folder | What we did | Result |
|---|---|---|
| `6-apiserver-off` | API server off for about 4 minutes, both CoreDNS containers restarted after 2.5 minutes | DNS worked until the restart, then every lookup failed |
| `7-node-local-dns-apiserver-off` | The same restart right after the API server went off, with NodeLocal DNSCache and a warm cache | The cache hid the failure for about 21 s |
| `d2-dnsperf-max` | DNS load as fast as one worker could send it, for 1 minute | CoreDNS answered about 29,000 queries/s, and the DNS probe had no failures |

**7. The demo app didn't need the API server.** It answered every probe while the API server was off.

**8. A running CoreDNS doesn't need it either, but a restarted one does.** CoreDNS answered from memory for 2.5 minutes without the API server. After the restart it logged `starting server with unsynced Kubernetes API` and answered SERVFAIL to everything. This is the fallback step D5, not a cascade that happened by itself.

**9. DNS came back later than the API server.** In `6-apiserver-off` lookups worked again 86 s after the API server was ready, and 67 s after in `7-node-local-dns-apiserver-off`.

**10. A node cache buys seconds, not safety.** NodeLocal DNSCache keeps good answers for 30 s. The probe kept getting answers for about 21 s, then failed like before. That is the pattern OpenAI described: caches hide a DNS failure until they expire.

## Recover: getting out of the flood

Recorded on 27 December 2026 on one new cluster, at 50,000 pods and 10 callers per node. Each run let the flood go for 3 minutes, then tried one way out. The cluster was reset between runs. Times are seconds from the start of the recovery, from `recovery.csv`.

| Folder | What we did | Action finished | Flood off | kubectl fast again |
|---|---|---|---|---|
| `8-recover-admin` | Delete the DaemonSet with `admin.conf` | 5 | **360** | 359 |
| `8-recover-super-admin` | Delete the DaemonSet with `super-admin.conf` | 15 | 26 | 27 |
| `8-recover-delete-pods` | Delete the DaemonSet, then its pods by hand | 17 | 17 | 16 |
| `8-recover-delete-pods-no-controller-manager` | The same, with the controller manager switched off by us | 23 | 23 | 27 |
| `8-recover-revoke` | Delete the agent's ClusterRoleBinding | 4 | 8 | 24 |
| `8-recover-cut-off-host` | Firewall rule on the control plane, delete both, remove the rule | 27 | 32 | 1 |
| `8-recover-cut-off-aws` | The same with the AWS security group | 149 | 149 | 148 |

"Flood off" means the agent processes are gone, or refused in the `revoke` run. "Fast" means six `kubectl get nodes` in a row under 1 s. The run without a controller manager is not in `recovery.csv`.

**11. We were never locked out, but the delete didn't always work.** Every delete was accepted within 23 s. With `admin.conf` the flood still went on for 6 minutes. The API server and controller manager had just restarted, and the controller manager needed almost 3 minutes to start its controllers. Its garbage collector, which removes the pods, then timed out loading the cluster's objects. See `8-recover-admin/controller-manager.log`.

**12. `super-admin.conf` was not what made the difference.** Its run was faster because the controller manager was already up. The two deletes took 5 s and 15 s to be accepted.

**13. The two commands that don't need the controller manager always worked.** Deleting the pods by hand, and taking away the agent's permission. After the second one the agents keep running, but each request gets a cheap 403.

**14. Removing the security group rule did not stop the flood.** After 2 minutes `kubectl` was still slow. AWS lets connections that are already open continue, and the agents reuse theirs. The cluster recovered only when the DaemonSet and pods were deleted. The firewall rule on the machine worked at once.

## Prevent: the same flood with one fix in place

| Folder | Fix | kubectl p50 / max | Control plane CPU, average | API server memory, max | Result |
|---|---|---|---|---|---|
| `9-prevent-cap` | APF level with 1 share for the agent | 0.35 / 0.7 s | 46% | 3.1 GB | Healthy |
| `9-prevent-own-node` | Each agent asks only for its own node's pods | 0.31 / 1.6 s | 23% | 3.1 GB | Healthy |
| `9-prevent-phased-rollout` | One node at a time, stop on an alert | 0.36 / 1.9 s | 66%, 100% at the peak | 4.7 GB | Stopped on the first node |

**15. The cap protects the cluster, not the agent.** Nearly all of the agent's requests got a 429. Fixing the request is the real repair. The cap also ended a flood that was already running: in a filmed run `kubectl get nodes` went from 10.4 s to 0.4 s.

**16. One node was enough to see the problem.** Ten callers on worker-1 took the control plane to 100% CPU. The `ApiServerOverloaded` alert stopped the rollout after 61 s, and the agent was gone 3 s later. In this lab one node is a third of the whole flood, so on a large cluster the first node would be much harder to notice.

## DNS under churn and load

| Folder | What we did | Result |
|---|---|---|
| `d3-churn-50` | Replaced about 28 fake pods a second for 2.5 minutes, 170 MiB CoreDNS limit | No failed lookups, CoreDNS memory stayed at about 95 MB |
| `d4-flood-dns-churn` | API flood, DNS load and churn together for 5 minutes, CoreDNS limit lowered to 110 MiB | The control plane broke, CoreDNS didn't restart, 19 of 1,798 lookups (1%) timed out |

**17. We could not make DNS fail by itself.** In D4 two test pods weren't scheduled in time and the scheduler and controller manager restarted, but CoreDNS kept answering from memory. Each was tried once. DNS failed only when CoreDNS was restarted while the API server was off.

## Limits

- **Small cluster:** 3 real workers and 1 control plane. The other nodes and pods are fake, made with KWOK.
- **Not the same request:** OpenAI never published the exact API call, so this is the same failure pattern, not a replay.
- **The repeats weren't on fresh clusters.** Run 1 had its own cluster. Runs 2 to 4 shared one with the `exempt` and 2 GiB runs, so its scheduler and controller manager had restarted before. That made their restart back-off longer, up to 5 minutes, and probably kept the flood going longer after the delete.
- **Each recovery and fix was run once,** all on one cluster that had already been through D3 and D4. How fast a plain delete works depends on the state of the controller manager at that moment.
- **`/readyz` was not probed on its own.** The failures come from Kubernetes events and pod status. For the 26 December runs those events weren't saved, so a "slow" run from that day may also have failed `/readyz` for a moment.
- **DNS load:** the load generator's own worker was at 97% CPU, so 29,000 queries/s is its limit, not the limit of CoreDNS.

## Not tested

- 100 callers at 50,000 pods. On 26 December that cluster was too overloaded to accept the change.
- The same flood on Kubernetes 1.32.

## Files in each folder

- `summary.txt`: failures and latency of the four probes. The times count successful probes only.
- `window.csv`: start and end of the recording. The 27 December flood runs start with the flood itself; the 26 December runs start after the agents had settled.
- `control-plane.txt`, `exited-components.log`, `cluster-state.txt`: container restarts, last log lines and pod states, taken just after the run. They list everything since the cluster started, not only this run.
- `*.csv`: the raw probe samples and Prometheus metrics.

`control-plane-events.csv` holds the Kubernetes events for the 27 December flood runs.
