# Media

The media stack runs in one namespace, `media`, from `kubernetes/apps/media/` under its own
Flux Kustomization (`clusters/main/media.yaml`). Everything is pinned to rem-4, because
everything mounts the one ZFS dataset that holds the library. Why the node and the pool look
the way they do is in [Decisions → Media Node](../decisions/media-node.md); running the pool
is [Storage (ZFS)](./zfs.md). Versions of the pieces Renovate tracks through a chart are in
[Reference → Versions](../reference/versions.md); app images are tracked in their manifests.

## What runs

| App | Hostname | Does |
| --- | --- | --- |
| Jellyfin | `jellyfin.lilstrudel.io` | Plays movies, TV and anime; QSV transcoding on the Arc A40 |
| Seerr | `seerr.lilstrudel.io` | Requests, approved into Sonarr and Radarr |
| Shoko | `shoko.lilstrudel.io` | AniDB metadata for the anime folders, served to Jellyfin by Shokofin |
| Sonarr | `sonarr.lilstrudel.io` | TV and anime series |
| Radarr | `radarr.lilstrudel.io` | Movies and anime movies |
| Prowlarr | `prowlarr.lilstrudel.io` | Indexers, synced into Sonarr and Radarr |
| Bazarr | `bazarr.lilstrudel.io` | Subtitles, written next to the media |
| Recyclarr | — (no ingress) | Syncs TRaSH quality profiles, custom formats and naming daily |
| qBittorrent | `qbittorrent.lilstrudel.io` | Torrents, only through ProtonVPN |
| SABnzbd | `sabnzbd.lilstrudel.io` | Usenet, off the VPN |
| Byparr | — (in-cluster) | Cloudflare solver for Prowlarr and Suwayomi (FlareSolverr API) |
| qbit_manage | `qbit-manage.lilstrudel.io` | Torrent tagging, share limits, orphan cleanup |
| Cleanuparr | `cleanuparr.lilstrudel.io` | Removes stalled, fake and malicious downloads from the arr queues |
| Kavita | `kavita.lilstrudel.io` | Manga, webtoons and ebooks |
| Komf | — (in-cluster) | Kavita metadata from MangaUpdates, AniList, MangaDex and Webtoons |
| Audiobookshelf | `audiobookshelf.lilstrudel.io` | Audiobooks and podcasts |
| Shelfmark | `shelfmark.lilstrudel.io` | Ebook and audiobook search and downloads |
| Suwayomi | `suwayomi.lilstrudel.io` | Manga and webtoon sources; downloads CBZs for Kavita |
| Jellystat | `jellystat.lilstrudel.io` | Jellyfin watch history and stats, on its own CNPG cluster |
| Streusel | — (Discord only) | The Discord bot that requests and follows media for household and friends; see [Streusel](./streusel.md) |

Every hostname is internal: a pinned IP in the `10.69.65.50`–`.65` media band in
`local.services`, reachable from the Home VLAN and WireGuard.

## The library: one dataset

All media and all downloads live on one PVC, `media-data`, on the `zfs-shared` class. It has
to be one dataset, because hardlinks and atomic moves do not cross filesystems, and a ZFS
dataset is a filesystem. Do not split it into child datasets.

```
/data
├── torrents/{movies,tv,anime,anime-movies,books,audiobooks}
├── usenet/{incomplete,complete/{movies,tv,anime,anime-movies,books,audiobooks}}
└── media/{movies,tv,anime,anime-movies,audiobooks,podcasts,books,manga,comics}
```

The tree is created by `layout-configmap.yaml`, which a `layout` init container runs in every
pod that mounts a subdirectory. Without it the kubelet creates a missing `subPath` as root,
and the non-root app cannot write into it. To add a category, add it there.

Every pod sees the library at the **same path**, `/data/...`. Hardlinks need the source and
the destination visible in one mount inside one container, and Shokofin's symlinks point at
paths Jellyfin must resolve.

| Pod | Sees | Mode |
| --- | --- | --- |
| sonarr, radarr, bazarr, shelfmark | `/data` | read-write |
| qbittorrent, qbit-manage | `/data/torrents` | read-write |
| sabnzbd | `/data/usenet` | read-write |
| jellyfin, shoko | `/data` | read-only |
| kavita | `/data/media` | read-only |
| audiobookshelf | `/data/media` | read-write (podcast downloads) |
| suwayomi | `/data/media/manga` (as its downloads folder) | read-write |
| streusel | `/data/media/books` | read-write (epub metadata fixes) |

App configuration lives on per-app PVCs on the `zfs` class, opted into Velero. `/data` is
deliberately not backed up; see [Decisions → Media Node](../decisions/media-node.md).

## Secrets

| Secret | Holds | Source |
| --- | --- | --- |
| `media-api-keys` (`api-keys.sops.yaml`) | Sonarr, Radarr, Prowlarr, SABnzbd and Shelfmark API keys, and the optional Anna's Archive donator key | Generated; the apps read them from env at start, so the keys are known before first run. The Shelfmark key acts as its first admin and is what the [Shelfmark Agent](./shelfmark-agent.md) uses. `AA_DONATOR_KEY` comes from the Anna's Archive account page after donating; add it with `sops set` and restart Shelfmark |
| `qbit-manage` (`qbit-manage/secret.sops.yaml`) | qBittorrent's WebUI login, read by qbit_manage's config through `!ENV`; and qbit_manage's own web login (`QBT_WEB_USERNAME`/`QBT_WEB_PASSWORD`) | qBittorrent's: the login set in its first-run step. qbit_manage's: generated; read it with `sops -d`. It only creates the login on the first start without one (stored in `/config/qbm_settings.yml`), so changing it later also needs `QBT_WEB_PASSWORD_RESET=true` for one start |
| `gluetun` (`qbittorrent/gluetun.sops.yaml`) | ProtonVPN WireGuard private key, not the account login | account.protonvpn.com → Downloads → WireGuard configuration: any platform and server, with **NAT-PMP (Port Forwarding)** on, which a key cannot get afterwards. Take `PrivateKey` from the downloaded `.conf`, then delete it. The tunnel address is Proton's fixed `10.2.0.2`, gluetun's default for Proton |
| `suwayomi` | Login for the Suwayomi UI | Generated; read it with `sops -d` |
| `komf` | Kavita API key | Kavita → User settings → API key, after Kavita's first start |
| `jellystat` | `JWT_SECRET` | Generated |
| `streusel`, `streusel-pg-backup` | Streusel's own credentials and its backup key | See [Streusel → Secrets](./streusel.md#secrets) |
| `jellystat-pg-backup` | S3 credentials for barman | `terraform output -json cnpg_access_key_ids` / `cnpg_secret_access_keys`, key `jellystat` |

Fill a placeholder without writing plaintext to disk:

```bash
sops set kubernetes/apps/media/qbittorrent/gluetun.sops.yaml '["stringData"]["WIREGUARD_PRIVATE_KEY"]' '"<KEY>"'
sops set kubernetes/apps/media/qbittorrent/gluetun.sops.yaml '["stringData"]["WIREGUARD_ADDRESSES"]' '"<ADDRESS>/32"'
sops set kubernetes/apps/media/jellystat/postgres-backup-secret.sops.yaml '["stringData"]["ACCESS_KEY_ID"]' \
  "\"$(terraform -chdir=terraform output -json cnpg_access_key_ids | jq -r .jellystat)\""
sops set kubernetes/apps/media/jellystat/postgres-backup-secret.sops.yaml '["stringData"]["ACCESS_SECRET_KEY"]' \
  "\"$(terraform -chdir=terraform output -json cnpg_secret_access_keys | jq -r .jellystat)\""
```

## The VPN

qBittorrent's pod carries gluetun as a native sidecar (an init container with
`restartPolicy: Always`), so the tunnel is up before qBittorrent starts and stays up for the
pod's life. Four layers keep torrent traffic in the tunnel:

1. gluetun's firewall drops anything on `eth0` that is not the WireGuard handshake, apart
   from replies to the web UI port. Inbound, only the forwarded port is open on `wg0`.
2. The pod's `CiliumNetworkPolicy` allows **only UDP 51820** out to public addresses. There
   is no rule for kube-dns.
3. The pod's DNS is `127.0.0.1`, which is gluetun's resolver, so no lookup leaves outside the
   tunnel.
4. qBittorrent is bound to `wg0`, the name gluetun is told to give its interface with
   `VPN_INTERFACE` (its own default is `tun0`). The `configure` init container sets the
   binding on every start, along with the default save path and the settings private
   trackers depend on (see [Decisions → Private Trackers](../decisions/private-trackers.md)).
   It also turns off the image's default auth bypass for 10.0.0.0/8: every request through
   the Ingress arrives from the pod CIDR, so the bypass would mean no login at all.

SABnzbd, Prowlarr and Shelfmark's direct downloads stay off the VPN. Usenet and direct
downloads run over TLS to one server and upload nothing, unlike a torrent swarm, and indexers
are better reached from the home address than from a shared VPN exit.

### When gluetun restarts

The pod's network namespace outlives gluetun's container, so a restart (an OOM kill, say)
finds the previous run's state still in place. `gluetun.sh` in the `qbittorrent-configure`
ConfigMap clears two pieces of it before handing over to gluetun:

- The policy-routing rules for table 51820. gluetun adds them on every start and fails with
  `adding ip rule 101 … file exists` if they are already there, then retries forever with
  no tunnel.
- The `nameserver` lines in `/etc/resolv.conf`. gluetun sends names it considers local (no
  dot, `.local`, `.lan`, `.internal`, or any suffix that is not a real top-level domain, such
  as `.i2p` tracker URLs) to the private and loopback resolvers it finds there. The pod's
  resolver is `127.0.0.1`, gluetun itself, so one such lookup forwards to itself without end
  and grows past the memory limit within seconds. With no resolver to find, gluetun answers
  those names with NXDOMAIN, and it writes `127.0.0.1` back once its DNS server is up.

Neither step opens a gap. The firewall rules survive in the namespace and Cilium's policy
does not depend on gluetun, so until the new tunnel is up nothing leaves the pod.

### Port forwarding

Private trackers rank peers that accept incoming connections, so the tunnel forwards a
port. ProtonVPN hands one out over NAT-PMP, and gluetun asks for it (`VPN_PORT_FORWARDING`),
opens it in its firewall and writes it to `/tmp/gluetun/forwarded_port`.
`PORT_FORWARD_ONLY` keeps gluetun to the servers that forward; `SERVER_CITIES` keeps it to
Denver, where several do.

qBittorrent has to listen on that port, and Proton picks a new one for each connection.
The `port-sync` container compares the file with qBittorrent's listen port every 30 seconds
and sets the port when they differ. It reads the file instead of using gluetun's
`VPN_PORT_FORWARDING_UP_COMMAND`, which runs once, when the port is first forwarded:
gluetun starts before qBittorrent, so the command would find nothing to talk to, and
neither would it after qBittorrent restarted. It calls qBittorrent's API without logging
in, which `WebUI\LocalHostAuth=false` in `configure.sh` allows for requests from inside the
pod only.

A reconnect can also move gluetun to another Denver server and a new exit IP. Private
trackers expect that address to change rarely; if it moves more than about once an hour,
pin one server with `SERVER_NAMES` (gluetun logs the valid names).

### Metrics

The `exporter` container ([qbittorrent-exporter](https://github.com/martabal/qbittorrent-exporter))
reads qBittorrent's API over `127.0.0.1` and serves metrics on port 8090, which a
`VMPodScrape` collects. It needs no credentials: qBittorrent accepts any login from inside the
pod (`WebUI\LocalHostAuth=false`), and `QBITTORRENT_USERNAME`/`QBITTORRENT_PASSWORD` are
placeholders. qBittorrent 5.2 and later name the session cookie after the port, hence
`QBITTORRENT_COOKIE_NAME=QBT_SID_8080`. Tracker metrics are off (`ENABLE_TRACKER=false`)
because they cost one API call per torrent per scrape. Port 8090 is open in gluetun's
`FIREWALL_INPUT_PORTS` and, in the pod's network policy, only to vmagent and the kubelet.
The alerts built on it are listed in [Observability → Alerts](observability.md#alerts).

### Checking it

After any change:

```bash
kubectl -n media logs deploy/qbittorrent -c gluetun | grep -i -E "public ip|port forward"
kubectl -n media logs deploy/qbittorrent -c port-sync
kubectl -n media exec deploy/qbittorrent -c port-sync -- wget -qO- http://127.0.0.1:8080/api/v2/transfer/info
```

The first shows Proton's address and the forwarded port, the second the listen port being
set to it, and the third should report `"connection_status":"connected"`. `firewalled`
means peers cannot reach the port. Load a torrent-IP check (for example ipleak.net's
magnet) in qBittorrent and confirm only the Proton address appears.

## Quality profiles

Recyclarr (`recyclarr/configmap.yaml`) syncs TRaSH profiles every night at 04:00 (`server.schedule.cron` in its `settings.yml`), plus
TRaSH naming for Jellyfin. Each instance gets the same four profiles, chosen per title:

| Profile | Sonarr (TRaSH base) | Radarr (TRaSH base) | Use for |
| --- | --- | --- | --- |
| 1080p | WEB-1080p | HD Bluray + WEB | Something to keep where size matters |
| Max | Remux 2160p (Combined) | Remux 2160p (Combined) | Default. Best official source: 4K remux, falling back to 1080p remux |
| Anime 1080p | [Anime] Remux-1080p, without remuxes | [Anime] Remux-1080p, without remuxes | Anime to keep where size matters |
| Anime Max | [Anime] Remux-1080p | [Anime] Remux-1080p | Default for anime |

Max is Seerr's default because most titles are watched once and deleted, so the
size of a remux is only held for a short time. Pick 1080p for a title that will stay in the
library.

Anime Max stops at 1080p and scores the top anime Blu-ray encoders above remuxes, which is
right for series. For an anime film with a 4K disc, pick Max instead: it takes the UHD remux
where Anime Max settles for a 1080p encode. In Seerr the server decides the folder and the
profile decides the quality, so request it on *Radarr Anime* with the profile overridden to
Max.

Both anime profiles score TRaSH's *Anime Dual Audio* format at **1**, not the guide's 101.
An English track is a tiebreaker, never a reason to take a worse picture. Sonarr and Radarr
rank by quality group first, so a dual-audio WEB release never beats a Japanese-only
Blu-ray, and within a group TRaSH's tiers sit at least 25 points apart, so one point only
decides between releases that are otherwise equal. A larger bonus would rank a dual-audio
encode above a Japanese-only remux. The format matches on the release title, so a pack that
lists its tracks some other way (`[JAP/ENG]`) scores nothing and has to be picked by hand.
With the cutoff score out of reach, a same-tier dual-audio release that turns up later is an
upgrade, and it replaces the Japanese-only file.

Recyclarr matches profiles by name and never deletes one, so renaming a profile in the config
creates a new one beside the old. Rename it in Sonarr or Radarr first to keep the titles on
it, and delete any profile not in the table (including the stock Any, SD, HD-720p, and so
on) by hand, so Seerr's dropdown shows only these four.

Pick the profile in Seerr's request approval (the admin can override profile and root
folder), or change it on the series or movie in Sonarr or Radarr. Do not add the same Sonarr
or Radarr to Seerr a second time as a "4K server". Seerr then tracks availability twice and
gets it wrong. A second, non-4K "Radarr Anime" entry pointing at the same Radarr is fine:
it carries the anime-movies root folder, the `anime` tag and the Anime Max default, which
Seerr's Radarr settings have no field for. Pick it as the server when requesting an anime
movie.

Sonarr uses TRaSH's **anime** quality definition, not the series one. Quality definitions
are per instance, and the series floor for Bluray-1080p (50 MB per minute) rejects the
small encodes that "Anime 1080p" exists for.

Sonarr is held below v5 in `renovate.json`: v5 is still a pre-release on Sonarr's own
releases page, but the home-operations image publishes its builds as plain `5.0.0.x` tags,
which Renovate would take for releases. Lift the bound once Sonarr marks a v5 release
stable. Recyclarr already syncs v5's quality definitions (recyclarr#988, fixed in 8.8.0).

## First-run wiring

Do this once, in order, after the first reconcile.

1. **qBittorrent.** The first start prints a temporary admin password in the log
   (`kubectl -n media logs deploy/qbittorrent -c qbittorrent`). Set a real one. Then
   Options → Downloads: keep *Default Torrent Management Mode* on Automatic and turn on
   *Append .!qB extension to incomplete files*. Leave seeding limits and the queue alone:
   `configure.sh` sets them on every start, and qbit_manage sets limits per torrent. The
   categories (`tv`, `anime`, `movies`, `anime-movies`, `books`,
   `audiobooks`) save into `/data/torrents/<category>`.
2. **SABnzbd.** Add the Usenet provider (SSL, port 563). Folders: temporary
   `/data/usenet/incomplete`, completed `/data/usenet/complete`; the wizard's default
   `Downloads/` is relative to `/config` and the arrs cannot see it. Categories as above,
   each with its own name as the folder. Turn off all Sorting. Switches: abort encrypted
   RARs, abort on TRaSH's unwanted-extensions list, and deobfuscate final filenames. Set a
   username and password: SABnzbd treats the pod CIDR as local, so without one the UI is
   open. The provider only downloads; searching needs Usenet indexers in Prowlarr.
3. **Prowlarr.** Add indexers. A public torrent indexer also goes in
   `PUBLIC_TORRENT_INDEXERS` in `streusel/deployment.yaml`, by its Prowlarr name: Streusel
   treats a torrent from any indexer not listed there as a private tracker's and only
   offers it to the admin (see [Streusel → Private trackers](./streusel.md#private-trackers)). Settings → Indexers → add a FlareSolverr proxy at
   `http://byparr:8191`, tagged, and tag only the indexers that need it. Apps → add Sonarr
   (`http://sonarr:8989`) and Radarr (`http://radarr:7878`) with the keys from
   `media-api-keys`, and set Prowlarr's own server as `http://prowlarr:9696`. Add
   qBittorrent and SABnzbd as download clients if you search from Prowlarr.
4. **Sonarr.** Root folders `/data/media/tv` and `/data/media/anime`. Download clients:
   qBittorrent at `qbittorrent:8080` with category `tv`, and a second one with category
   `anime` restricted to the `anime` tag; SABnzbd at `sabnzbd:8080` likewise. Media
   Management: *Use Hardlinks instead of Copy* on, and *Download Propers and Repacks* on
   **Do not Prefer**. The profiles already rank these with the Repack/Proper and v1–v4
   custom formats. *Prefer and Upgrade* ranks any PROPER or v2 file above every v1 release
   in its quality tier, so a poor PROPER WEBRip blocks the upgrade to a WEB-DL. Anime series are added with Series Type
   **Anime**. Connect → Jellyfin at `http://jellyfin:8096`. Profiles → Release Profiles:
   one named *Creditless OP/ED* that ignores `/\bNC(OP|ED)\d*\b/i`. Blu-ray uploaders post
   creditless openings and endings as separate releases named after the episodes they air
   in (`NCOP02 (Episodes 04-05)`), and Sonarr takes them for those episodes. The import is
   then blocked, and the real episodes are never searched. A blocklist entry does not help,
   because it matches one upload and the same extra is posted to other indexers.
5. **Radarr.** The same, with `/data/media/movies` and `/data/media/anime-movies` and
   categories `movies` / `anime-movies`.
6. **Recyclarr.** Run it once now instead of waiting for the night:
   `kubectl -n media exec deploy/recyclarr -- recyclarr sync`.
7. **Bazarr.** Connect Sonarr and Radarr by service name. Add providers. For anime, prefer
   the release's own subtitles; Bazarr is mostly for movies and TV. AnimeTosho only works
   once an AniDB HTTP API client is registered and entered under Providers → AniDB, the
   field Bazarr's episode lookup reads; AnimeTosho's own client field goes unused. The
   lookup calls `api.anidb.net` on port 9001, which Bazarr's network policy allows by name.
8. **Shoko.** Run the first-start wizard and log in to AniDB. Add import folders
   `/data/media/anime` and `/data/media/anime-movies` as **Watch** folders, never drop
   source or destination. Shoko must not move files: Sonarr owns the layout, and a move
   would break its tracking and the torrent hardlinks. Create an API user for Jellyfin.
9. **Jellyfin.** Run the wizard, then add the plugin repositories below and install the
   plugins. Libraries:
   - *Movies* on `/data/media/movies` and *Shows* on `/data/media/tv`.
   - Anime on `/data/media/anime` and `/data/media/anime-movies`, as *Shows* and *Movies*
     libraries with **Shokofin** as the metadata provider and its virtual file system on.
     Turn NFO savers off.
   - Shokofin registers a library on the first scan that finds something in it, and maps each
     media folder to a Shoko import folder by asking Shoko about the files it holds. A folder
     scanned while empty is saved as *Not Mapped* and its files are ignored from then on.
     Once Shoko has processed the first file in it, open Shokofin → Library, pick the
     library, click the search icon on the folder (it shows *Refresh Pending*), save, and
     scan the libraries again. Do this once per anime library.
   - Dashboard → Networking → *Known proxies* `10.244.0.0/16`, *LAN networks* `10.69.0.0/16`.
   - Playback → Transcoding: see [Transcoding](#transcoding).
10. **Seerr.** Sign in with Jellyfin at `http://jellyfin:8096`. Add Sonarr with the anime
    root folder and the Anime Max profile set as its anime defaults and Max as its default.
    Add Radarr twice: *Radarr Movies* (default server, Max) and *Radarr Anime* (root folder
    `/data/media/anime-movies`, tag `anime`, Anime Max). Under Metadata Providers, set
    Anime to **TVDB**. Seerr sends Sonarr season numbers, not episodes, and TMDB splits
    anime into seasons differently from TVDB: TMDB has Bleach as two seasons where TVDB has
    seventeen, so "all seasons" on TMDB data monitors only TVDB seasons 1 and 2.
11. **Kavita.** Create libraries: *Manga* on `/data/media/manga/mangas` (Suwayomi's tree,
    one folder per source) and *Book* on `/data/media/books`. Webtoons go in the Manga
    library and use the Webtoon reading mode. Manga from anywhere other than Suwayomi goes
    in `mangas/Manual/<Series>/`, inside the same root. A second root folder would break
    scanning: Kavita aborts the whole library scan when any root is empty, and the Suwayomi
    root is empty until something downloads. Create an API key and put it in the `komf`
    secret (see [Secrets](#secrets)). Komf only updates the Manga library:
    `metadataLibraryFilter` in `komf/configmap.yaml` holds its library ID, `1`. Left empty
    it updates every library, and it matched books to manga and webtoons of the same name,
    replacing their covers and summaries.
12. **Audiobookshelf.** Libraries on `/data/media/audiobooks` and a Podcast library on
    `/data/media/podcasts`.
13. **Suwayomi.** Log in with the `suwayomi` secret. The Keiyoushi extension store is
    preconfigured. Add sources, and add series to the library to have them downloaded.
14. **Shelfmark.** Settings → add Prowlarr, qBittorrent (category `books` or `audiobooks`)
    and SABnzbd. Books land in `/data/media/books`, audiobooks in `/data/media/audiobooks`.
    Direct download (Anna's Archive, ebooks only) is turned on by env in the same deployment,
    with the mirror pinned in `AA_MIRROR_URLS`. Anna's Archive domains move, so when its
    searches start failing, check Shelfmark's README for the current one. Shelfmark runs the
    standard image, not `-lite`, for its built-in browser: Anna's Archive sits behind
    DDoS-Guard, which Byparr cannot clear, and the browser needs the 3Gi limit and the
    in-memory `/dev/shm`. Downloads are slow and wait in a queue unless `AA_DONATOR_KEY` is
    set; the key does not get searches past DDoS-Guard.
    Book file organization is set by env in `shelfmark/deployment.yaml`: *Rename and
    Organize* with the path template `{Author}/{Series/}{Title} ({Year})`, because Kavita
    ignores files at the root of a library and wants each series in its own folder.
    `SUPPORTED_FORMATS` is `epub`, also by env: every reader takes epub, so the library keeps
    one copy of each book, and the extra mobi or azw3 files inside a download are dropped.
    Audiobook formats are a separate setting. Books with no epub release are skipped.
    `SUPPORTED_FORMATS` only filters what is imported: qBittorrent still downloads the whole
    torrent. What Shelfmark does with a torrent is pinned by env as well: it stays in
    qBittorrent after import, and Shelfmark never removes one that has data, however long
    it stalls (see [Decisions → Private Trackers](../decisions/private-trackers.md)).
    Audiobooks are organized the same way, with the template
    `{Author}/{Series/}{Title}/{Title}{ - Part }{PartNumber}`. Audiobookshelf makes every
    file at a library's root its own book, so Shelfmark's default *Rename Only*, which
    drops multi-file downloads into the root under their original names, turns a
    chaptered audiobook into one book per chapter. The trailing `{PartNumber}` keeps the
    files of a multi-file download from overwriting each other in the book's folder.
    Shelfmark is for ebooks and audiobooks only. A manga it downloads lands in the Book
    library, which reads only EPUB and PDF and ignores comic archives, and the renaming
    strips the chapter numbers. Get manga through Suwayomi, or hardlink the correctly
    named torrent files into `mangas/Manual/`.
15. **qbit_manage.** Nothing to do: its configuration is `qbit-manage/config.yml`, which
    a `config` init container copies over `/config/config.yml` on every start. Edits in
    its web UI are lost at the next restart, so change the file instead; a change rolls the
    pod, because the ConfigMap's name carries a hash of its content. Both logins, for
    qBittorrent and for qbit_manage's own web UI, come from the `qbit-manage` secret. Share-limit groups match by priority, lowest number first,
    and the `private` group at priority 0 must stay first (see
    [Decisions → Private Trackers](../decisions/private-trackers.md)). It deletes torrents
    and their files, so before a change to share limits or cleanup, set `QBT_DRY_RUN` to
    `true` in `qbit-manage/deployment.yaml` until a few runs' logs look right, then back
    to `false`. While dry run is on it logs "Deleted .torrent AND content files" without
    deleting anything, and finished torrents pile up in qBittorrent.
16. **Cleanuparr.** Connect qBittorrent, Sonarr and Radarr. Turn on the queue cleaner and
    the malware blocker. Leave its **download cleaner off**: qbit_manage owns seeding
    limits and cleanup, and two tools deleting torrents disagree. Turn on *Ignore private*
    in the malware blocker and in the queue cleaner's failed-import and errored rules, and
    keep the stall rule on public torrents only. The malware blocker deselects files, and
    a private tracker counts a torrent with deselected files as a partial download.
17. **Jellystat.** Create the admin account, then connect Jellyfin at
    `http://jellyfin:8096` with an API key from Jellyfin.

## Jellyfin plugins

Plugins install from the UI (Dashboard → Plugins → Repositories) and live in the config
PVC.

| Plugin | Repository | Why |
| --- | --- | --- |
| Shokofin | `https://raw.githubusercontent.com/ShokoAnime/Shokofin/metadata/dev/manifest.json` | AniDB metadata from Shoko. The **dev** channel, because only dev builds support current Jellyfin |
| Intro Skipper | `https://intro-skipper.org/manifest.json` | Detects intros and credits into Jellyfin's Media Segments, which clients show as skip buttons |
| Jellyfin Enhanced | `https://raw.githubusercontent.com/n00bcodr/jellyfin-plugins/main/manifest.json` | UI additions, including Seerr search inside Jellyfin |
| Playback Reporting | official | Per-user playback history |
| OpenSubtitles | official | Subtitle search for non-anime |
| AniList | official | Fallback anime metadata for anything Shoko does not match |
| Webhook | official | Notifications |

Two plugins to leave out:

- **AniDB.** Shoko already talks to AniDB from this WAN address. AniDB rate-limits and
  bans by IP, and a second client makes bans far more likely.
- **Jellyscrub.** Trickplay is built in.

Shokofin and Shoko are coupled. Shokofin dev builds support stable Shoko Server until
Shoko's next major. A major of Jellyfin breaks plugin ABIs. Both images need dashboard
approval for majors in `renovate.json`; upgrade them together.

## Transcoding

Settings (Dashboard → Playback → Transcoding):

- Hardware acceleration **Intel QuickSync (QSV)**, device `/dev/dri/renderD128`.
- Hardware decoding for H.264, HEVC, HEVC 10-bit, HEVC RExt, VP9 and AV1.
- **Low-power H.264 and HEVC encoders on.** DG2 only encodes in low-power mode.
- HEVC encoding allowed; AV1 encoding off. The Ugoos AM6B+ (CoreELEC) and older Android
  devices cannot decode AV1, so an AV1 transcode would itself need transcoding.
- Tone mapping on, with **VPP tone mapping** on too. OpenCL tone mapping collapses at three
  parallel 4K HDR streams on this node; VPP handles more than eight. See
  [Decisions → Media Node](../decisions/media-node.md#transcoding).
- Throttle transcodes and delete segments on. Segments live in `/cache/transcodes`, a
  size-limited `emptyDir`.

Most transcodes of anime are caused by subtitles, not codecs. Clients that render ASS
themselves direct-play: Jellyfin Media Player, the web client, Kodi with the Jellyfin for
Kodi add-on, and mpv or Findroid on Android. The official Android TV app burns ASS in,
which forces a transcode.
libass renders on the CPU even when the overlay and encode run on the GPU.

### Benchmark

This is how the transcoding decision in
[Decisions → Media Node](../decisions/media-node.md#transcoding) is measured. Re-run it after
a Jellyfin major, a driver change, or a change in clients.

1. **Driver chain.** In the Jellyfin pod:
   ```bash
   kubectl -n media exec deploy/jellyfin -- /usr/lib/jellyfin-ffmpeg/vainfo --display drm --device /dev/dri/renderD128
   ```
   Expect the iHD driver and `VAEntrypointEncSliceLP` for H.264, HEVC and AV1.
2. **Test clips.** `scripts/transcode-bench/` builds them from one 1080p Blu-ray remux in
   the library, so the content is real even where the format is derived:
   - A: 1080p HEVC 10-bit, with ASS burn-in to 1080p H.264. `gen-ass.py` writes two
     subtitle files: `typical` (dialogue, a karaoke line, about three signs on screen) and
     `extreme` (about 40 animated, blurred, rotating signs at once).
   - B: 4K HEVC 10-bit tagged HDR10, tone-mapped to 1080p SDR, through OpenCL (`B`, what
     Jellyfin uses while *VPP tone mapping* is off) and through VPP (`BV`).
   - C: 1080p H.264 to 720p at 4 Mbps.
   - P: 1080p H.264 with PGS (Blu-ray image) subtitles burned in.

   Every case also decodes the DTS-HD MA track and encodes AAC stereo, as Jellyfin does for
   clients without DTS. The pipelines copy Jellyfin's QSV shape (VA-API decode, `hwmap` to
   QSV, low-power encode); once real sessions have run, compare them against
   `/config/log/FFmpeg.Transcode-*.log` and adjust `cases.sh` if Jellyfin's graph differs.
3. **Run it.** Copy the scripts into the pod and run them there:
   ```bash
   python3 scripts/transcode-bench/gen-ass.py /tmp
   POD=$(kubectl -n media get pod -l app=jellyfin -o name | cut -d/ -f2)
   kubectl -n media exec $POD -- mkdir -p /cache/bench
   for f in scripts/transcode-bench/*.sh /tmp/typical.ass /tmp/extreme.ass; do kubectl cp $f media/$POD:/cache/bench/; done
   kubectl -n media exec $POD -- bash /cache/bench/prepare.sh
   kubectl -n media exec $POD -- bash /cache/bench/matrix.sh | tee bench-results.txt
   ```
   `run.sh` starts N copies of a case for 45 seconds and prints each copy's speed and CPU,
   plus GPU engine load read from the i915 per-client stats in `/proc/<pid>/fdinfo`, which
   needs no privileged pod. The matrix takes about 25 minutes. Delete `/cache/bench`
   afterwards (about 750 MB).
4. **Read it.** The ceiling is the largest N whose slowest copy stays at 1.0× or better;
   1.2× is the sustainable level, which leaves room for seeking.
5. **Live check.** Three real sessions at once: Android TV playing ASS anime, a phone at a
   forced low bitrate, and a 4K HDR title in a browser. Watch Dashboard → Active Devices
   for the transcode reasons and the client's playback info for the transcode rate. Seek a
   few times. Play for more than 15 minutes through the Ingress to rule out a proxy
   timeout.
6. **Record** the numbers in [Decisions → Media Node](../decisions/media-node.md#transcoding).

## Troubleshooting

Policy drops are the most likely reason something cannot reach something else. Each Cilium
agent only sees its own node's flows, so watch them from the agent on rem-4:

```bash
AGENT=$(kubectl -n kube-system get pod -l k8s-app=cilium --field-selector spec.nodeName=rem-4 -o name)
kubectl -n kube-system exec "$AGENT" -- hubble observe --namespace media --verdict DROPPED -f
```

A drop to a public FQDN means the app's `toFQDNs` list is missing a name. A drop between
two media apps means the edge is missing from both sides' policies; each policy lists who
may call it and whom it may call.

Prowlarr refuses to proxy Usenet grabs ("Redirect must be enabled for Usenet indexers"), so
Sonarr and Radarr fetch every NZB from the indexer's own host. That is why both may reach any
public address on 443. If that rule is lost, grabs fail with "Downloading nzb failed: Http
request timed out" while searches still work.

A pod stuck in `ContainerCreating` with `device already mounted` is a volume from the `zfs`
class mounted twice; only `zfs-shared` volumes can be shared. See
[Storage (ZFS)](./zfs.md#what-you-can-claim).

Recyclarr runs as a long-lived server since v9; the `recyclarr` CLI inside the pod is a
client of it. It refuses to start on invalid YAML, and an unknown `trash_id` fails the sync
rather than being skipped, so check the server log first, then preview what a sync would
change:

```bash
kubectl -n media logs deploy/recyclarr
kubectl -n media exec deploy/recyclarr -- recyclarr sync --preview
```

The server re-reads `recyclarr.yml` from the ConfigMap within a minute of a change;
`settings.yml` is read only at start, so restart the Deployment after editing it. Its state
directory is an `emptyDir`, so after a restart it re-adopts the profiles and custom formats
by name.

Sonarr searches anime one episode at a time, and a season search holds every episode's
results until the season is done. A long, popular season returns over a thousand releases
per episode and fails with `System.OutOfMemoryException`; .NET caps its heap at 75% of the
container limit, so this happens well before the pod is OOM-killed. Search such a season in
batches instead, with an `EpisodeSearch` command of about five episode IDs at a time. Run
one series search at a time: two at once crashed Sonarr at its old 1 GiB limit.

gluetun refuses to start on a server filter it does not recognise, and logs the valid
choices. Proton's cities are plain names (`Denver`), without the state.

Shoko checks four internet endpoints (1.1.1.1, msftconnecttest.com, detectportal.firefox.com
and wechat.com) before it will contact AniDB, and with none reachable it logs "No internet,
so not sending AniDB request". All four are in its network policy for that reason; drop one
and Shoko reports only partial internet.

qbit_manage refuses to run against a qBittorrent newer than its release was tested with,
and logs "qbit_manage is only compatible with v… or lower". `QBT_SKIP_QB_VERSION_CHECK` in
`qbit-manage/deployment.yaml` bypasses that while qBittorrent is one patch release ahead
(5.2.4 against qbit_manage 4.13.0, whose develop branch already supports it). Remove it
once a qbit_manage release lists the running qBittorrent version.

If gluetun logs `adding ip rule 101 … file exists` and retries while qBittorrent shows as
disconnected, it was started without `gluetun.sh` (see [When gluetun
restarts](#when-gluetun-restarts)). Deleting the pod gives it a fresh namespace:
`kubectl -n media delete pod -l app=qbittorrent`. The DNS block lists are off
(`BLOCK_MALICIOUS=off`, `DNS_UPDATE_PERIOD=0`) because their daily refresh is what pushed
gluetun over its memory limit.
