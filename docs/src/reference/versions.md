# Versions

Every pinned version, and the file that pins it. This table and the manifests it
points at (the "Pinned in" column) are the **only** places version numbers live —
every other doc uses placeholders and links here. Bumps are handled by Renovate (see
[Upgrades](../operations/upgrades.md)); Renovate updates this table *and* the manifest
in lockstep, so the two never drift.

| Component | Version | Pinned in |
| --- | --- | --- |
| Talos Linux | `v1.14.8` | `talos/patch.yaml` + `talos/machine-patches/rem-4-patch.yaml` (installer image tags) |
| Kubernetes | `1.36.6` | `talos/gen-talos-objects.sh` (`--kubernetes-version`) |
| Cilium | `1.20.6` | `kubernetes/infrastructure/core/controllers/cilium/helm-release.yaml` |
| Flux | `v2.10.2` | `flux bootstrap --version` + `clusters/main/flux-system/gotk-components.yaml` |
| kube-vip | `v1.3.2` | `kubernetes/infrastructure/core/controllers/kube-vip/kube-vip.yaml` (image tag) |
| Rook (operator + cluster) | `v1.21.4` | `core/controllers/rook-ceph/operator.yaml` + `core/configs/rook-ceph/cluster.yaml` |
| ceph-csi-drivers | `1.1.0` | `core/controllers/rook-ceph/csi-drivers.yaml` |
| Ceph | `v20.2.5` (Tentacle) | `core/configs/rook-ceph/cluster.yaml` (`cephImage.tag`) |
| ZFS-LocalPV | `2.11.2` | `core/controllers/zfs-localpv/helm-release.yaml` (chart version) |
| cert-manager | `v1.22.0` | `core/controllers/cert-manager/oci-repo.yaml` (`ref.tag`) |
| Velero | `12.2.6` | `platform/controllers/velero/helm-release.yaml` (chart version) |
| velero-plugin-for-aws | `v1.14.5` | `platform/controllers/velero/helm-release.yaml` (`initContainers` image tag) |
| aws-cli | `2.44.3` | `platform/controllers/ddns/cronjob.yaml` (image tag) |
| victoria-metrics-k8s-stack | `0.100.2` | `platform/controllers/victoria-metrics/helm-release.yaml` (chart version) |
| Loki | `7.7.0` | `platform/controllers/loki/helm-release.yaml` (chart version) |
| Grafana | `15.5.0` | `platform/controllers/grafana/helm-release.yaml` (chart version) |
| Grafana Alloy | `1.17.0` | `platform/controllers/alloy/helm-release.yaml` (chart version) |
| prometheus-snmp-exporter | `9.22.0` | `platform/controllers/snmp-exporter/helm-release.yaml` (chart version) |
| Intel device plugins operator | `0.37.3` | `platform/controllers/intel-device-plugins/helm-release.yaml` (chart version) |
| Intel GPU plugin | `0.37.3` | `platform/configs/intel-device-plugins/gpu-device-plugin.yaml` (`spec.image` tag) |
| HAProxy (edge) | `3.4.9-alpine` | `terraform/modules/edge/images.tf` (container image tag) |
| CrowdSec (edge) | `v1.8.3` | `terraform/modules/edge/images.tf` (container image tag) |
| CrowdSec blocklist-mirror (edge) | `v0.0.6` | `terraform/modules/edge/images.tf` (container image tag) |
| CrowdSec SPOA bouncer (edge) | `v0.4.1` | `terraform/modules/edge/images.tf` (container image tag) |
| lego (edge) | `v5.10.3` | `terraform/modules/edge/images.tf` (container image tag) |
| node-exporter (edge) | `v1.13.1` | `terraform/modules/edge/images.tf` (container image tag) |
| Grafana Alloy (edge) | `v1.23.0` | `terraform/modules/edge/images.tf` (container image tag) |
| mc-router (edge) | `1.58.0` | `terraform/modules/edge/images.tf` (container image tag); kept with the cluster's by Renovate's `minecraft` group |
| CloudNativePG | `0.30.0` | `platform/controllers/cnpg/operator.yaml` (chart version) |
| plugin-barman-cloud | `0.9.0` | `platform/controllers/cnpg/plugin-barman-cloud.yaml` (chart version) |
| PostgreSQL | `19-standard-trixie` | `platform/configs/cnpg/image-catalog.yaml` (tag + digest) |
| PostgreSQL for Immich | `18-standard-trixie` | `platform/configs/cnpg/image-catalog.yaml` (tag + digest); held until VectorChord ships for 19, see [Postgres](../operations/postgres.md#major-upgrades) |
| mdBook | `v0.5.4` | `.github/workflows/docs.yml` (`MDBOOK_VERSION`) |
| APC NMC3 firmware (Smart-UPS) | `2.5.5.1` | on each UPS card — not tracked by Renovate; see [UPS](../operations/ups.md#firmware) |
| SMT1000 UPS firmware | `15.5` (ID1015) | on the UPS — not tracked by Renovate |
| SMX1500 UPS firmware | `16.5` (ID1050) | on the UPS — not tracked by Renovate |

## Pins that must move together

- **Talos ↔ Kubernetes** — each Talos release supports a range of Kubernetes versions;
  `--kubernetes-version` in `gen-talos-objects.sh` must sit inside the range of the Talos
  tag in `patch.yaml` (check the Talos support matrix). The two upgrade separately.
  Renovate tracks Talos, not Kubernetes, so the Kubernetes row is bumped by hand after
  `talosctl upgrade-k8s` — see [Talos & Kubernetes Upgrades](../operations/talos-upgrades.md).
- **Cilium chart ↔ bootstrap `helm install`** — the chart version in the `HelmRelease`
  must equal the `--version` in the [Cilium + Flux bootstrap](../bootstrap/cluster.md).
- **Rook operator ↔ cluster ↔ csi-drivers** — all move in lockstep; see
  [Rook-Ceph Values](../decisions/rook-ceph.md).
- **kube-vip image tag** — the generator command and the committed manifest carry the
  same tag; see [kube-vip Manifest](../decisions/kube-vip.md).
