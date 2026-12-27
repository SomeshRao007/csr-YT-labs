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

## Limits

- **Small cluster:** 3 real workers and 1 control plane. The other nodes and pods are fake, made with KWOK.
- **Not the same request:** OpenAI never published the exact API call, so this is the same failure pattern, not a replay.
- **The repeats weren't on fresh clusters.** Run 1 had its own cluster. Runs 2 to 4 shared one with the `exempt` and 2 GiB runs, so its scheduler and controller manager had restarted before. That made their restart back-off longer, up to 5 minutes, and probably kept the flood going longer after the delete.
- **`/readyz` was not probed on its own.** The failures come from Kubernetes events and pod status. For the 26 December runs those events weren't saved, so a "slow" run from that day may also have failed `/readyz` for a moment.
- **DNS load:** the load generator's own worker was at 97% CPU, so 29,000 queries/s is its limit, not the limit of CoreDNS.

## Not tested

- 100 callers at 50,000 pods. On 26 December that cluster was too overloaded to accept the change.
- DNS under constant pod churn (D3), and the flood, DNS load and churn together (D4).
- The same flood on Kubernetes 1.32.

## Files in each folder

- `summary.txt`: failures and latency of the four probes. The times count successful probes only.
- `window.csv`: start and end of the recording. The 27 December flood runs start with the flood itself; the 26 December runs start after the agents had settled.
- `control-plane.txt`, `exited-components.log`, `cluster-state.txt`: container restarts, last log lines and pod states, taken just after the run. They list everything since the cluster started, not only this run.
- `*.csv`: the raw probe samples and Prometheus metrics.

`control-plane-events.csv` holds the Kubernetes events for the 27 December flood runs.
