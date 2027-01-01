# Network

The entire MikroTik network — router, switches, APs, VLANs, DHCP, BGP, WiFi, and the
firewall — is managed by Terraform. To stand it up, see
[Bootstrap → Network](../bootstrap/network.md). The BGP design (why two speakers, split
by role) is in
[Architecture → Load balancing](../architecture.md#load-balancing--the-control-plane-vip).

![Network Plan](../assets/network-plan.png)

## Addressing

Everything lives under `10.69.0.0/16`. Each VLAN gets its own `/24`, numbered by VLAN
ID: **`10.69.<vlan>.0/24`**, with the router as `.1`.

| VLAN | Name | Subnet | Purpose |
| --- | --- | --- | --- |
| 10 | Home | `10.69.10.0/24` | Personal devices |
| 20 | Guest | `10.69.20.0/24` | Isolated guest access |
| 30 | Security | `10.69.30.0/24` | Cameras / surveillance |
| 40 | IoT | `10.69.40.0/24` | Smart-home / untrusted IoT |
| 50 | DMZ | `10.69.50.0/24` | The internet-facing [edge host](../operations/edge.md), `10.69.50.10` |
| 60 | Trusted | `10.69.60.0/24` | Kubernetes nodes + trusted hosts |
| 100 | Management | `10.69.100.0/24` | Network gear, OOB (KVM, UPS) |

Within each `/24`, the address space is split by convention (set in
`terraform/modules/vlan`):

- **`.1`** — the router / gateway.
- **`.2`–`.127`** — static leases and VIPs.
- **`.128`–`.254`** — the DHCP dynamic pool.

Keeping the dynamic pool in the upper half means static assignments (nodes, the
kube-vip VIP, etc.) never collide with a DHCP lease.

Two ranges sit outside the VLAN scheme:

| Range | What it is |
| --- | --- |
| `10.69.65.0/24` | Cluster `LoadBalancer` service IPs — **not a VLAN**: no interface, no L2 segment, no DHCP. It exists only as BGP `/32`s. |
| `10.69.70.0/24`, `10.69.80.0/24` | The two WireGuard tunnels, each its own routed subnet. |

## Switching

The router's main trunk, `sfp-sfpplus2`, carries all VLANs to the **core switch**
(CRS326), which aggregates SFP+ links and passes the trunk on to two switches: the
**10G switch** (CRS312), which distributes 10G copper, and, over fiber, the **office
switch** (CRS310).
A second trunk, `ether10`, feeds the **media switch** (hEX S) directly. Every switch hangs
off one of those two router trunks, so the router's trunks have to be configured before
anything downstream is reachable. Each switch has its own management IP on
VLAN 100.

The core switch is the RSTP root bridge (priority `0x1000`; every other bridge keeps the
default `0x8000`). Left at the default, the root goes to whichever device has the lowest
MAC address, which had been an access point, so a redundant link was resolved around
it rather than the core.

| Device | Port | Mode | Connects to |
| --- | --- | --- | --- |
| Router | `ether1` | WAN | House modem |
| Router | `sfp-sfpplus2` | Trunk | Core switch `sfp-sfpplus2` |
| Router | `ether2` | DMZ | Edge host |
| Router | `ether5`–`ether8` | Management | Local management access |
| Router | `ether10` | Trunk | Media switch `ether2` |
| Core switch | `sfp-sfpplus2` | Trunk | Router |
| Core switch | `sfp-sfpplus8` | Trunk | Office switch `sfp-sfpplus1` (fiber) |
| Core switch | `sfp-sfpplus24` | Trunk | 10G switch `combo1` |
| Core switch | `sfp-sfpplus1`, `3`, `9`, `11`, `17`, `19` | Trusted | Cluster nodes |
| Core switch | `sfp-sfpplus23` | Trusted | rem-4 (R730xd) X520 port 1 |
| 10G switch | `combo1` | Trunk | Core switch |
| 10G switch | `ether1` | Management | rem-4 iDRAC |
| 10G switch | `ether3` | Trunk | Access point 1 (via PoE injector) |
| 10G switch | `ether4` | Trunk | Access point 2 (via PoE injector) |
| 10G switch | `ether5` | Management | KVM switch |
| 10G switch | `ether6` | Management | PiKVM |
| 10G switch | `ether7`, `ether8` | Management | UPSes |
| Office switch | `sfp-sfpplus1` | Trunk | Core switch `sfp-sfpplus8` (fiber) |
| Office switch | `ether2`–`ether5` | Home | Office devices |
| Office switch | `ether6` | Management | Local management access |
| Office switch | `ether8` | Management | Local management access |
| Media switch | `ether2` | Trunk | Router `ether10` |
| Media switch | `ether3` | Trusted | Radio bridge |
| Media switch | `ether1`, `ether4` | Home | Media center devices (CoreELEC on `ether4`) |
| Media switch | `ether5` | IoT | TV |

Ports not listed are off the bridge.

The media switch's trunk sits on `ether2`, not `ether1`, because this hEX S revision
(E60iUGS, Airoha EN7523) wires `ether1` straight to the CPU rather than the switch chip.
`ether1` can never be hardware-offloaded, so anything crossing it is bridged in software.
Only a low-traffic device belongs there.

Switches and access points run their own resolver pointed at the router
(`10.69.100.1`) with `allow-remote-requests` off — a client of the router's resolver, never
an open one on Management. That is what lets a switch resolve names for its own
outbound work, such as `check-for-updates`.

The router is also the network's NTP server. It syncs from `time.cloudflare.com` and
`pool.ntp.org` and serves time only once it is synced itself (`use-local-clock` off), so no
client ever adopts the router's free-running clock. The DMZ edge host is its first client.

## WiFi

Two cAP ax APs run under **CAPsMAN**: AP1 is the manager and AP2 a CAP, so the
`Strudel` SSID roams across both with 802.11r/k/v. Each AP trunks every VLAN on its
`ether1` and is managed on VLAN 100, exactly like a switch; `ether2` is off the bridge.

| SSID | Bands | Clients land on | Security |
| --- | --- | --- | --- |
| `Strudel` | 2.4 GHz (20 MHz) + 5 GHz (80 MHz, non-DFS), a fixed channel split per AP | Home (VLAN 10) | WPA2/WPA3-PSK, 802.11r, WPS off |
| `Strudel-IoT` | Both, as a virtual interface on each `Strudel` radio | IoT (VLAN 40) | WPA2-PSK only, no 802.11r/k/v, no management-frame protection |

The profiles live on AP1 (`terraform/modules/wifi_config`). AP1 binds them to its own
radios directly, and provisioning rules push them to AP2. Each AP tags client traffic
with the datapath's VLAN on the CAP itself, so client traffic never passes through AP1.
Why each setting is what it is: [Decisions → WiFi](../decisions/wifi.md). Adopting an
AP: [Bootstrap → Network](../bootstrap/network.md#adopt-an-access-point).

## BGP

All seven nodes peer with the router over BGP (no ARP/L2 tricks). The router is
AS **65100**, the cluster is AS **65000**. One `CiliumLoadBalancerIPPool`,
`services-pool` (`cilium/lb-pool.yaml`), covers `10.69.65.1`–`10.69.65.254` and serves
every `LoadBalancer` service; kube-vip advertises the control-plane VIP separately.

Because the services range is not a VLAN, every host — on any segment, or over WireGuard
— reaches a service IP by routing to its gateway, which holds the `/32`. Nothing treats
a service address as directly connected. Why the range is laid out that way, and what it
implies for firewall rules, is in
[Decisions → Service Networking](../decisions/service-networking.md).

Each service **pins** its IP (`lbipam.cilium.io/ips`); `local.services` in
`terraform/main.tf` is the allocation record — the one place to look up a taken address
or claim a free one. The full BGP design (two speakers split by node role) is in
[Architecture → Load balancing](../architecture.md#load-balancing--the-control-plane-vip);
the router-side setup is in [Bootstrap → Network](../bootstrap/network.md).

## WireGuard / Remote Access

Two built-in WireGuard tunnels on the router provide roadwarrior VPN access from
anywhere, including from inside the LAN. Both are reached at **`vpn.lilstrudel.io`**, whose
address is kept current by the [dynamic-DNS job](../operations/dns-and-certificates.md#dynamic-dns).
That name resolves to the WAN address on every network, so a client on a VLAN hits the
router's `input` chain on that VLAN's interface — which is why the listen ports are open
on every interface, not just the WAN.
Because MikroTik WireGuard is L3-only, each tunnel is its own routed `/24` — a client is
*routed* toward a role, not bridged onto a VLAN's L2 segment — and its reach is set by
firewall rules that mirror that role.

| Tunnel | Subnet | Port | Role — reaches |
| --- | --- | --- | --- |
| `wg-home` | `10.69.70.0/24` | `51820/udp` | Personal / trusted devices (phone, etc.): Home, the services range `10.69.65.0/24`, internet. **No Trusted, no Management, no router admin.** |
| `wg-management` | `10.69.80.0/24` | `51821/udp` | Admin: every VLAN + full router access + internet. |

Adding a client is a day-2 task — see [Operations → VPN Access](../operations/vpn-access.md).

## Firewall

The router runs a **default-deny** policy in both `input` and `forward` — isolation comes
from the *absence* of an allow rule plus a catch-all drop, not from per-pair block rules.
It is enforced (`enforce_firewall = true` in `terraform/main.tf`).

The shape of it is a **user plane / admin plane split**. Home and `wg-home` reach cluster
*services* and nothing else of the cluster; the machinery behind those services — the
Talos API, the Kubernetes API, the kubelet, the smart-home radios, and every other host on
Trusted — is reachable only from Management and `wg-management`.

| From ↓ | Internet | Reaches | Notes |
| --- | --- | --- | --- |
| Home (10) | ✅ | `10.69.65.0/24` | services only — not the nodes that back them |
| Guest (20) | ✅ | — | fully isolated (also wants AP client isolation) |
| Security (30) | ❌ | — | fully isolated |
| IoT (40) | ✅ | — | isolated from every other VLAN; devices on `Strudel-IoT` need the cloud to register |
| DMZ (50) | allowlist | the log relay `10.69.65.46:443`, `443` on each exposed service's address, and the cluster's mc-router `10.69.65.30:25565` | the edge host; one pinhole per destination it needs (`dmz_pinholes`, the exposed services' generated from `expose`). Internet only to the hostnames in `dmz_egress`; anything else is logged (`dmz-egress-denied`) and dropped — see [Edge Host → Egress](../operations/edge.md#egress) |
| Trusted (60) | ✅ | SNMP to the UPS cards | cluster nodes; pods reach services in-cluster, never through the router |
| Management (100) | ✅ | everything | the admin plane |
| `wg-home` | ✅ | Home, `10.69.65.0/24` | user plane; no Trusted, no Management, no router admin |
| `wg-management` | ✅ | everything | admin plane; full router access |

The two service rules match on **`dst-address = 10.69.65.0/24`**, not on an out-interface.
Service traffic egresses via `Trusted_VLAN` toward whichever node holds the backend, so an
interface match would hand out the nodes along with the services. The range is never a
source — pod traffic leaves SNAT'd to a node address — so it needs no source-side rule.

Trusted has one hole into the DMZ: **TCP to the edge host's metrics ports**, so the cluster's
vmagent can scrape it. Pod egress is SNAT'd to a node address, so the rule matches the whole
VLAN; the edge's own firewall narrows it to the same ports.

Trusted has exactly one hole into Management: **UDP 161 to the `SNMP_Targets` address
list** (the two UPS cards, from `snmp_targets` in `terraform/main.tf`), so the in-cluster
`snmp-exporter` can poll them. Pod egress is SNAT'd to the node's Trusted address, which is
why the rule matches the whole VLAN rather than a pod range; the cards' own SNMPv3 access
list narrows it again — see [Operations → UPS](../operations/ups.md).

Router **`input`** is locked to the Management VLAN and the `wg-management` tunnel. The
exceptions are the services a router has to answer for anyone: DHCP, DNS, and NTP from
every VLAN and both tunnels, ICMP, BGP from `Trusted_VLAN`, and the two WireGuard listen
ports from any interface (they are already open to the internet, and a peer still needs a
registered key). That set is what keeps the policy from black-holing the network or
locking out the VPN. Both chains drop `connection-state=invalid` right after accepting
established traffic.

### IPv6

Nothing on the network routes IPv6, and the ISP hands out no prefix — but every router
interface, `ether1` included, still carries a link-local address, and `ssh`, `winbox` and
`www-ssl` answer on it. The IPv4 policy does not apply there, so the IPv6 filter mirrors
its shape: accept established, drop invalid, accept ICMPv6 (neighbour discovery needs it),
give `Management_VLAN` full access, drop everything else. `forward` is a bare drop. If the
ISP ever offers a prefix, the forward chain is where the allow rules go.

### BGP import filter

Every peer's `input.filter` is the `cluster-in` chain, which accepts only `/32`s inside
`10.69.65.0/24` and the control-plane VIP `10.69.60.10/32`, and rejects the rest. Without
it, any node — or anything that compromises Cilium — could announce a more-specific route
(say `10.69.100.40/32`) and win it over the connected `/24` by longest-prefix match.
A new BGP-announced range has to be added to the rule, or its routes are silently dropped.

### Router hardening

Beyond the filter policy, the router itself is trimmed to what is actually used:

| Setting | State | Why |
| --- | --- | --- |
| `telnet`, `ftp`, `www`, `api`, `api-ssl` | disabled | Unused management surfaces. |
| `reverse-proxy` (443) | disabled **by hand** | Unused. The routeros provider (1.99.1) rejects it as a service name, so it is set once with `/ip/service/disable reverse-proxy` and Terraform does not track it. Repeat that on a new or reset device. |
| `winbox` (8291), `ssh`, `www-ssl` (6729) | kept, `address` limited to Management + `wg-management` | Winbox and SSH are the human paths; `www-ssl` is the REST endpoint every Terraform provider alias talks to. The address limit holds even if a firewall change goes wrong. |
| `www-ssl` TLS | `only-1.2` | Drops TLS 1.0/1.1. |
| SSH | `strong-crypto`, ed25519 host key | Drops weak ciphers and the RSA-2048 host key. |
| IP Cloud DDNS | left at `auto` | RouterOS only accepts `yes` or `auto`; `auto` stays off while Back To Home is revoked. `vpn.lilstrudel.io` is kept by the in-cluster [ddns job](../operations/dns-and-certificates.md#dynamic-dns), not MikroTik's cloud. |
| Minimum password length | 16 | Applies to the next password change, not the current one. |
| MAC-server, MAC-Winbox, neighbour discovery | scoped to `Management_List` | MAC-level access stays as a recovery path for when IP routing is broken, but only from the segment that already has full router access. |
| Bandwidth-test server | off | Nothing uses it; it is a free DoS amplifier. |
| `tcp_syncookies` | on | Cheap SYN-flood protection on the router's own listeners. |
| `accept_redirects`, `accept_source_route` | off | Neither is legitimate traffic here. |
| `rp_filter` | `loose` | **Not strict:** BGP `/32`s and the kube-vip VIP make return paths legitimately asymmetric, which strict mode would drop. |

The three switches get the same treatment from `modules/switch` — the same disabled
services, `address` limits, SSH, cloud, and password settings, and MAC-server, MAC-Winbox
and neighbour discovery scoped to their own `Management_List` (the `Management_VLAN`
interface). Without that, any device on a switch access port could reach the switch's
login over layer 2 regardless of VLAN.

A `raw` prerouting chain handles WAN noise before connection tracking, so scans and floods
cost no conntrack state:

| Rule | Effect |
| --- | --- |
| drop UDP `53` from WAN | The resolver runs with `allow-remote-requests` for LAN clients; this makes sure it is never an open resolver. |
| accept ICMP from WAN, limited `10,20:packet` | Keeps ping and PMTUD working at a sane rate. |
| drop ICMP from WAN | Everything above that rate. |

The DMZ gets an anti-spoofing pair in the same chain: DHCP discovery from `0.0.0.0` is
accepted, then anything arriving on `DMZ_VLAN` not sourced from `10.69.50.0/24` is dropped.
`rp_filter` is loose, so the default route would otherwise make any source look valid —
and the edge host's NIC carries an Intel AMT stack on a foreign address.

The **public ports** (`443` and Minecraft's `30565`, forwarded to the edge host's `8443`
and `25565` while
`public_ingress_ip` is set) get their own filter at the end of the chain: drop sources in
either CrowdSec list, accept sources in either US list, drop the rest. It matches the WAN
interface and those ports only — the WireGuard ports stay open from anywhere. In the forward
chain, a source already holding 32 connections through them has new ones dropped
(`public_conn_limit`), so one address cannot exhaust the edge. Both lists are
refreshed by router scripts on a schedule; see
[Decisions → Public Exposure](../decisions/public-exposure.md#crowdsec-and-the-router-in-tandem).

The ICMP pair's order is load-bearing: the accept must precede the drop, or every WAN ICMP
packet is discarded instead of just the excess — which black-holes path-MTU discovery.

> The diagram source is editable — [`network-plan.drawio`](../assets/network-plan.drawio).
