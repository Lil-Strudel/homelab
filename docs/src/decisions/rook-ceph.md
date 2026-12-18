# Rook-Ceph Values

Rook-Ceph is installed with **Helm** via Flux `HelmRelease`s, so — unlike
[kube-vip](./kube-vip.md) — there's no generated YAML to keep byte-pristine; the
committed artifact is the **values**. The discipline: every value we set is a genuine
divergence from the chart default or a deliberate pin, each documented, and the one
file copied from upstream is copied **verbatim with a source link**. Versions live in
[Reference → Versions](../reference/versions.md); operations in
[Operations → Storage](../operations/storage.md).

## The three charts

Rook v1.20 splits into three charts across two repos. All Rook version numbers move
together; the CSI pieces track the operator chart's pinned subchart.

| HelmRelease | Chart | Repo | Version source |
| --- | --- | --- | --- |
| `ceph-operator` | `rook-ceph` | `charts.rook.io/release` | Latest release; chart `appVersion` = operator image |
| `ceph-cluster` | `rook-ceph-cluster` | `charts.rook.io/release` | Must match the operator chart exactly |
| `ceph-csi-drivers` | `ceph-csi-drivers` | `ceph.github.io/ceph-csi-operator` | The `ceph-csi-operator` dependency the `rook-ceph` chart pins |

Two version-string conventions live side by side, both intentional: Rook charts publish
**with** a `v` prefix, the ceph-csi-operator charts **without** one — the exact strings
are in [Reference → Versions](../reference/versions.md). Commands below use
`<ROOK_VERSION>` (the Rook pin) and `<CEPH_VERSION>` (the Ceph pin) from that table.

Verify the pins against the published indexes:

```bash
# Rook chart version + the operator image (appVersion) it ships:
curl -sL https://charts.rook.io/release/rook-ceph-<ROOK_VERSION>.tgz \
  | tar -xzO rook-ceph/Chart.yaml | grep -E '^version|^appVersion'
# The ceph-csi-operator subchart version the rook-ceph chart depends on:
curl -sL https://charts.rook.io/release/rook-ceph-<ROOK_VERSION>.tgz \
  | tar -xzO rook-ceph/Chart.yaml | grep -A2 'name: ceph-csi-operator'
```

**Bumping = moving all three in lockstep:** set operator + cluster to the new `vX.Y.Z`,
read that release's `ceph-csi-operator` dependency out of `Chart.yaml`, and set
`ceph-csi-drivers` to it. The drivers chart publishes on its own schedule, so Renovate's
`rook-ceph` group would pull it ahead of what Rook pins; `renovate.json` caps it with
`allowedVersions`, and the cap moves in the same commit as the Rook bump that raises the
dependency.

## The Ceph version ceiling

The Ceph pin is bounded by Rook, not by what Ceph has published. Rook v1.21 accepts
**Squid (19)**, **Tentacle (20)** and **Umbrella (21)** — its `supportedVersions` list — and
the operator rejects a `CephCluster` outside that set unless `cephImage.allowUnsupported` is
`true`, which we leave at `false`. Check the ceiling against the operator itself:

```bash
curl -sL https://raw.githubusercontent.com/rook/rook/<ROOK_VERSION>/pkg/operator/ceph/version/version.go \
  | grep -E 'Minimum|supportedVersions'
```

Ceph's own numbering adds a second constraint: `x.0.z` is a development release, `x.1.z`
a release candidate, and only `x.2.z` is stable. The pin tracks the stable line.

Umbrella's images are built on Rocky Linux 10 and need an `x86-64-v3` CPU (AVX2, BMI2,
FMA). Every node qualifies — the OptiPlexes' 9th/10th-gen Core i5s and rem-4's Xeon E5 v4 —
but a replacement node without AVX2 could not run a Ceph daemon.

Supported is not the same as working with every point release. Ceph 21.2.1 changed the
`mgrmap.standbys` field of `ceph status` to a list of strings, which Rook v1.21.4 cannot
parse: with a standby mgr, as here, the operator reports `HEALTH_ERR` and skips every
reconcile ([rook#19073](https://github.com/rook/rook/issues/19073)). Move to 21.2.1 only
with Rook v1.21.5 or later, in the same PR.

Renovate reads the tag as a plain Docker version and would otherwise climb to the newest
major, so `renovate.json` bounds `quay.io/ceph/ceph` with `allowedVersions` to the
supported line. Raising that bound is a deliberate step taken **after** a Rook release
adds support for the next Ceph major — the two move together, not independently.

## The CSI model changed in v1.20

The operator **no longer deploys the CSI drivers**
([operator chart docs](https://rook.io/docs/rook/v1.20/Helm-Charts/operator-chart/)):

1. `rook-ceph` installs the operator **and** the `ceph-csi-operator` subchart + CRDs
   (`csi.installCsiOperator: true`, the default).
2. `ceph-csi-drivers` creates the `Driver` CRs the ceph-csi-operator reconciles into
   provisioners. **Required** — without it, provisioning fails and the StorageClasses
   have no driver behind them.
3. `rook-ceph-cluster` creates the `CephCluster`, pools, and SCs.

### `ceph-csi-drivers` values — copied verbatim

Rook publishes a **required** recommended values file and warns the drivers *"will fail
if only configured with the chart defaults."* We copy it verbatim into the HelmRelease
`values:`. Re-fetch and diff on a bump:

```bash
curl -sL https://raw.githubusercontent.com/rook/rook/<ROOK_VERSION>/deploy/charts/ceph-csi-drivers/values.yaml
```

The load-bearing bits: driver names carry the operator-namespace prefix
(`rook-ceph.{rbd,cephfs}.csi.ceph.com`) to match the provisioner names the cluster chart
bakes into its StorageClasses, and `imageSet.name` points the drivers at the CSI sidecar
images the **operator** chart pins rather than the ceph-csi-operator's own defaults. NFS
and NVMe-oF are disabled.

## Auditing values against defaults

Rule for the operator and cluster charts: **only genuine divergences and deliberate pins
appear in `values:`.** A value that merely restates a chart default is noise and was
removed. To reproduce the audit:

```bash
curl -sL https://raw.githubusercontent.com/rook/rook/<ROOK_VERSION>/deploy/charts/rook-ceph/values.yaml
curl -sL https://raw.githubusercontent.com/rook/rook/<ROOK_VERSION>/deploy/charts/rook-ceph-cluster/values.yaml
```

### `ceph-operator` — no overrides

Everything we might pin already equals the chart default for our setup, so the
HelmRelease carries **no `values:` block** (`crds.enabled` / `csi.installCsiOperator`
default `true`; `csi.kubeletDirPath: /var/lib/kubelet` is the default and where Talos
keeps the kubelet dir; the operator image tag defaults to `appVersion`, fixed by the
chart pin).

### `ceph-cluster` — the divergences we keep

| Value | Default | Why we set it |
| --- | --- | --- |
| `cephImage.tag` (the Ceph pin) | same as chart default | **Pin, not divergence.** Guards against a chart bump silently moving the Ceph data-plane version. |
| `toolbox.enabled: true` | `false` | Debug shell (`ceph -s`) on a single-admin homelab. |
| `dashboard.enabled: true` | `true` | **Pin.** Explicit requirement; kept so a default change can't disable it. |
| `placement.all.tolerations` | none | Tolerate the Talos control-plane taint so OSDs schedule on all six nodes. |
| `storage` (`useAllDevices: false`, `deviceFilter: ^nvme0n1`) | `useAllDevices: true` | Claim only the 1 TB data NVMe, never the OS disk. |
| `cephConfig.mon.mon_cluster_log_level: info` | `debug` | Ceph's default cluster-log level is `debug`, which makes the mons the largest log source in the cluster by a wide margin. See [Operations → Observability](../operations/observability.md#ceph-cluster-log-level). |
| `security.cephx.daemon` (`KeyGeneration`, generation `2`) | no rotation | Rotates daemon keys to `aes256k`. Ceph 20.2.4 raises `HEALTH_ERR` on `aes` daemon keys, which stalls Rook upgrades. See [CephX key types](#cephx-key-types). |
| `security.cephx.csi.keyType: aes` | same as chart default | **Pin.** The kernel RBD/CephFS clients need Linux 7.0+ for `aes256k`. See [CephX key types](#cephx-key-types). |

### HelmRelease: `upgrade.disableWait`

Helm's wait on the `CephCluster` gives up after five minutes, but a Ceph version change
restarts every daemon one at a time and takes longer. The failed upgrade then holds
`core-configs` not-ready, and every later stage stays blocked behind it. With
`disableWait`, Helm applies the manifests and Rook carries out the rollout. Check
progress with `ceph versions` and the `CephCluster` phase, not the HelmRelease.

### What we deliberately **inherit** (removed from `values:`)

- **The object store.** The chart default is exactly what we want: a `ceph-objectstore`
  with a **3× replicated metadata pool** and an **erasure-coded 2+1 data pool**, one RGW
  gateway, and the `ceph-bucket` StorageClass for `ObjectBucketClaim`s. EC 2+1 stores
  1.5× rather than 3×, which is why bulk consumers like Loki's log chunks live here
  instead of on an RBD volume. The gateway is reached in-cluster at
  `rook-ceph-rgw-ceph-objectstore.rook-ceph.svc`; there is no Ingress, because nothing
  outside the cluster uses it.
- **The block pool and filesystem.** The chart default already defines exactly what we
  want: `ceph-blockpool` → `ceph-block` (RWO, cluster-default SC) and `ceph-filesystem`
  (RWX), both `size: 3` / `failureDomain: host`. The previous config re-specified both
  and in doing so **dropped the `csi.storage.k8s.io/…-secret-*` StorageClass
  parameters** the real defaults include — Helm replaces list values wholesale, so a
  partial restatement silently loses keys. Inheriting is more minimal *and* more correct.
- `mon.count: 3`, `mgr.count: 2`, `operatorNamespace: rook-ceph` — all already defaults.

## CephX key types

Ceph 20.2.4 fixes CVE-2025-30156 and reports `HEALTH_ERR` (`AUTH_INSECURE_SERVICE_KEY_TYPE`,
`AUTH_INSECURE_SERVICE_TICKETS`) while any daemon key still uses the legacy `aes` type.
Rook will not upgrade a cluster in `HEALTH_ERR`, so the move to 20.2.4 stopped
partway: some OSDs stayed on the old version, and the cluster stayed in that state.

`security.cephx.daemon` with `keyRotationPolicy: KeyGeneration` makes Rook re-key the
mons, mgrs, OSDs, MDS, RGW and `client.admin` once per `keyGeneration` value, using
Ceph's default type (`aes256k` on 20.2.4). Increase `keyGeneration` to rotate again.
Follow [Rook's procedure](https://rook.io/docs/rook/latest/Storage-Configuration/Advanced/cephx-key-rotation/).

The CSI keys stay on `aes` on purpose: kernel clients need Linux 7.0+ to use `aes256k`. The
`AUTH_INSECURE_CLIENT_KEY_TYPE` and `AUTH_INSECURE_KEYS_*` **warnings** remain until the
nodes run a 7.0+ kernel and the CSI keys rotate too. Expect `HEALTH_WARN`, not
`HEALTH_OK`, until then. `AUTH_INSECURE_ROTATING_SERVICE_KEY_TYPE` clears a few hours
after rotation.
