# csr-YT-labs

AI infrastructure on Kubernetes: I build it in my lab, measure it, and break it on purpose.

These are the labs behind my YouTube channel, [@someshrao_fyi](https://www.youtube.com/@someshrao_fyi). Each one has its own folder with the manifests, the commands and the raw numbers, so you can run it yourself.

## Labs

None published yet. Each lab is added here with a link to its video.

| Lab | Pillar | Video |
|---|---|---|

**Pillars**

- **Outage, Reproduced:** a public incident rebuilt in a lab cluster, then broken, traced and fixed.
- **Inference, Measured:** an open-weight model served from my own GPU, with the numbers and the cost.
- **Agent Jail:** an AI agent given real cluster access inside a sandbox, and what stopped it.

## Before you run anything

These labs break clusters on purpose. Use a throwaway local cluster, never one you care about.

## Names and addresses

Everything here is made up for the lab. Nothing comes from an employer or a customer.

- Hostnames use `example.com` or `.test`.
- Public IPs in examples use the documentation ranges: `192.0.2.0/24`, `198.51.100.0/24` and `203.0.113.0/24`.

## Adding a lab

Copy `_template/` to `NN-short-name/`, for example `01-api-server-flood/`, and add a row to the table above.
