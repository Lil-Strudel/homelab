# Observability

Metrics, logs, and dashboards for the cluster. Versions are in
[Reference → Versions](../reference/versions.md); why the stack sits in
`infrastructure/` rather than `apps/` is in
[Architecture → Observability](../architecture.md#observability).

There is **nothing to run by hand** — Flux brings every piece up from
`kubernetes/infrastructure/platform/controllers/`. This page is day-2: what runs, what it keeps,
and where to look when something is missing.

## What runs where

| HelmRelease | Namespace | Stage | Role |
| --- | --- | --- | --- |
| `victoria-metrics` (`victoria-metrics-k8s-stack`) | `victoria-metrics` | controllers | VM operator, `vmsingle` store, `vmagent` scraper, kube-state-metrics, node-exporter |
| `loki` | `loki` | controllers | Log store, single-binary mode |
| `grafana` | `grafana` | controllers | Dashboards and query UI |
| `alloy` | `alloy` | controllers | DaemonSet shipping pod logs to Loki |
| `snmp-exporter` (`prometheus-snmp-exporter`) | `snmp-exporter` | controllers | Translates SNMP from the UPS management cards into metrics |
| `VMServiceScrape`s | `rook-ceph`, `kube-system` | configs | Scrape targets for Ceph and Cilium |
| `VMScrapeConfig` `apc-ups` | `snmp-exporter` | configs | Points `snmp-exporter` at each UPS |
| `Ingress`es | `grafana`, `loki`, `victoria-metrics`, `alloy` | configs | HTTPS front door for each web endpoint |

The scrape CRs are `configs`, not `controllers`, because they are custom resources of the
VictoriaMetrics operator and would fail against CRDs that do not exist yet. The Ingresses
sit in `configs` for the neighbouring reason: they name a `ClusterIssuer`, which is itself
a `configs` resource.

Grafana is a **separate release** from the `victoria-metrics-k8s-stack` chart's bundled
Grafana subchart, which is disabled. Running it standalone keeps its version, storage, and
datasources independent of the metrics stack's release cycle. The stack's dashboard
ConfigMaps still land, because Grafana's dashboard sidecar watches all namespaces for the
`grafana_dashboard` label and the stack's dashboards are rewritten to the `VictoriaMetrics`
datasource UID.

The sidecar watches **ConfigMaps only**. The chart's own ClusterRole hardcodes read access
to every `Secret` in the cluster — including `flux-system/sops-age`, which decrypts the
whole repo — and its token sits in the Grafana pod. So the release binds to
`grafana-dashboard-reader` instead (`rbac.useExistingClusterRole`), a ClusterRole defined
next to it that grants ConfigMaps alone. A dashboard shipped as a Secret will not load;
ship it as a ConfigMap. Loki's rules sidecar is disabled for the same reason: its
ClusterRole grants every Secret too, and nothing here defines Loki rules.

## Access

Every web endpoint in the stack is reached over HTTPS through a Cilium `Ingress` holding a
Let's Encrypt certificate — see
[DNS & Certificates](./dns-and-certificates.md). The backing Services are `ClusterIP`; the
Ingress pins the LoadBalancer IP the hostname resolves to.

| URL | Backend | What it is |
| --- | --- | --- |
| `https://grafana.lilstrudel.io` | `grafana:80` | Dashboards and query UI |
| `https://vmsingle.lilstrudel.io` | `vmsingle-vm:8428` | VictoriaMetrics API and `vmui` |
| `https://loki.lilstrudel.io` | `loki-gateway:80` | Loki query and push API |
| `https://alloy.lilstrudel.io` | `alloy-syslog:12345` | `alloy-syslog` component UI and metrics |
| `https://hubble.lilstrudel.io` | `kube-system/hubble-ui:80` | Hubble network flow UI (see [Network flows](#network-flows-hubble)) |

`syslog.lilstrudel.io` (`10.69.65.43`) is the one endpoint that is not fronted this way. It
is the UDP 514 sink for the MikroTik devices, and an Ingress cannot carry UDP, so
`alloy-syslog` keeps a `LoadBalancer` Service. The Alloy chart publishes port 12345 on that
same Service, so the component UI stays reachable in plaintext on the LAN at
`http://10.69.65.43:12345` alongside the HTTPS route above.

In-cluster traffic does not go through any of this: Grafana's datasources and Alloy's
`loki.write` address the `ClusterIP` Services directly over cluster DNS.

Each service pins its LoadBalancer IP from the services range like anything else — see
`local.services` in `terraform/main.tf` for the allocations.

## Retention

Seven days, everywhere: `vmsingle`'s `retentionPeriod` and Loki's `retention_period`
(with the compactor's retention enabled) both hold a week. Storage is Ceph
(`ceph-block`), so nothing depends on which node a pod lands on.

## Pod security

Two namespaces need more than `baseline`:

| Namespace | Enforce | Why |
| --- | --- | --- |
| `victoria-metrics` | `privileged` | node-exporter needs `hostNetwork`, `hostPID`, and hostPath mounts to read node-level metrics. |
| `alloy` | `privileged` | Tailing `/var/log/pods` needs a hostPath mount and root — the path is root-owned on Talos. |
| `loki` | `baseline` | — |
| `grafana` | `baseline` | — |
| `snmp-exporter` | `restricted` | Nothing in it needs more. |

## What is scraped, and what is not

`vmagent` picks up the standard workload and node targets from the chart, plus the
`VMServiceScrape`s for Ceph (mgr + exporter) and Cilium (agent, operator, envoy). Cilium's
Helm values turn on `prometheus.metricsService` for the agent and operator: the agent runs
in `hostNetwork`, so without a Service there is nothing for a scrape CR to select.

Four of the chart's default control-plane targets are switched off on purpose, and their
absence is expected rather than a fault:

| Target | Why off |
| --- | --- |
| kube-proxy | Cilium is the kube-proxy replacement — there is nothing running to scrape. |
| kube-controller-manager, kube-scheduler | Talos binds them to localhost, unreachable from a scrape pod. |
| etcd | Talos requires client certificates the scrape pod does not hold. |

### UPSes

Both UPSes are scraped over SNMPv3 (`authPriv`, SHA + AES — the strongest pair NMC3 2.x
firmware offers) through `snmp-exporter`, using the `apcups` and `system` modules bundled
in its image. The chart's container args replace the image's default command, so the
release passes the bundled `snmp.yml` explicitly alongside the auth file from the
`snmp-exporter-auth` SOPS secret. The `apc-ups` `VMScrapeConfig` lists the cards by IP
with a `ups` label (`smt1000`, `smx1500`); adding a UPS is one more `staticConfigs`
entry there. The **APC UPS** dashboard (`uid: apc-ups`) ships as a ConfigMap beside the
exporter.

The scrape leaves the cluster from a node address on Trusted and lands on Management,
so it depends on the router's forward rule for SNMP to the UPS cards — see
[Network → Firewall](../reference/network.md#firewall). An `up == 0` for a `ups` target
with the exporter healthy is that rule, the card's SNMPv3 access list, or mismatched
credentials.

## Alerts

Alerts post to the `🔥・alerts` channel in the Discord server, through its "Oven Thermometer"
webhook. Two evaluators feed one Alertmanager:

- **vmalert** evaluates metric rules from `VMRule`s in any namespace, but only those
  labelled `alerts: discord`, so an app's rules can live beside its manifests. The chart's sync job keeps about 140 default alerting rules in the
  cluster, many for components Talos never exposes (controller manager, scheduler, etcd), so
  selecting everything would page on things that are absent by design.
- **Loki's ruler** evaluates log rules from the `loki-rules` ConfigMap
  (`platform/controllers/loki/rules.yaml`), mounted where single-binary Loki reads
  local rules for the `fake` tenant. The chart's rules sidecar stays off, because its
  ClusterRole would grant every Secret in the cluster.

Alertmanager's whole config, webhook included, is the SOPS secret `alertmanager-discord`,
which the `VMAlertmanager` reads through `configSecret`. Alerts are grouped by name,
repeated every 12 hours while firing, and announced again when they resolve. Alerts labelled
`notify: traffic` take their own route instead: one 🌐 message per source address, no
resolve message, repeated daily while the address keeps coming back.

| Rule source | Alerts |
| --- | --- |
| `VMRule` `edge` (`platform/configs/observability/edge-alerts.yaml`) | a scrape target down; the wildcard certificate under 21 days, or its metric missing; the community blocklist under 5,000 entries; local bans over 500; over 10 public connections a second; the clock unsynced; the root filesystem over 90% |
| `VMRule` `qbittorrent` (`apps/media/qbittorrent/alerts.yaml`) | qBittorrent not connectable for 15 minutes (firewalled, disconnected, or not reporting); gluetun restarted; a private torrent removed; 15 or more private torrents short of 72 hours' seeding (see [Decisions → Private Trackers](../decisions/private-trackers.md)) |
| `loki-rules` | the router's CrowdSec list not loaded for 2 hours; a failed geo-list refresh; DMZ egress denied by the allowlist; no edge logs for 30 minutes; any gluetun `ERROR` line |
| `loki-rules`, traffic | every internet connection that reaches HAProxy (`InternetConnection`, with the service it reached, or the TLS hostname it was dropped for), and every connection to the Minecraft port (`MinecraftConnection`) and each Minecraft login attempt with the player's name (`MinecraftLogin`), and every address the router drops on a public port (`InternetBlocked`, with the reason: `geo`, `crowdsec` or `connlimit`, from the drop rules' `public-blocked-*` log prefixes) |

Thresholds for bans and connection rates are first guesses, to be tuned against what the
public port actually sees.

To test the path end to end, post an alert straight to Alertmanager:

```bash
kubectl -n victoria-metrics exec vmalertmanager-vm-0 -c alertmanager -- \
  amtool alert add DiscordPathTest severity=info --annotation='summary="Test alert"' \
  --end="$(date -u -d '+5 min' +%Y-%m-%dT%H:%M:%SZ)" --alertmanager.url=http://localhost:9093
```

## Logs

Alloy runs as a DaemonSet (tolerating the control-plane taint, so all six nodes ship) and
discovers only the pods on **its own node**, via a field selector on `spec.nodeName`. It
reads container logs from `/var/log/pods`, parses them with the CRI stage, and writes to
the Loki gateway. Labels are `namespace`, `pod`, `container`, `node`, and a
`namespace/container` `job`.

Loki runs `SingleBinary` against the **Ceph RGW object store** — no read/write/backend
split, no caches. Chunks and the ruler share one bucket, claimed by an
`ObjectBucketClaim` (`loki-bucket`) beside the `HelmRelease`; the small `ceph-block` PVC
that remains holds only the ingester WAL and the tsdb cache.

Object storage is where log chunks belong here for a concrete reason: the RGW data pool
is **erasure-coded 2+1**, so a gigabyte of logs costs 1.5 GB raw instead of the 3 GB it
would cost on a replicated RBD volume. Loki is the largest bulk consumer in the cluster,
so that is the difference worth having.

The bucket name, endpoint, and credentials are never committed. The OBC writes them into
the `loki` namespace as a ConfigMap and a Secret, both injected with `extraEnvFrom`, and
the chart config references them as `${BUCKET_NAME}`, `${BUCKET_HOST}`, and friends —
expanded at startup by `-config.expand-env=true`. Claiming a bucket is covered in
[Storage](./storage.md#claiming-a-bucket).

> **Resizing Loki's PVC needs the StatefulSet deleted first.** `volumeClaimTemplates` is
> immutable, so a Helm upgrade that changes the size fails with *"updates to statefulset
> spec for fields other than 'replicas', … are forbidden"* and rolls back. Delete the
> StatefulSet and the PVC, then let Flux recreate them — which also means accepting the loss
> of whatever is still local. Chunks in object storage are unaffected.

A second Alloy release, `alloy-syslog`, runs as a **Deployment** rather than a DaemonSet
and does no discovery at all: it listens on UDP 514 (remapped to 1514 inside the
unprivileged container) for syslog from the MikroTik devices and labels it `job=routeros`,
plus `hostname`, `severity`, and `source_ip` off the syslog header. One message is dropped
before it reaches Loki — see [WAN RA MTU Syslog](../decisions/wan-ra-mtu.md).

## Keeping the log volume honest

Three sources will drown the others if left on their defaults. Each is turned down at the
source rather than filtered at query time, so the noise never costs ingest or storage.

### Ceph cluster log level

Ceph defaults `mon_cluster_log_level` to `debug`, which puts a `pgmap` line into the
cluster log every couple of seconds and an audit line for every admin-socket liveness
probe Rook makes against every mon. At `info` the mons emit the state changes, elections,
and health transitions worth reading and nothing else. Set via `cephConfig` on the
`CephCluster` — see [Rook-Ceph Values](../decisions/rook-ceph.md#ceph-cluster--the-divergences-we-keep).

The `debug_mon` daemon log is left at its default. It is a fraction of the cluster-log
volume and is what post-mortems are reconstructed from.

### Loki gateway access log

The gateway's nginx logs every request, and almost all of them are Alloy's own
`POST /loki/api/v1/push` — a shipper writing an access-log line that the shipper then
ships. `gateway.verboseLogging: false` switches nginx from unconditional logging to
`access_log … if=$loggable`, where `$loggable` is false for 2xx and 3xx:

```nginx
map $status $loggable {
  ~^[23]  0;
  default 1;
}
```

This is a **status filter, not a path or user-agent filter**, which is the reason to
prefer it. Every failed push still logs — a 429 from rate limiting, a 400 from a malformed
batch, a 500 from the backend — as does every failed query and every failed probe. Only
requests that succeeded are dropped, and a successful push is fully accounted for by
Loki's own ingest metrics.

### MikroTik WAN syslog

One upstream-generated warning accounts for the large majority of router syslog and is
dropped at `alloy-syslog`. The reasoning and the ways to see it anyway are in
[WAN RA MTU Syslog](../decisions/wan-ra-mtu.md).

## Network flows (Hubble)

Hubble is Cilium's flow observability layer. Every Cilium agent records the flows on its own
node; **Hubble Relay** aggregates them cluster-wide and **Hubble UI** draws the service map.
Both are enabled in the Cilium HelmRelease (`hubble.relay`, `hubble.ui`), so they share
Cilium's version and lifecycle. Relay talks to the agents over mTLS, with certificates issued
by a chart-managed CronJob rather than at template time, so Flux upgrades do not rotate them.

The UI is at `https://hubble.lilstrudel.io` (LAN or VPN only). For the CLI, port-forward Relay
and query the whole cluster at once instead of exec'ing into one node's agent:

```bash
kubectl -n kube-system port-forward svc/hubble-relay 4245:80 &
hubble observe --server localhost:4245 --namespace <ns> --verdict DROPPED -f
```

`hubble` is the standalone Hubble CLI. Without Relay, `kubectl -n kube-system exec <cilium-agent>
-- hubble observe` still works, but it only sees flows on that agent's node.

## Health check

```bash
kubectl -n victoria-metrics get pods
kubectl -n loki get pods
kubectl -n alloy get daemonset alloy
kubectl -n grafana get ingress grafana
kubectl get certificate -A
```

The Grafana admin credentials come from the `grafana-admin` SOPS secret in
`platform/controllers/grafana/`; see [Secrets](./secrets.md).
