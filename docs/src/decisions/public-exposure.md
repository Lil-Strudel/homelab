# Public Exposure

How a handful of services reach a handful of people outside the house, and why every piece
of it is shaped the way it is. The phased plan, with what is built so far, is at the end.

## The LAN is the primary

Public exposure is an **overlay**, not a new front door. Everything on the LAN — Home,
`wg-home`, `wg-management` — keeps reaching services exactly as it does today: internal
DNS, a pinned `10.69.65.x` address, the cluster's own Ingress. No public-path rule, filter, or
proxy ever sits between a LAN client and a service.

The public path exists so a few specific people can do a few specific things. It is built to
be as narrow as their use cases allow, and it is torn down to nothing by flipping `expose`
back to `null`.

The owner never uses the public path. At home that is internal names; away it is `wg-home`.
Guest WiFi gets no path to the services at all — no hairpin NAT is built.

## Threat model

The adversary that matters is **mass scanning**: botnets sweeping every IPv4 address,
crawlers reading Certificate Transparency logs for fresh hostnames, and exploit kits firing
known CVEs at anything that answers. A targeted attacker who reads this (public) repository is
the secondary case; the design must still hold when the architecture is known, which is why
every gate ends in a secret rather than in obscurity.

Out of scope: the people who are given access. They are trusted with what their app does,
and each has their own revocable secret.

## Four filters, cheapest first

Each layer only sees what the one before it accepted.

| # | Where | Drops | What the sender sees |
| --- | --- | --- | --- |
| 1 | MikroTik `raw` prerouting, WAN interface only | non-US sources and CrowdSec-banned IPs, on the forwarded ports | nothing — not even a SYN-ACK |
| 2 | Edge proxy, TLS ClientHello | any SNI not on the allowlist, including none (scanning by IP) | a TCP connection that never answers |
| 3 | Edge proxy, per-service HTTP rules | missing or wrong secret, path or method outside the allowlist | a connection that never answers |
| 4 | CrowdSec bouncer + AppSec | known-bad IPs, exploit payloads in requests that passed 1–3 | a block, and the IP is shared to layer 1 |

Only layer 1 is truly silent — once the TCP handshake completes the port is known to be open.
Layers 2 and 3 use HAProxy's `silent-drop`, so the client gets no bytes, no certificate, and no
banner, and has to time out.

Layer 2 does most of the work: mass scanners connect by IP, so they are dropped before seeing
a certificate. It only holds while the hostnames stay unknown, which is what the domain split
below is for.

## A separate public domain

Public services live under **`lilstrudel.com`**; internal ones stay under `lilstrudel.io`.

- **Clean CT history.** `lilstrudel.io` already shows over two dozen hostnames in
  Certificate Transparency logs — every per-service certificate cert-manager has issued.
  `lilstrudel.com` shows only its apex and `www`.
- **Wildcard everything.** One wildcard certificate (`*.lilstrudel.com`) means CT never names
  an individual host, and one wildcard DNS record means every guessed name resolves, so
  enumeration learns nothing.
- **Separate registrable domains.** Browsers isolate cookies and same-site rules between
  them.
- **Separate write access.** `lilstrudel.com` leaves `local.zones`, so cert-manager can no
  longer write it. The edge host gets its own IAM user, limited to `TXT` records at
  `_acme-challenge.lilstrudel.com` — the same narrow-identity pattern as the ddns user. A
  compromised cluster cannot touch public DNS, and a compromised edge cannot touch
  `lilstrudel.io`.

The ISP address is dynamic, so the wildcard is a `CNAME` to `vpn.lilstrudel.io`, which the
[ddns job](../operations/dns-and-certificates.md#dynamic-dns) already keeps current. The job
itself cannot own a wildcard: it matches record names literally, and Route53 returns
`*` as `\052`, so it would rewrite the record on every run. The two domains are trivially
linked by name anyway, so the `CNAME` gives nothing away.

**The public hostnames are secrets.** This repository is public, so a non-obvious name
committed in plain text is an obvious one. And CT already lists every internal name under
`lilstrudel.io` (`kavita`, `audiobookshelf`, …), so the matching names under
`lilstrudel.com` would be the first guesses. Each HTTP hostname is two words from a baking
list plus four random characters (about 32 bits). That is easy to type into a reader app, and
out of reach for guessing: every wrong guess is an unknown SNI, banned on the first
connection. The names are generated once and live in SOPS (`terraform/secrets.sops.yaml`,
`public_hostname_<service>`); they are rendered into the edge's HAProxy config at plan
time, and nowhere else: HAProxy logs which service a connection matched, not its hostname,
so the names stay out of Loki and alerts. Minecraft's name is secret too, with one
difference — see its section.

## The edge host

A dedicated OptiPlex Micro 7070 on an access port in the DMZ VLAN (`10.69.50.0/24`). It is
**cattle**: it holds nothing that a reprovision cannot recreate except CrowdSec's decision
database and the wildcard certificate, both of which survive a reprovision.

### Flatcar, configured only by Ignition

Flatcar Container Linux: immutable `/usr`, A/B auto-updates, no package manager. Terraform
renders Butane into Ignition with the `poseidon/ct` provider; the first install is
`flatcar-install -i`.

**Every change is a reprovision**, secrets included. Terraform pushes the new Ignition config
and runs `flatcar-reset --keep-paths` for `/var/log`, `/var/lib/crowdsec`, and the
certificate directory, then reboots. The SSH host key needs no keeping: Terraform generates
it and Ignition writes it, so the host's identity is part of the config and Terraform pins
it when connecting. The runbook is [Operations → Edge Host](../operations/edge.md). About a minute of downtime per change, and in exchange
the box can never drift from the repository — the same contract Talos gives the cluster.
There are no uptime requirements here, so nothing is hot-reloaded.

Rejected:

- **Talos.** It would put a Kubernetes control plane in the DMZ for two daemons. Joining the
  box to the main cluster instead would erase the isolation outright — kubelet, CNI overlay,
  and API traffic to every node.
- **NixOS.** The strongest alternative — declarative and applies live without a reboot — but a
  second language and toolchain for one machine.
- **A mutable distro with config management.** Drifts.

It lives in the **same Terraform root** as the network: the `expose` declaration on a service
drives the router's pinholes and the edge's proxy config together, and splitting them across
roots would turn one decision into two that can disagree.

### What runs on it

All as containers under systemd units in the Ignition config:

| Component | Role |
| --- | --- |
| HAProxy | TLS termination, SNI allowlist, per-service gates, re-encryption to the cluster |
| mc-router (standalone, static routes) | Minecraft hostname allowlist, PROXY protocol to the cluster |
| CrowdSec engine + AppSec | Parses HAProxy, mc-router and sshd logs; WAF on HTTP requests |
| CrowdSec SPOA bouncer | Per-request decisions and AppSec for HAProxy |
| CrowdSec blocklist-mirror | Serves current decisions as plain text for the router to pull |
| lego (timer) | Wildcard certificate via DNS-01 against Route53 |
| Alloy | Ships the journal to the cluster's DMZ log relay |
| node-exporter | Host metrics, scraped from the cluster |

HAProxy over Caddy, Traefik, or nginx because it is the only one that does everything this
needs natively: `silent-drop` on an SNI check before the TLS handshake and on HTTP rules
after it, raw TCP with PROXY protocol, stick tables, and a first-party CrowdSec bouncer with
AppSec. Its own ACME client needs the Data Plane API for DNS-01, so a `lego` timer does the
certificate instead — one fewer daemon.

The images are pinned in `terraform/modules/edge/images.tf` and bumped by Renovate. HAProxy
is held to its current LTS branch by a `packageRules` entry: the odd-numbered releases
between LTS branches are supported for months, not years, and the edge is the last machine
that should chase them.

### Hardware

- **Intel AMT.** On vPro models it shares the NIC and listens on its own ports beneath the
  OS, where the host firewall cannot see it. This unit arrived **provisioned in admin
  control mode** by a previous owner — static AMT address `10.121.159.35`, no MPS (so no
  phone-home tunnel), password unknown — so it cannot be switched off from MEBx. It is
  contained instead: its address is outside every routed range, the router answers ARP
  only for its own addresses, and a `raw` anti-spoofing rule drops anything on the DMZ
  segment not sourced from `10.69.50.0/24`. What remains is an attacker who already has
  root on the edge using AMT for deeper persistence. An RTC reset may unprovision it;
  check with `rpc amtinfo` (see [Operations → Edge Host](../operations/edge.md#intel-amt)).
- BIOS password set; USB boot disabled after install.

## The proxy rewrites to internal names

HAProxy terminates TLS for `<name>.lilstrudel.com`, then opens a **new** TLS connection to
the service's pinned `10.69.65.x` with SNI and `Host` set to the **internal** name, verifying
the cluster's existing certificate. The cluster's Ingresses, certificates, and DNS are
unchanged; for HTTP services the cluster never learns the public names exist.

That is only safe if no exposed app builds absolute URLs from the `Host` header — a link to
`lilstrudel.io` would not resolve for anyone outside. Checked against source:

- **Audiobookshelf** builds an absolute origin from `Host` in exactly two places: RSS feed XML
  and OIDC redirects. Neither is exposed. Everything a client consumes — covers, file
  streams, HLS playlists — is root-relative, and the client prefixes the URL it was given.
- **Kavita**'s OPDS feed builds every link as root-relative from its `BaseUrl` setting
  (`/api/opds/...`, `/api/image/...`), never from the request host.
- **Minecraft** has no links; its hostname problem is different (below).

## Milestone one: whole services

The first milestone exposes Audiobookshelf and Kavita **whole** — web UI included — so
the people using them can do so from a browser, not only from Lissen and KOReader. The
per-service gates below (a header secret, path allowlists, proxy basic auth) are deferred
to a later milestone; the design keeps their place.

That moves the line of defence. Each app's own login is now the authentication, and every
endpoint either app serves is reachable by anyone who passes the earlier layers. What still
holds in front of it:

- **Layers 1 and 2 unchanged.** US-only and CrowdSec bans at the router; at the proxy, only
  the published hostnames get a TLS handshake, and those hostnames appear nowhere public
  (wildcard certificate, wildcard DNS, names kept in SOPS).
- **CrowdSec AppSec on every request** — the WAF and virtual patching for known CVEs in
  exactly the kind of app being exposed — plus the HTTP behaviour scenarios (probing,
  crawling, sensitive-file access, login brute force) fed from HAProxy's logs.
- **Per-IP rate limits at the proxy**, tightest on the login endpoints.
- **Cheap path denials that cost a browser nothing:** Kavita's `/api/plugin/` (it trades an
  auth key for a full session token) and any API documentation endpoints; Audiobookshelf's
  `/feed/` and share links, which are not wanted.
- **Keeping both apps current.** Renovate already tracks their images; with the whole app
  exposed, a stale release is the realistic way in, so their updates get merged promptly.
- **Account hygiene.** Strong unique passwords, no shared accounts, and each person's
  library access limited in the app.

Both apps also support OIDC, so a later milestone can put a single sign-on provider with
passkeys in front of both without giving up browser access.

## Per-service gates (later milestone)

The method is the same for each: run the gate in **log-only** mode first, drive the real
client from outside the house (a phone hotspot), collect every path and method it uses,
then enforce exactly that.

### Audiobookshelf

- **A custom header with a per-user secret.** Lissen (Android) supports custom headers and,
  per its source, applies them to API calls, cover images, and the ExoPlayer stream alike; it
  does not use the websocket. ShelfPlayer and plappa support custom headers on iOS. The
  official app does not, so it cannot be used on the public path.
- One secret per person, so each can be revoked and every request is attributable. HAProxy
  strips the header before forwarding, so it never reaches Envoy or Audiobookshelf logs.
- No valid header → `silent-drop`, and CrowdSec bans on the first hit with a short duration,
  so a friend with a typo recovers on their own.
- A path allowlist on top of the header, from the log-only phase. The web UI, `/feed/`, and
  share links are not on it.

### Kavita

The Kindles run KOReader. Kavita's auth key is the whole problem to design around: its
`AuthKeyAuthenticationHandler` accepts the key from the `apiKey` query string or the
`x-api-key` header on **any** authorized endpoint, so a leaked key is the full API as that
user. The proxy's path allowlist is the only thing that scopes it.

Allowed, for keys in the known-keys map only:

| Method | Path | What |
| --- | --- | --- |
| `GET` | `/api/opds/<key>` and below | OPDS feeds, search, downloads |
| `GET` | `/api/image/{series,volume,chapter,collection,library,readinglist}-cover?…&apiKey=<key>` | covers, which the feed links outside `/api/opds/` |
| `GET` | `/api/koreader/<key>/users/auth` | KOReader sync login |
| `PUT` | `/api/koreader/<key>/syncs/progress` | push progress |
| `GET` | `/api/koreader/<key>/syncs/progress/<hash>` | pull progress |

Everything else is `silent-drop` — in particular `/api/plugin/`, which exchanges a key for a
full session token.

- **Basic auth at the proxy** on the OPDS and image paths, as a second factor; KOReader's
  catalog settings take a username and password. HAProxy strips the `Authorization` header
  after checking it. The sync paths cannot carry it — KOReader's sync plugin sends its own
  headers — so they rely on the key.
- **One Kavita user per person**, limited to the right libraries, and one auth key per device.
- **Keys never leave the box in logs.** HAProxy's log format masks the path segment and the
  `apiKey` parameter, because those logs go to Loki.

### Minecraft

Every server is public; every player is in the US.

- **mc-router is already the right tool.** It routes on the handshake hostname and forwards
  bytes, so it is indifferent to modpacks — a modpack already runs behind it on the LAN.
  Velocity is not involved.
- **A second, standalone mc-router on the edge** with static `--mapping`s and **no
  default route**: a connection by IP or with an unknown hostname is rejected in the DMZ
  before it reaches the cluster. It adds a connection rate limit and reports every
  connection to CrowdSec. It forwards to the cluster's mc-router with PROXY protocol v2.
- **The cluster mc-router changes additively.** `--dynamic-proxy-protocol` with
  `--trusted-proxies` set to the edge's `/32` accepts headers from the edge and plain
  connections from the LAN; LAN behaviour is unchanged, its default route included.
- **The cluster has to recognise the public hostname.** mc-router replays the client's
  original handshake bytes to the backend rather than rewriting them, so each server's
  Service adds its public name to `mc-router.itzg.me/externalServerName`, which takes a
  comma-separated list. Forge's `\0FML…` hostname suffix is stripped before matching.
- **Every server declares its PROXY protocol override.** In dynamic mode, mc-router
  forwards a received header to the backend — so without an override, a public player's
  connection to a server that does not speak PROXY protocol would fail while LAN players
  connected fine. The per-route override makes it deterministic. It is `false` everywhere,
  Paper included: with Paper's `proxy-protocol` on, every connection must carry a header,
  and the `mc-health` probes and `mc-monitor` sidecar connect directly without one. The
  cluster's mc-router still logs each player's real address.
- **The SRV target is the published name itself.** The Java client puts the SRV record's
  target in its handshake, not the name the player typed, so a target of
  `vpn.lilstrudel.io` would reach the edge naming a host it does not route.
- **CrowdSec hears from the edge mc-router over a webhook**, not a log file: its
  connection notifications arrive at CrowdSec's `http` datasource, which needs no access to
  the journal.
- **Only whitelisted players can wake a server**: `--auto-scale-allow-deny` with the same
  UUIDs as the whitelist. Without it, anyone who learns a hostname can wake every modpack
  and exhaust node memory.
- **A non-standard WAN port**, published with an SRV record so players still type only the
  hostname.
- Online mode and the UUID whitelist remain the actual authentication.

Minecraft hostnames are secret, like the HTTP ones (`public_hostname_minecraft`). A
public name would let anyone reach the handshake stage, where they cannot log in or wake a
server but can hold the edge's shared connection rate limit and lock players out; a secret
one gets them banned on the first wrong guess. The cluster's mc-router needs the name in the
server's `externalServerName` annotation, which SOPS cannot encrypt, so Flux substitutes it
at apply time (`${MINECRAFT_PUBLIC_HOST}`, from the SOPS Secret `minecraft-substitutions`
in `flux-system`; the root Kustomization decrypts for this). Unlike the HTTP names, it does
reach Loki: both mc-routers log their routes and each login's server address at info level,
and offer no way to quiet only those lines.

## CrowdSec and the router, in tandem

**The router pulls; the edge never pushes.** A RouterOS scheduler fetches the
blocklist-mirror's `plain_text` output from the edge every hour, keeps only lines that are a
well-formed IPv4 address or a CIDR no wider than `/16`, and loads them into a `crowdsec`
address list. The `/16` floor means even a compromised edge cannot ban whole regions of the
internet; IPv6 entries are dropped, since nothing routes IPv6 here. The mirror listens on
plain HTTP inside the DMZ and answers only the router's address. The edge holds
no RouterOS credentials — RouterOS groups cannot narrow `write` to one address list, so an
API bouncer would hand the most exposed machine on the network write access to the router.

The mirror's `mikrotik` format is **never** used: it serves RouterOS commands meant for
`/import`, which would let a compromised edge execute arbitrary configuration on the router.

Custom scenarios carry the strongest signal, because no legitimate client ever trips them:
an unknown SNI, a gated host without its secret, an unknown Minecraft hostname. Each bans
on the first event, short at first and escalating on repeats, and reaches the router within
one fetch. The first, the unknown SNI, is live: an hour for the first ban, four times longer
for each repeat, capped at a week. A short first ban limits the damage when a scanner shares
a carrier's CGNAT address with a real user. Details:
[Edge Host → CrowdSec's scenario and bans](../operations/edge.md#crowdsecs-scenario-and-bans).

**Geo allowlist.** The US is about 30,000 aggregated IPv4 prefixes — far too many for
Terraform resources. The same script, rendered a second time, refreshes a `geo-us` list
weekly from ipdeny's aggregated country list over HTTPS, accepting prefixes as wide as `/6`
(the US holds several `/6` and `/7` allocations).

Both scripts share three properties:

- **Two lists, swapped.** Each refresh fills whichever of `<name>-a` and `<name>-b` is empty,
  then empties the other, and the filter references both — there is never a moment with no
  list loaded. RouterOS scripting has no indexed lookups, so diffing in place would be
  quadratic.
- **Dynamic entries.** Every entry carries a TTL longer than its refresh interval (15 days for
  geo, 3 hours for CrowdSec). Static entries are written to flash and logged as config
  changes, one line per entry — 30,000 of each a week.
- **A bad fetch changes nothing.** A failed download, or fewer entries than the list's floor
  (10,000 for geo), keeps the previous list. If refreshes keep failing, entries expire: the
  geo list then **fails closed** and the CrowdSec list empties. After a router reboot both start
  empty until the boot-time refresh runs, so the public path is closed for that minute. The LAN
  is never affected.

Both lists are enforced in `raw` prerouting, matched on the WAN interface **and** the
forwarded ports only. The WireGuard listen ports are deliberately outside it, so the VPN
works from anywhere.

## Network rules

All generated from `expose` in `local.services`:

| Direction | Allowed |
| --- | --- |
| WAN → edge | dst-nat `443` and the Minecraft port only; forward accepts only `connection-nat-state=dstnat`; a source holding more than 32 connections has its new ones dropped |
| Edge → cluster | one pinhole per exposed service: its `10.69.65.x` and port, nothing else |
| Edge → router | DNS, NTP, ICMP. No router administration |
| Edge → cluster log relay | the relay's address and port only (below) |
| Edge → internet | an allowlist of hostnames on `443`, plus the public zone's nameservers on `53`; anything else is logged and dropped |
| Management, `wg-management` → edge | SSH (already covered by the Management rules) |
| Trusted → edge | metrics ports only, so vmagent can scrape |
| Router → edge | the blocklist-mirror port |

The edge never opens a connection into a more trusted zone except the per-service pinholes
and the log relay. The edge's own nftables policy mirrors this table as defence in depth.

## Logs reach Loki through a relay

Loki's push and query APIs are the same endpoint, so a pinhole to Loki would let a compromised
edge **read every log in the cluster**. Instead, a dedicated in-cluster Alloy, `alloy-dmz`,
listens only for pushed logs on its own service IP, overwrites their labels with
`zone=dmz` (so the edge cannot impersonate another host's streams), and forwards to Loki. It
has no query path to offer.

CrowdSec reads the same logs locally on the edge, so detection does not depend on the relay.
Secrets — the Audiobookshelf header, Kavita keys, basic-auth credentials — are masked by
HAProxy before anything is written.

## Build plan

1. **DNS and identity.** Audit the existing records in the `lilstrudel.com` zone (only
   `NS` and `SOA`). Remove it from `local.zones`; add the edge's ACME IAM user; declare
   the wildcard `CNAME`, dormant until `public_ingress_ip` is set.
2. **The box, dark.** BIOS hardening, DMZ access port and static address, Flatcar from
   Terraform-rendered Ignition, the reprovision path working end to end. No dst-nat yet.
3. **The edge stack, still exposing nothing.** HAProxy with no backends (every connection
   dropped), CrowdSec, the relay, metrics, the router's two list scripts. Then open dst-nat
   on `443` and watch for a week: what arrives, what CrowdSec decides, whether the lists sync.
   Opening is one switch — setting `public_ingress_ip` creates the dst-nat rule, its forward
   rule, and the public wildcard record together.
4. **Kavita and Audiobookshelf, whole** (milestone one): TLS termination with the wildcard
   certificate, the CrowdSec bouncer and AppSec, rate limits, the cheap path denials, and the
   SNI allowlist growing from nothing to the two hostnames. Built; see
   [Edge Host → The request path](../operations/edge.md#the-request-path).
5. **Per-service gates** (later milestone), or single sign-on in front of both.
6. **Minecraft.** Edge mc-router, the cluster-side flags and annotations, the wake allowlist,
   the SRV records, the second dst-nat. Built, for `survival`; see
   [Minecraft → Playing from the internet](../operations/minecraft.md#playing-from-the-internet).
7. **Egress.** Turn the logged edge egress into an allowlist. Done ahead of step 4, while the
   logged set was small: CrowdSec, Flatcar updates, ACME, Route53 and Docker Hub.
8. **Docs.** An operations runbook (adding a person, exposing a service), and updates to
   *Reference → Network*, *Architecture*, and *Reference → Versions*, with Renovate
   `customManagers` for the container images pinned in the Butane config.

### Unverified, to settle during the build

- **Edge AMT (open, deferred):** try an RTC reset (coin cell out for ~5 minutes) to
  unprovision the admin-control-mode AMT stack, then re-run `rpc amtinfo`. If it survives,
  the anti-spoofing containment stands as the answer. Re-check the BIOS settings afterwards
  either way.
- Kavita's KOReader sync endpoint: users have reported `400` and `404` responses from it.
- The CrowdSec SPOA bouncer is still labelled beta. HAProxy sends AppSec request bodies up
  to 8 KB (its default buffer); larger bodies are checked without them.
- That ShelfPlayer and plappa send the custom header on stream requests, not just API calls.
