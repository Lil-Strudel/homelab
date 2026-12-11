# Private Trackers

A public tracker asks nothing of the client. A private tracker keeps score: it expects
every torrent to be downloaded whole and seeded for a minimum time, only accepts client
versions it has tested, and can disable the account when either slips. The media stack was
built for public trackers, where qbit_manage, Cleanuparr and Shelfmark are free to remove,
trim or abandon torrents. This page is the policy that keeps them away from private ones.
It was written for MyAnonamouse and is meant to hold for every tracker after it.

## One client, sorted by tag

Private and public torrents share one qBittorrent. A torrent's private flag already turns
off DHT, PeX and local peer discovery for that torrent, so public torrents keep them. A
second qBittorrent just for private trackers would need its own tunnel and forwarded port,
and Shelfmark can only talk to one client.

What decides a torrent's treatment is its tags, set by qbit_manage
(`kubernetes/apps/media/qbit-manage/config.yml`):

- `private_tag` tags every torrent whose private flag is set `private`. This catches a
  tracker before anyone has written a rule for it.
- The `tracker` section tags each private tracker by a word in its announce URL (`mam`),
  for rules or alerts that are specific to one tracker.

Split into two clients only if two trackers' client lists stop overlapping (see
[The client version](#the-client-version)).

## Connectable through the VPN

A peer that cannot accept connections only trades with peers that can, and on a private
tracker's small swarms that leaves little to upload to. Ratio there is earned by
uploading, so the client has to be reachable. Mullvad, the first provider, forwards no
ports. ProtonVPN does, over NAT-PMP, which gluetun supports natively, and it has servers
that forward in Denver. How the forwarded port reaches qBittorrent is in
[Media → Port forwarding](../operations/media.md#port-forwarding).

## What must never happen to a private torrent

| Risk | Where it would come from | What stops it |
| --- | --- | --- |
| Removed before the tracker's minimum | qbit_manage share limits. The `noHL` group (cleanup at ratio 1 or 3 days) would have caught every epub, because Streusel's metadata fix replaces the library copy and leaves the torrent with no hardlink | The `private` share-limit group at priority 0: no ratio or time limit, cleanup off. It wins over every other group |
| Stops seeding without being removed | qBittorrent's queue: a queued torrent does not announce, so it builds no seed time | `configure.sh` sets active uploads and active torrents to unlimited. Only downloads still queue |
| Stopped at a global limit | qBittorrent's global ratio and seeding-time limits | `configure.sh` keeps them off. qbit_manage sets limits per torrent |
| Partial download | Anything that deselects files: qBittorrent's excluded file names, Cleanuparr's malware blocker | `configure.sh` keeps excluded file names off. Cleanuparr's *Ignore private* must stay on (set in its UI; see [Media → First-run wiring](../operations/media.md#first-run-wiring)). Shelfmark never deselects files: `SUPPORTED_FORMATS` only filters what it imports |
| Partial abandoned and deleted | Shelfmark's stale sweep and no-seeders give-up, which remove a torrent with its data | `STALE_TORRENT_HOURS=0` and `TORRENT_NO_SEEDERS_WAIT=0` in `shelfmark/deployment.yaml`. Its stall timeout only removes a torrent at 0%; one with data stays in the client |
| Removed after import | Shelfmark's post-import action | `PROWLARR_TORRENT_ACTION=keep` |
| Seeded data changed | A tool writing into a library file that is hardlinked to the torrent | Shelfmark hardlinks, never moves. Streusel and `scripts/epub-metadata.py` write a new file and rename it over the old one, so the library gets a new inode and the torrent's file is untouched. Anything else that edits library files must do the same; Audiobookshelf's *embed metadata* has not been checked, so do not run it on private-tracker audiobooks |
| Refused as an unknown client | Anonymous mode, which hides the client's identity | `configure.sh` keeps it off |

The values are set in manifests, not app UIs, so a change made in a UI is reverted on the
next start rather than drifting.

Two alerts catch what slips past the table: `PrivateTorrentRemoved` when a private torrent
leaves qBittorrent for any reason, and `PrivateUnsatisfiedHigh` when 15 private torrents are
still short of 72 hours' seeding, five below MyAnonaMouse's limit for new members. Both count
by the `private` tag, so with a second tracker the unsatisfied count mixes trackers whose
limits differ; split it by tracker tag then. Seed time is taken from the completion time, so
a torrent that was stopped for a while is counted as satisfied early. See [Observability →
Alerts](../operations/observability.md#alerts).

## The client version

Each tracker lists the client versions it accepts, and a release it has not listed yet is
refused until staff test it. qBittorrent therefore never updates on its own:

- The image is pinned by tag **and digest**. The image's tags are rebuilt, and a rebuild
  can bring a different libtorrent under the same version number.
- A `packageRules` entry in `renovate.json` limits qBittorrent to the line every tracker
  lists, and puts every update, digest updates included, behind dashboard approval.

Before approving, check the new version against every tracker's list. When a tracker drops
a version or a new tracker lists fewer, narrow `allowedVersions` to the overlap. qbit_manage
refuses a qBittorrent newer than its release knows; see
[Media → Troubleshooting](../operations/media.md#troubleshooting).

## Who uses private trackers

Only the admin. A private-tracker account is one person's: its ratio and standing are
theirs. MyAnonamouse also forbids discussing what it holds with non-members, which rules
out showing its releases in a shared Discord thread. A release from a private tracker is
therefore never downloaded automatically, and only the admin is ever offered one.

Shelfmark searches every Prowlarr indexer, so private releases reach Streusel with
everything else. Streusel treats a torrent as private unless its indexer is listed in
`PUBLIC_TORRENT_INDEXERS` (`streusel/deployment.yaml`); the list names the public ones so a
new tracker is private until someone says otherwise. A private release is only tried once
no public one is left, and then only after the admin picks it from a DM; the requester's
card says it is waiting for the admin and never names the release. See
[Streusel → Private trackers](../operations/streusel.md#private-trackers).

Shelfmark's web UI is the other way in: a user other than the admin must not be able to
download a release from a private tracker there.

## Trackers

| Tracker | Tag | Seeding | Partials | Also |
| --- | --- | --- | --- | --- |
| MyAnonamouse | `mam` | 72 hours within 30 days of completing, per torrent; global ratio 1.0. A limit on torrents not yet seeded that long: 20 for the first two weeks | Not allowed | Tell staff the VPN provider. A client announcing from another IP than the browser registers it through the Dynamic Seedbox API. Automation only through the endpoints in its API documentation, authenticated with a `mam_id` session, never a login. No Tor. Never give an AI assistant the account's credentials |

## Adding a tracker

1. Read its rules for the client list, seeding, partials, VPN or IP restrictions and
   automation.
2. Narrow the qBittorrent rule in `renovate.json` to the versions every tracker lists. If
   no version is on every list, this tracker needs its own client.
3. Add a word from its announce URL and a tag to `tracker` in `qbit-manage/config.yml`.
   Add a share-limit group above `private` only if it may be cleaned up sooner than never.
4. Add it to Prowlarr with its seed ratio and seed time left blank. Prowlarr syncs them to
   Sonarr and Radarr, which set them on each torrent, and qBittorrent stops a torrent at
   them. Leave it off `PUBLIC_TORRENT_INDEXERS`, so Streusel offers its releases to the
   admin only.
5. Add a row to [Trackers](#trackers).
