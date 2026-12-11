# Streusel

Streusel is the Discord bot that household members and friends use to drive the
[media stack](./media.md): request TV and movies, get ebooks and audiobooks, and ask where a
download is. Its code, design and eval suite live in its own repository,
[Lil-Strudel/streusel-bot](https://github.com/Lil-Strudel/streusel-bot); this page is how it
runs here. The image is `ghcr.io/lil-strudel/streusel`, tracked in its manifest like every
other app image.

## What it does

- `/request`, `/status` and buttons call the bot's tools directly, with no model involved.
  Mentions, DMs and messages in her threads go to a model, which calls the same tools. Other
  messages never reach the model.
- A mention opens a thread on the message. Streusel asks what she needs to know, then works
  through every part of the request there; anyone can join in without mentioning her. Once
  everything requested in the thread is done she signs off and archives it.
- Every request gets one card that is edited as the request moves (Seerr → Sonarr/Radarr →
  download client, or Shelfmark for books): in the chat thread it was asked for in, or in its
  own thread in `#requests` for a slash command. The requester is pinged when it finishes.
- Books follow the [Shelfmark Agent](./shelfmark-agent.md) runbook, ported into code: the
  same search rules, release checks, content inspection, queueing and stall handling.
  Every downloaded epub has its metadata rewritten and Kavita's Book library is rescanned,
  every time, without being asked.
- Private-tracker releases are the admin's alone; see [Private trackers](#private-trackers).
- TV and movies are requested in Seerr *as the requester's own Seerr user*, so Seerr's per-user
  auto-approve and quotas decide what happens.

## Who may do what

Tiers come from Discord only. The admin is one Discord user ID; household and friend are two
server roles. A member with neither role gets nothing.

| | Friend | Household | Admin |
| --- | --- | --- | --- |
| Search, request TV/movies (as their Seerr user), books, status | yes | yes | yes |
| Book downloads per day | 5 | 20 | no limit |
| Model budget per day | $0.50, 15 messages | $2, 60 messages | $10 |
| Cancel, blocklist and search again | no | no | after pressing Confirm |

A shared cap of $15 a day covers everyone. When a budget runs out only free text stops;
slash commands and buttons keep working. The model never decides permissions: refusals come
from the bot's code, and an admin action runs only after the admin presses its Confirm button.

Members link their Seerr account themselves: in Seerr, *Settings → Notifications → Discord*,
paste their Discord user ID, then run `/link` in Discord. The admin can link someone with
`/admin link`.

## Private trackers

A private-tracker account is the admin's, so Streusel never downloads from one on its own.
A torrent counts as a private tracker's when its Prowlarr indexer is not in
`PUBLIC_TORRENT_INDEXERS` in `deployment.yaml`. Leaving a public indexer out costs only an
approval; listing a private one would let anyone download from it.

- Public, usenet and direct releases are tried first. Only when none is left does a request
  wait for the admin, with the card saying *Waiting for approval*.
- The admin gets a DM with up to three private releases that passed every check: name,
  indexer, size, seeders, freeleech or VIP, and how many private torrents have seeded for
  less than 72 hours, which is what a tracker's unsatisfied limit counts. *Use* starts one;
  *Decline* moves the request on to the releases set aside for the requester, or fails it.
- Nobody but the admin can pick or decline, the requester's card never names a private
  release, and the model never sees one. MyAnonamouse forbids discussing what it holds with
  non-members.
- A private torrent with no seeds is not cancelled; the admin is told once. If it fails, the
  admin is offered the remaining private releases.
- The admin's own requests go through the same DM.

## Where it runs

Everything is in `kubernetes/apps/media/streusel/`, under the `media` Kustomization.

| Piece | Why |
| --- | --- |
| `deployment.yaml` | One replica, `Recreate`: one Discord gateway session and one job runner. No service account token, so no Kubernetes API access at all. Runs as UID 1000 like Shelfmark, so rewritten epubs keep their owner. |
| `/data/media/books` mount | The only part of `media-data` it sees, read-write, for the epub fix. Mounting `media-data` pins the pod to rem-4. |
| `postgres-*.yaml` | Its own CNPG cluster, `streusel-pg`: user links, requests, jobs, conversations, usage. See [Postgres](./postgres.md). |
| `network-policy.yaml` | No ingress except webhooks from Sonarr, Radarr, Seerr and Jellyfin and scrapes from vmagent. Egress only to the apps it calls, its database, Discord and the Anthropic API. There is no `Ingress` and no LoadBalancer: the bot connects out to Discord. |
| `scrape.yaml`, `dashboard.yaml` | Metrics on port 9090 and the **Streusel** Grafana dashboard. |

Each app it calls admits it in its own policy, and the four webhook senders may reach its
port 8080. A missing edge on either side shows as a drop in `hubble observe` (see
[Media → Troubleshooting](./media.md#troubleshooting)).

## Secrets

`secret.sops.yaml` (`streusel`) holds Streusel's own credentials, so its access can be revoked
without touching anything else:

| Key | Source |
| --- | --- |
| `DISCORD_TOKEN` | Discord developer portal → the `streusel` application → Bot → Reset Token. Turn on the *Message Content* intent on the same page: replies in her threads don't mention her. |
| `DISCORD_GUILD_ID`, `DISCORD_ADMIN_ID`, `DISCORD_*_CHANNEL_ID`, `DISCORD_*_ROLE_ID` | Discord with Developer Mode on: right-click → Copy ID |
| `ANTHROPIC_API_KEY` | A key in its own Anthropic workspace with a spend limit |
| `SEERR_EMAIL`, `SEERR_PASSWORD` | A local Seerr user, `streusel`, with *Request*, *Manage Requests* and *Manage Users*. Seerr needs both Manage permissions to request on someone's behalf, and *Manage Users* to read the Discord ID `/link` matches |
| `QBITTORRENT_USERNAME`, `QBITTORRENT_PASSWORD` | qBittorrent's WebUI login |
| `KAVITA_API_KEY` | A Kavita user `streusel` with the Admin role, which Kavita requires to start a library scan → User settings → API key |
| `JELLYFIN_API_KEY` | Jellyfin → Dashboard → API Keys → `streusel` |
| `WEBHOOK_SECRET_SONARR`, `_RADARR`, `_SEERR`, `_JELLYFIN` | Generated; one per sender so each can be rotated alone |
| `ACTION_HMAC_KEY` | Generated; signs the admin's Confirm buttons |

Sonarr, Radarr, SABnzbd and Shelfmark offer a single API key each, so Streusel reads those
from `media-api-keys` rather than a copy; its clients only call an allowlist of endpoints.
Revoking Streusel there means rotating that app's key for every consumer.

Fill a placeholder without writing plaintext to disk:

```bash
sops set kubernetes/apps/media/streusel/secret.sops.yaml '["stringData"]["DISCORD_TOKEN"]' '"<TOKEN>"'
```

`streusel-pg-backup` takes the `streusel` entry of Terraform's `cnpg_access_key_ids` and
`cnpg_secret_access_keys` outputs, as for [Jellystat](./media.md#secrets).

**Rotating a credential:** create the new one, `sops set` it, push, wait for the rollout,
then revoke the old one. At start Streusel makes one authenticated read per app; a failure
DMs the admin and shows in the log as `credential check failed`.

## Webhooks

Webhooks only tell Streusel that something changed; it then asks the apps what. Set them up
once in each app, with the secret from `secret.sops.yaml` (`sops -d` to read it):

| App | Where | Settings |
| --- | --- | --- |
| Sonarr | Settings → Connect → Webhook | URL `http://streusel:8080/hooks/sonarr`, username `streusel`, password `WEBHOOK_SECRET_SONARR`; On Grab, On File Import, On Import Complete, On Download Failure, On Manual Interaction Required |
| Radarr | Same | URL `http://streusel:8080/hooks/radarr`, password `WEBHOOK_SECRET_RADARR` |
| Seerr | Settings → Notifications → Webhook | URL `http://streusel:8080/hooks/seerr`, Authorization header `WEBHOOK_SECRET_SEERR`, the default JSON payload; request approved, declined, available, failed |
| Jellyfin | Webhook plugin → Add Generic Destination | URL `http://streusel:8080/hooks/jellyfin`, header `X-Streusel-Token: WEBHOOK_SECRET_JELLYFIN`, notification type *Item Added*, template `{"NotificationType":"{{NotificationType}}"}` |

Without webhooks Streusel still works: it re-checks every open request every five minutes,
and every 15 seconds while one downloads.

## Health check

```bash
kubectl -n media get pods -l app=streusel
kubectl -n media logs deploy/streusel | grep -E '"level":"(WARN|ERROR)"'
kubectl -n media get cluster streusel-pg
```

`/readyz` on port 9090 is ready once the Discord gateway is connected and the database
answers. A log line's `trace_id` ties together everything one interaction did.

## Troubleshooting

- **Pod not ready, log says `config: missing …`:** a secret key is empty or still
  `REPLACE_ME`.
- **A card stops updating:** check the request's jobs, oldest first:
  `kubectl -n media exec streusel-pg-1 -c postgres -- psql streusel -c "select kind, attempts, run_after, last_error from jobs where done_at is null order by id"`.
- **"may be the wrong book":** the downloaded epub names a different title or author. The file
  is left untouched at the path in the message; delete it or keep it by hand.
- **A user is refused:** refusals are in `audit_log` with the tool and the tier they needed.
