# Edge Host

The DMZ edge host: an OptiPlex Micro 7070 running Flatcar at `10.69.50.10`, configured
entirely by an Ignition config that Terraform renders in `terraform/modules/edge/`. Why it
exists and what it will run: [Decisions → Public Exposure](../decisions/public-exposure.md).

## What Terraform owns

| Piece | Where |
| --- | --- |
| The Butane config (network, SSH, updates, host firewall) | `modules/edge/butane.yaml.tftpl` + `modules/edge/files/` |
| The host's SSH host key | `tls_private_key.host`, generated once and written by Ignition |
| Reprovisioning on every change | `terraform_data.reprovision`, once `provisioned = true` |
| The address and gateway | `module "edge"` in `terraform/main.tf` |
| The admin SSH key | `edge_ssh_private_key` in `terraform/secrets.sops.yaml`; Terraform derives the public half |

Because Terraform generates the SSH host key, the host's identity survives every
reprovision and every reinstall, and Terraform pins it when it connects. Add it to your
`known_hosts` once:

```bash
cd terraform && terraform output -raw edge_host_key >> ~/.ssh/known_hosts
```

## What runs

Every service is a container under its own systemd unit, on the host network, logging to
the journal. Images are pinned in `modules/edge/images.tf`.

| Unit | Listens | Role |
| --- | --- | --- |
| `haproxy` | `8443` (public), `8405` (metrics) | The public entry point. The router forwards WAN `443` here. Terminates TLS for the published hostnames and proxies to the cluster; drops everything else silently |
| `crowdsec` | `127.0.0.1:8080` (local API), `127.0.0.1:7422` (AppSec), `6060` (metrics) | Engine, local API and AppSec; reads HAProxy's logs over syslog on `127.0.0.1:4242` and pulls the community blocklist |
| `crowdsec-spoa` | `127.0.0.1:9000` | CrowdSec's bouncer for HAProxy: answers, for every request, whether its source is banned, and relays the request to AppSec |
| `mc-router` | `25565` (public) | The public Minecraft entry point. The router forwards WAN `30565` here. Routes only the published Minecraft hostnames to the cluster's mc-router |
| `crowdsec-mirror` | `41412` (router only) | Serves CrowdSec's decisions as plain text for the router's hourly refresh |
| `node-exporter` | `9100` | Host metrics |
| `alloy` | — | Ships the journal to `alloy-dmz.lilstrudel.io`, the cluster's push-only log relay |
| `lego.timer` | — | Daily renewal of the `*.lilstrudel.com` certificate into `/var/lib/lego` |

Every container but node-exporter runs with every capability dropped and
`no-new-privileges`; HAProxy, the SPOA bouncer, the mirror and Alloy also get a read-only root. CrowdSec keeps
a writable one because its hub upgrade rewrites data files that the image links in from its
own filesystem, and fails on every start without it. That matters because CrowdSec and Alloy
read text an attacker chooses: the TLS hostname in HAProxy's log line. HAProxy's
`maxconn` is set to 2000; left unset, it derives one from the file-descriptor limit, over
500,000.

The cluster scrapes the three metrics ports (`VMScrapeConfig` `edge`), and the edge's logs
land in Loki as `{job="edge"}`, labelled by `unit` and `container`.

### The request path

HAProxy handles a connection in two stages, both in one process:

1. **`frontend public`** (TCP) reads the TLS ClientHello. If its SNI is one of the
   published hostnames, it hands the connection to stage 2 over an abstract socket with
   PROXY protocol, so the client's address survives. Anything else is dropped with
   `silent-drop`: no handshake, no certificate, no bytes.
2. **`frontend https`** terminates TLS with the wildcard certificate (HTTP/2 and 1.1), and
   for each request, in order:
   - drops it silently unless `Host` is a published hostname. `Host` may name the other
     service than the SNI did, because browsers reuse one HTTP/2 connection for every
     name a certificate covers;
   - answers `429` above 600 requests in 10 seconds from one address, or above 10 login
     attempts a minute (each service's `login_paths`);
   - drops each service's `deny_paths` silently;
   - asks the bouncer, which answers from CrowdSec's decisions and passes the request to
     AppSec, and answers `403` to a ban;
   - proxies to the service's internal name and address over a fresh TLS connection,
     verifying the cluster's certificate and setting `Host` to the internal name.

The connection log names the matched service (`service=kavita`) and records the SNI only
when nothing matched, so the public hostnames stay out of Loki and the Discord traffic
alerts. For the same reason the SPOA bouncer logs only errors: its warning for each request
AppSec blocks quotes the `Host` header, and CrowdSec logs those blocks itself without it. The request log follows HAProxy's standard HTTP format, which CrowdSec's HAProxy
parser reads, with the request line rebuilt from masked parts: the key segment of
`/api/opds/` and `/api/koreader/` paths, and any `apiKey` or `token` query value, become
`redacted`.

### Minecraft

A second public entry point, beside HAProxy: a standalone mc-router with static
`--mapping`s and no default route. A handshake naming a published hostname is forwarded to
the cluster's mc-router at `10.69.65.30:25565` with a PROXY header carrying the player's
address; anything else, including a connection by IP, is closed. Its global
`--connection-rate-limit` is 5 a second.

mc-router posts every connection to CrowdSec as JSON (`--webhook-url`, received by
CrowdSec's `http` datasource on `127.0.0.1:4243` with a shared header token). The local
parser `edge/mc-router` reads it, and `edge/unknown-minecraft-host` bans on the first
connection whose handshake matched nothing, with the same blackhole and escalating bans as
the unknown-SNI scenario. A webhook rather than a log file, because the containers log to
the journal, which CrowdSec cannot read.

mc-router logs connections only at debug level, so the host firewall logs each new
connection to the port (prefix `minecraft-connect`, at most 20 a second) for Loki and the
traffic alerts. The published hostnames and the cluster side are in
[Minecraft → Playing from the internet](./minecraft.md#playing-from-the-internet).

### Publishing a service

A service is published by giving it `expose` in `local.services` (`terraform/main.tf`):
the SOPS key of its hostname, the paths to drop and the login paths to rate-limit. That one
declaration generates the HAProxy frontend rules and backend, the TLS hostname check and
the router pinhole to the service's address. The hostname is
`<public_hostname_<service>>.lilstrudel.com`; send it to the people who use the service,
never anywhere public.

### CrowdSec's scenario and bans

HAProxy sends CrowdSec the same `sni` log line it writes to the journal, with
`log-send-hostname` set. Without a hostname in the syslog header, CrowdSec's syslog reader
takes `haproxy[8]:` for the host and the first octet of the client address for the program
tag, and nothing parses. A local parser, `edge/haproxy-sni`, reads the line, syslog header
and all, and one local scenario, `edge/unknown-sni`, triggers on the
first connection to the public frontend that matched no published service, which
includes a connection with no hostname at all, the way scanners connect by IP. It reads
the `service=` field HAProxy writes, so it needs no copy of the hostnames.

`profiles.yaml` sets the length: 1 hour for an address's first ban, then four times as long
for each earlier ban still in CrowdSec's database (4 h, 16 h, 64 h), capped at 7 days.
The first ban is short because a mobile carrier's CGNAT address can be shared by a scanner
and a real user. The scenario's blackhole is 1 hour, the router's pull interval. Until the router
loads a ban, the address can still reach HAProxy, and with a shorter blackhole every
reconnect in that hour would raise a new alert and multiply the ban by four. Private addresses are never banned (`crowdsecurity/whitelists`), so
testing from the LAN is safe. A test from a phone on cellular gets that phone's
address banned at the router for the next hour. Lift it with
`docker exec crowdsec cscli decisions delete --ip <address>`, then wait for the next hourly
pull, or run it now (see below).

The HTTP scenarios from `crowdsecurity/haproxy` read the request log. Two of them,
`http-crawl-non_statics` and `http-probing`, run in simulation (`simulation.yaml`): a
reader paging through a comic in Kavita, or a library page loading every cover, looks like
crawling, and missing covers look like probing. Their alerts are recorded, with no ban.
Watch `cscli alerts list` for them against real use before enforcing either.

AppSec runs `crowdsecurity/appsec-default` with the virtual-patching and generic rule
collections: it blocks requests that match a known CVE exploit or a handful of generic
attacks, and is not a general-purpose WAF. A request it blocks gets a `403`, and repeated
blocks ban the source like any other scenario.

The bouncer is pinned to `v0.3.1`: `v0.4.0` was released, but its image never reached
Docker Hub. Its SPOE messages (`haproxy-spoe-crowdsec.cfg`) send AppSec `pathq` where the
upstream example sends `url`. Over HTTP/2, `url` is the absolute form,
`https://host/path`, and AppSec rejects every such request as a malformed URI, which with
a ban remediation blocks the whole site.

When the bouncer cannot answer, HAProxy lets the request through unchecked (`set-on-error`
in the SPOE config). That happens for about 30 seconds after every boot, until CrowdSec's
local API is up; the router's lists still apply. Failing closed would take both services
down whenever CrowdSec restarts.

The local API listens on `127.0.0.1:8080` only (`config.yaml.local`); the mirror, the
SPOA bouncer and `cscli` are its only clients.

The wildcard certificate's expiry is published as `edge_certificate_not_after_seconds` by
`certificate-metric.sh`, which `lego.service` runs after every attempt, through
node-exporter's textfile collector.

### CrowdSec's bouncer key

The mirror authenticates to CrowdSec with a Terraform-generated key, registered from the
`BOUNCER_KEY_mirror_<fingerprint>` variable. The fingerprint is part of the name because
the container never re-keys a bouncer that already exists, and CrowdSec's database
survives reprovisions — a renamed bouncer is the only way a new key takes effect. A stale
bouncer left over from an old key can be removed with `docker exec crowdsec cscli bouncers
delete <name>`.

### The certificate

HAProxy reads the certificate from `/var/lib/edge-haproxy/wildcard.pem`, a copy of lego's
owned by HAProxy's user, since HAProxy runs with no capabilities and lego's copy is
`root`-only. `haproxy-certificate.sh` makes the copy before HAProxy starts, and again
after each lego run, restarting HAProxy when the certificate changed.

lego uses the `homelab-edge-acme` IAM user, which can only write `_acme-challenge` TXT records
in the public zone. Its propagation check asks Route53 directly
(`--dns.propagation.disable-rns`): the router's resolver caches the "no such record" answer
from just before the record is created and would fail the check. Force a run with
`sudo systemctl start lego.service`.

## Install (once)

1. **BIOS.** Turn off Intel AMT / ME networking (MEBx), set a BIOS password, and allow
   booting from USB for now.
2. **Port.** Plug the box into router `ether2`, its DMZ access port, and boot a Flatcar stable ISO from a USB
   stick. The live system takes a DHCP address on the DMZ (`10.69.50.128` and up).
3. **Open the live system to `scp`.** On its console:

   ```bash
   sudo passwd core
   ip -4 addr
   ```

4. **Copy the Ignition config** from a machine on Management or `wg-management` (the only
   sources that can reach the DMZ). Render it into `/dev/shm` so the secrets in it never
   touch a disk:

   ```bash
   cd terraform
   terraform output -raw edge_ignition > /dev/shm/edge.ign
   scp /dev/shm/edge.ign core@<live-ip>:
   rm /dev/shm/edge.ign
   ```

5. **Install.** On the console, pick the internal disk from `lsblk`, then:

   ```bash
   sudo flatcar-install -d /dev/<disk> -C stable -i ~/edge.ign
   ```

   Pull the USB stick and reboot. The installer downloads the image, so this needs the
   DMZ's internet access.
6. **Lock the BIOS down.** Disable USB boot.
7. **Hand it to Terraform.** Set `provisioned = true` on `module "edge"` and apply. The
   reprovision resource is new, so this first apply reprovisions once with the config the
   host already has — one reboot, after which every change applies the same way.

## Changing the configuration

Edit the module or its templates, then `terraform plan` / `apply`. A changed config
replaces `terraform_data.reprovision`, which copies the new Ignition config to the host,
stages it with `flatcar-reset --ignition-file`, and reboots. Ignition runs again from a
clean root filesystem, so nothing configured by the old version survives — except the
paths in `keep_paths`: `/var/log`, `/var/lib/crowdsec` (decisions, registrations),
`/var/lib/lego` (the certificate and ACME account, so reprovisions never touch Let's
Encrypt's rate limits), and `/var/lib/alloy` (journal positions, so nothing is shipped twice). Expect about a minute of downtime.

Terraform connects as `core` with the admin key from SOPS, so nothing needs to be in your
SSH agent — but the apply has to run from Management or `wg-management`.

Nothing on the host is hot-reloaded and nothing should be changed by hand: a manual
change lasts until the next reprovision.

## Access

One dedicated ed25519 key, kept only in SOPS (admin recipient). Load it straight into
your agent — it never touches disk:

```bash
sops -d --extract '["edge_ssh_private_key"]' terraform/secrets.sops.yaml | ssh-add -
ssh core@10.69.50.10
```

From Management or `wg-management` only. Both the router (nothing
else forwards into the DMZ) and the host's own nftables policy enforce that. The host
accepts public keys only, for `core` only, with its single Terraform-managed ed25519 host
key, and allows no forwarding of any kind (`DisableForwarding`).

## Updates

Flatcar updates itself from the stable channel (A/B partitions), and `update_engine` reboots
into a new version inside the window set by `reboot_window` — Tuesdays 04:00–05:00.

## Egress

The DMZ has no general internet access. The router lets it reach two address lists, filled
by the router's DNS: each allowed hostname has a `FWD` record (forwarder `upstream`) that adds
every address it answers with to its list:

- `dmz-egress-https` on TCP `443`: the edge module's `egress_https_hosts` output — CrowdSec's
  central API, hub (`cdn-hub` serves the index `cscli hub update` fetches at every start,
  `hub-data` the items) and version check, Flatcar's update servers, Let's Encrypt, Route53, and Docker Hub (its
  registry, auth, and the CloudFront and Cloudflare CDNs it redirects layer downloads to).
- `dmz-egress-dns` on `53`: the `lilstrudel.com` zone's own nameservers, which lego asks
  directly to confirm its challenge record has propagated.

Because the edge resolves every name through the router, the address it is about to connect
to is listed by the answer that told it the address, and stays listed for the record's TTL
plus `address-list-extra-time` (1 hour). Hostname entries in the address list itself would
not do: the router re-resolves them on its own schedule, and load-balanced names such as
`api.crowdsec.net` and `registry-1.docker.io` hand each query a different few addresses, so
the edge connects to ones the list does not hold. Anything else is logged with the prefix
`dmz-egress-denied` and dropped, and the `DmzEgressDenied` alert fires:

```logql
{job="routeros"} |= "dmz-egress-denied forward:"
```

The `forward:` matters: the router also logs its own config changes, and a change to that
rule quotes the prefix.

The likeliest cause is Docker Hub moving its layer downloads to another CDN, which breaks
image pulls at the next reprovision. Add the new hostname to `egress_https_hosts`. Only the
names listed there are allowed, even when another name resolves to the same addresses:
`version.crowdsec.net` shares Cloudflare addresses with `hub-data.crowdsec.net`, and
CrowdSec restarts in a loop at startup without it. The denied connection's log line names only
the address, so find the hostname in the failing service's own log. Alloy
runs with `--disable-reporting`, so it never tries to send usage statistics.

## Intel AMT

The NIC carries an Intel AMT stack that a previous owner provisioned in admin control mode,
on its own static address (`10.121.159.35`), with an unknown password. It cannot be turned
off from MEBx without that password; why it is tolerated, and how it is contained, is in
[Decisions → Public Exposure](../decisions/public-exposure.md#hardware). Check its state
from any live Linux on the box with Intel's
[rpc-go](https://github.com/device-management-toolkit/rpc-go):

```bash
modprobe mei_me
./rpc_linux_x64 amtinfo      # Control Mode: pre-provisioning means it is cleared
```

Set *Intel AMT Capability → Restrict MEBx Access* in the BIOS so the Ctrl+P menu stays
behind the BIOS admin password.

## Refreshing the router's lists by hand

The router's schedulers run `refresh-geo-us` weekly and `refresh-crowdsec` hourly. To run one
now, use the router's terminal (`/system script run refresh-crowdsec`), or send that same
line to the REST API's `/execute`. Don't use the REST `/system/script/run` endpoint: under
it, `/file read` comes back empty, so the script finds 0 entries and keeps the previous list.
The result is logged as `loaded N entries into crowdsec-a` (or `-b`). The router sends the `crowdsec:` prefix as the syslog tag, so Loki stores the line without it.

## Recovery

A config that breaks networking or SSH cannot be fixed over the network. Use the console:
either fix forward in Terraform and reinstall from the ISO (steps 2–5), or — since a
reinstall is cheap — just reinstall.
