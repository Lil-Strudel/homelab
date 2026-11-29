# Backups (Velero)

[Velero](https://velero.io/) backs up **PVC data** off-cluster to AWS S3. Everything else in
the cluster is already declaratively recoverable from this repo via Flux, so only the data
inside PersistentVolumes (Rook-Ceph) needs off-site protection. Versions are in
[Reference → Versions](../reference/versions.md).

There is **nothing to run by hand** day-to-day — Flux brings Velero up from
`kubernetes/infrastructure/platform/controllers/velero/`, and the `schedules` in its `HelmRelease` run
the backups. This page covers what it captures, the S3 cost design, and how to restore.

## What it captures

The schedule templates include only `pods`, `persistentvolumeclaims`, and
`persistentvolumes`, with `defaultVolumesToFsBackup: false`. Velero's **File System Backup**
(Kopia uploader, run by the `node-agent` DaemonSet) copies the actual volume *data* into S3;
the pod objects are just the handle FSB needs to locate a volume on its node. Deployments,
ConfigMaps, namespaces, and the rest are **not** backed up — they come back from Git via Flux.

So a recovery is two moves: Flux redeploys the workloads, and Velero restores their PVC data.

### Backup is opt-in

`defaultVolumesToFsBackup: false` means a volume is copied **only** when its pod names it in
the `backup.velero.io/backup-volumes` annotation. The value is a comma-separated list of
**pod volume names**, not PVC names — the two routinely differ, and getting it wrong fails
silently, because a name that matches no volume is simply never copied:

| Namespace | Pod volume | PVC | Holds |
| --- | --- | --- | --- |
| `immich` | `library` | `immich-library` | the photo and video library |
| `vaultwarden` | `data` | `vaultwarden-data` | attachments, icons, the RSA keypair |
| `grafana` | `storage` | `grafana` | the Grafana database — dashboards and users |
| `media` | `config` | `<app>-config` | each media app's settings and database (Jellyfin, the arrs, qBittorrent, SABnzbd, Shoko, Seerr, Kavita, Komf, Shelfmark, qbit_manage, Cleanuparr) |
| `media` | `config`, `metadata` | `audiobookshelf-config`, `audiobookshelf-metadata` | Audiobookshelf's database, covers and backups |
| `media` | `data-dir` | `suwayomi-data` | Suwayomi's library database and extensions |
| `home-automation` | `config` | `home-assistant-config` | Home Assistant's `.storage`, automations, scripts and scenes |
| `home-automation` | `data` | `zigbee2mqtt-data` | The Zigbee device database and `coordinator_backup.json` |
| `home-automation` | `store` | `zwave-js-ui-store` | The Z-Wave node cache, settings and NVM backups |

Opting in per volume is what keeps that list short and the backup trustworthy. A cluster's
pods are overwhelmingly `emptyDir` scratch, projected ConfigMaps, and CSI socket directories;
sweeping all of them in copies data that restores to nothing, and every extra volume is one
more thing that can fail and mark the whole backup `PartiallyFailed`.

### What is deliberately not backed up

Three classes of volume are left out, each for its own reason:

- **Postgres** — barman owns it; see [The Postgres exception](#the-postgres-exception).
- **Caches and re-derivable data** — `immich-model-cache` holds CLIP and face-recognition
  weights that re-download from Hugging Face. The media library, `media-data`, is labelled
  `velero.io/exclude-from-backup`: everything in it can be fetched again, and it would dwarf
  everything else in the bucket.
- **Observability data** — `victoria-metrics`' `vmsingle-vm` and `loki`'s `storage-loki-0`.
  Loki's chunks already live in S3, so its PVC is only WAL and cache. Both are also rewritten
  continuously while a backup walks them: VictoriaMetrics merges and deletes TSDB parts as it
  goes, so Kopia descends into a directory that no longer exists, the volume is cancelled, and
  the backup then stalls until Velero's four-hour operation timeout expires. A file-system copy
  of a live TSDB would not be restorable even when it does complete.

Metrics history is therefore the one dataset here with no off-cluster copy. That is an accepted
loss — it is derived, bounded by retention, and cheap to start over. Protecting it properly
means [`vmbackup`](https://docs.victoriametrics.com/vmbackup/), which snapshots the TSDB
through VictoriaMetrics' own API, not a file-system walk.

### The Postgres exception

CloudNativePG databases are **excluded from Velero entirely**. Each `Cluster` carries

```yaml
inheritedMetadata:
  labels:
    velero.io/exclude-from-backup: "true"
```

which CNPG propagates to the pods *and* PVCs it creates, and which Velero honours over any
inclusion filter. Under an opt-in policy the volume data would be skipped regardless; the label
additionally keeps the pod and PVC *objects* out of the backup. Two reasons, and the second is
the important one:

- It would store the same data twice. Kopia deduplicates *within* the `velero/` repo only,
  so a Postgres volume copied there is entirely separate from what barman already wrote
  under `cnpg/`.
- **A file-system copy of a live `PGDATA` is not a backup.** Velero's FSB walks the tree
  while Postgres is writing it — no `pg_start_backup`, no WAL consistency, no PITR.
  Restoring from one is a coin flip. Postgres backs itself up properly; see
  [Postgres](./postgres.md#backups).

The label travels with the `Cluster`, which is why it is preferred over adding namespaces to
`excludedNamespaces` — Vaultwarden's attachment PVC lives in the same namespace and *is*
still backed up.

### The `minecraft` exception

The schedules carry `excludedNamespaces: [minecraft]`. Discovering volumes through running
pods cannot work for servers that sit at zero replicas most of the day, and file-system backup
does not quiesce a world it copies. Those worlds are backed up from inside their own pods
instead — see
[Decisions → Minecraft Scale-to-Zero](../decisions/minecraft-scale-to-zero.md#velero-cannot-back-up-a-sleeping-server).
The same blind spot would apply to any future workload that scales to zero.

## The S3 bucket

One bucket holds all off-cluster backups, created by Terraform (`terraform/backups.tf`) in the
`strudelan` account. It is deliberately generic (`homelab-backups-<suffix>`) and partitioned by
key prefix so consumers share it under their own prefix and their own scoped IAM user:

| Prefix | Written by | User |
| --- | --- | --- |
| `velero/` | Velero file-system backups | `homelab-velero` |
| `minecraft/` | In-pod restic backups of the worlds | `homelab-minecraft-backup` |
| `cnpg/<app>/` | CloudNativePG WAL archive + base backups | `homelab-cnpg-<app>` |

Postgres gets a user *per app* rather than one shared `cnpg` user, so a leaked database
credential reaches only that app's backups. The users are generated from a `for_each` over
`local.cnpg_apps`, so adding a database means adding one string.

### Why the Postgres users can list the whole bucket

Velero and Minecraft hold `s3:ListBucket` conditioned on their own key prefix. The Postgres
users deliberately do **not**: theirs is unconditioned on the bucket.

barman-cloud opens every WAL archive operation with a `HeadBucket` call. `HeadBucket` is
governed by `s3:ListBucket` but carries no `s3:prefix` context, so a prefix condition can
never match it — the request is denied and every backup fails with a 403 that surfaces only
as `exit status 4` from `barman-cloud-check-wal-archive`. AWS offers no way to scope a
bucket-level existence check to a prefix.

What this grants is key *listing* across the bucket, nothing more. `GetObject` and
`PutObject` stay pinned to `cnpg/<app>/`, so a compromised database credential can see that
other backups exist and when they ran, but cannot read, write, or delete any of them.

The bucket blocks all public access and encrypts objects with SSE (AES256). The Velero IAM user
is scoped to the bucket's `velero/*` prefix only.

### Deletion resistance

The bucket is **versioned**, so a delete issued with the cluster's credentials writes a delete
marker rather than destroying data — a compromised cluster cannot erase backup history with what
it holds. Velero keeps `s3:DeleteObject` so its own TTL expiry behaves normally; what it does not
have is `s3:DeleteObjectVersion`, `s3:PutBucketVersioning`, or `s3:PutLifecycleConfiguration`.
Those three are also written as an explicit `Deny`, which no future widening of the `Allow`
statements can override.

Superseded versions are cleaned up by a lifecycle rule at **30 days** — long enough to notice a
delete that should not have happened, short enough that old versions do not accumulate cost
forever.

A second unfiltered rule aborts **incomplete multipart uploads after 7 days**. It covers the
whole bucket rather than one prefix because Barman ships base backups as multipart uploads:
an interrupted one leaves orphaned parts that are billed but appear in no object listing.

## Retention and cost

Three tiers, each a schedule with its own TTL:

| Tier | Schedule | Kept |
| --- | --- | --- |
| daily | `0 2 * * *` | 3 days |
| weekly | `0 3 * * 0` | 14 days |
| monthly | `0 4 1 * *` | 120 days |

Velero (via Kopia) deletes backups when their TTL expires and reclaims the space during repo
maintenance. **S3 itself never expires objects** on the `velero/` prefix — the Kopia repository
is a shared, deduplicated store, so letting S3 delete objects out from under it would corrupt
the repo.

### Why Glacier Instant Retrieval, transitioned at 14 days

Cost is optimized with a single lifecycle rule: transition `velero/` objects to **Glacier
Instant Retrieval (GIR)** after 14 days. The reasoning depends on how the Kopia repo behaves:

- A backup only *writes* new deduplicated blobs and reads a small, locally-cached index. It
  **never reads old data blobs** — those are read only during a restore. So the bulk of the
  data is genuinely cold.
- With deduplication, a blob only survives past the 14-day weekly window if the **120-day
  monthly** tier still references it. Transitioning at day 14 therefore only ever moves
  truly-cold, monthly-tier data into GIR, where it then sits ~106 days (day 14 → 120) —
  comfortably past **GIR's 90-day minimum storage duration**, so no early-deletion fee. Daily
  and weekly churn expires in Standard and never trips a fee.
- GIR is ~68% cheaper than Standard per GB but stays **synchronously readable**, so restores
  are still immediate and Velero's own maintenance never breaks. Steady-state retrieval cost is
  effectively zero; a full disaster restore reads GIR at roughly $0.03/GB — a few dollars for
  the whole dataset.

### Why the `cnpg/` prefix gets no transition

The Glacier rule is filtered to `velero/` on purpose. A Postgres WAL archive is a large
number of small objects, and Glacier Instant Retrieval bills a **128 KB minimum per
object** — transitioning WAL segments would cost *more* than leaving them in Standard, not
less. Retention there is Barman's job instead: each `ObjectStore` carries a
`retentionPolicy`, and obsolete backups are removed after the next backup completes.

The unfiltered `expire-noncurrent-versions` rule does apply to `cnpg/`, so the same 30-day
delete-marker recovery window protects Postgres backups too.

Deep Archive is deliberately *not* used: its objects need an asynchronous restore before they
can be read, which would break Kopia's maintenance on the shared repo, and the extra saving
over GIR is negligible at homelab scale. At these data sizes the real cost levers are Kopia's
deduplication and the retention TTLs; the GIR rule is structured so it can only help, never add
fees.

## Credentials

The Velero IAM access key is created by Terraform and surfaced as two `sensitive` outputs
(`velero_access_key_id` / `velero_secret_access_key`). They are copied by hand into
`platform/controllers/velero/secret.sops.yaml` (a `cloud` credentials file, SOPS-encrypted to the admin
+ cluster keys); Flux decrypts it in-cluster. See [Secrets](./secrets.md). Terraform never
writes secrets into the cluster.

First-time bring-up (after `terraform apply`):

```bash
cd terraform
BUCKET=$(terraform output -raw backups_bucket)
terraform output -raw velero_access_key_id
terraform output -raw velero_secret_access_key
```

Put `$BUCKET` into the `backupStorageLocation.bucket` field of
`platform/controllers/velero/helm-release.yaml`, put the keys into the secret
(`sops platform/controllers/velero/secret.sops.yaml`), commit, then
`flux reconcile kustomization infra-controllers --with-source`.

## Plugin version

`velero-plugin-for-aws` is released in step with Velero: plugin v1.14 pairs with Velero
1.18, v1.15 with 1.19, and a mismatched pair is unsupported. The chart decides the Velero
version, so `renovate.json` caps the plugin below v1.15 until a chart release moves Velero to
1.19. Raise the cap in the same change that takes that chart bump.

## Health check

```bash
kubectl -n velero get pods                 # velero + one node-agent per node
velero backup-location get                 # default → Available
velero schedule get                        # daily / weekly / monthly
velero backup get                          # completed backups
```

To confirm the opt-in set is what you expect, list the volumes a given backup actually copied —
this should show the four volumes above and nothing else:

```bash
kubectl -n velero get podvolumebackups -l velero.io/backup-name=<backup> \
  -o custom-columns='NS:.spec.pod.namespace,POD:.spec.pod.name,VOL:.spec.volume,PHASE:.status.phase'
```

## Restore

List a backup's contents, then restore just the PVC data (Flux recreates the workloads):

```bash
velero backup describe <backup> --details
velero restore create --from-backup <backup> \
  --include-resources persistentvolumeclaims,persistentvolumes
```

Restore into a scratch namespace first (`--namespace-mappings old:new`) if you want to verify
data before touching the live namespace.

## Deferred

- **CSI Snapshot Data Movement** would give snapshot-consistent, pod-independent PVC backups
  (no need to include `pods`), but needs the external `snapshot-controller`, a Rook
  `VolumeSnapshotClass`, and Velero's `EnableCSI` feature. Left out to keep this lean.
- **Object Lock** (a retention period S3 itself enforces, binding even on the bucket owner) is
  not enabled. Versioning plus the scoped IAM `Deny` already covers the realistic threat — a
  compromised cluster credential — without the operational cost of objects that genuinely cannot
  be removed early.
