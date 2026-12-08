# WiFi

The access point configuration follows the
[MikroTik WiFi manual](https://manual.mikrotik.com/docs/wireless/wifi.md) and its
[CAPsMAN guide](https://manual.mikrotik.com/docs/wireless/wifi/capsman.md). This page
records the choices that aren't defaults and why. The layout is in
[Reference → Network](../reference/network.md#wifi).

## CAPsMAN, with the manager on an AP

MikroTik directs wifi-qcom deployments to CAPsMAN rather than standalone APs, because
802.11r fast transition needs both APs "managed by the same instance of RouterOS". AP1
runs that instance, so nothing else in the network has to.

CAPsMAN cannot manage its own radios through `configuration.manager=capsman`. The manual
says to bind the same configuration profiles to the local radios instead, so
`access_point_1` sets `wifi1` (5 GHz) and `wifi2` (2.4 GHz) to the same per-band profiles
that the provisioning rules hand to AP2. Both APs therefore broadcast identical BSS
settings, which roaming depends on.

The manager's local radios only show the `R` (running) flag, and only become active
bridge ports, once a client associates. `/interface/wifi/monitor` still reports them as
`running` while they wait, so an idle AP1 radio flagged inactive is normal.

AP2's radios are provisioned as **dynamic** interfaces (`create-dynamic-enabled`). They
are recreated on every join, so nothing may reference them, and nothing does: the
datapath adds them to the bridge.

`upgrade-policy=require-same-version` stops AP1 from provisioning a CAP whose RouterOS
version differs from its own. A mismatched AP2 shows up in AP1's remote-cap list but
broadcasts nothing. Upgrade both APs together, AP1 first.

## Client VLAN through the datapath, not bridge PVIDs

The old configuration made `wifi1` and `wifi2` bridge access ports with a PVID, which
put every WiFi client on Management. wifi-qcom tags client traffic in the driver from the
datapath's `vlan-id`, and the radio joins the bridge on its own, so the PVID approach
is redundant. On a CAP, whose dynamic interfaces can't be bridge ports in Terraform, it
can't work at all.

Each CAP keeps a local `capdp` datapath holding only the bridge, which is the manual's
wifi-qcom CAP example. It resolves the bridge on the CAP, and the `vlan-id` still
inherits from the manager's datapath, because an interface falls through to its
configuration profile for any datapath field it leaves unset. Traffic is forwarded on the
CAP (`traffic-processing=on-cap`, the default), so client traffic never hairpins through
AP1.

## Security

- **WPA2 + WPA3-PSK**: the manual's examples pair them. WPA3-capable clients get SAE and
  mandatory management-frame protection; older clients still connect over WPA2. If a
  device refuses to join, try removing `wpa3-psk` first: some older clients mishandle
  transition mode.
- **802.11r with FT-over-DS**, as in the manual's CAPsMAN example.
- **WPS disabled.** It defaults to `push-button`, and the network has no use for it.

## Strudel-IoT, for devices that won't join Strudel

Some devices never even try to associate with `Strudel`. A Samsung HW-Q990H soundbar
received the credentials during setup, and neither AP logged a single association attempt
from it, even at `wireless,debug`. Signal was not the problem: the soundbar sits about 15 feet
from AP1, and once it had a network it would join, it did so at −57 dBm. Owners of earlier
Q990 models report the same behaviour, and the fix they settle on is dropping WPA3. The device
appears to read the advertised security (WPA2/WPA3 transition mode, the FT AKMs,
management-frame protection) and give up without contacting the AP.

`Strudel-IoT` turns every one of those off: WPA2-PSK only, no 802.11r, management protection
disabled, and no 802.11k/v (`steering.rrm`/`wnm`). The soundbar joined it on the first try.
It is the network for any device that can't cope with `Strudel`, and it lands on the IoT VLAN,
so whatever joins it gets the internet and nothing else.

It runs on both bands. Samsung publishes no band preference for the Q990H, and owner reports
on recent Q990s split between 5 GHz trouble and no difference, so the device chooses.

Each `Strudel` radio carries it as a virtual interface, so it shares that radio's channel and
needs no entry in `channel_plan`. On AP1 the virtual interfaces (`wifi1-iot`, `wifi2-iot`)
are Terraform resources. AP2 gets them through `slave-configurations` on its provisioning
rules, which only take effect when AP2's radios are re-provisioned. After changing what a
provisioning rule creates, run `/interface/wifi/radio/provision` on AP1 against AP2's radios.
It drops AP2's clients for a few seconds, and RouterOS may hand the dynamic interfaces
different names (`cap-wifi1` and `cap-wifi2` can swap), which is harmless because nothing
references them.

## Roaming

802.11k neighbor reports and solicited 802.11v transitions are on by default. Both APs
share an SSID and authentication settings, so RouterOS puts all four radios in one
dynamic neighbor group without extra config.

The client still decides when to roam. A phone in AP2's room could hold AP1 at around
−75 dBm for hours. That never reached the default −80 dBm threshold for unsolicited
802.11v requests, so the AP never asked it to move. The threshold is raised to
**−70 dBm**. It is still only a request, and no client is deauthenticated
(`transition-time` stays `unlimited`). An access-list signal range would force the move,
but the manual warns that a client rejected repeatedly may start avoiding that AP.

## Channels

Each AP gets its own channels, set in `channel_plan` in `terraform/main.tf`:

| AP | 5 GHz | 2.4 GHz |
| --- | --- | --- |
| AP1 | 36–48 (`5180`–`5240`), 80 MHz | 1 (`2412`), 20 MHz |
| AP2 | 149–161 (`5745`–`5805`), 80 MHz | 11 (`2462`), 20 MHz |

- **A fixed split, not auto-selection.** CAPsMAN does not coordinate channels: each
  radio picks its own, and two APs that scan at the same moment, at boot or when AP2
  rejoins, can land in the same block. Ours did twice, which halves both APs' airtime.
  Splitting the channels makes overlap impossible. Nothing is left to choose, so there is
  no nightly reselection either, which would only drop clients.
- **Both 5 GHz radios keep full 80 MHz.** Only two non-DFS 80 MHz blocks exist that
  every client can use, which is one per AP. DFS channels would add room, but a radar
  detection forces the AP off and disconnects its clients. The 165–177 block (UNII-4) is
  non-DFS too, but many clients from before 2020 cannot use it at all.
- **2.4 GHz at 20 MHz on 1 and 11**, the classic two-AP plan. 40 MHz on 2.4 GHz only
  overlaps neighbouring networks. The Zigbee channel choice relies on staying at or
  below 11 (see [Home Automation](home-automation.md#zigbee-channel-25)).
- **Country `United States`.** RouterOS defaults to Latvia, whose power limits and
  channel set differ.

The manager binds its own profiles directly. AP2's reach it through provisioning rules
matched on its identity (`identity_regexp`), so a future CAP needs its own entry in
`channel_plan`.

**Deleting a profile that is still in use inlines it.** When a channel profile is
deleted while a configuration or interface still uses it, RouterOS copies its values
onto that object, and those inline values then override any profile assigned later.
Terraform cannot see them, so its plan stays clean while the radio runs the old settings.
Point everything at the new profile before deleting the old one. If it happens anyway,
`/interface/wifi/print detail` shows the resolved values, and
`/interface/wifi unset <radio> value-name=channel.frequency` (or the same under
`/interface/wifi/configuration`) clears each leftover field.

## Hardening

The manual notes that APs "are not firewall protected", so the AP module builds on the
switch module and inherits its service hardening: no telnet/ftp/www/api,
ssh/winbox/www-ssl restricted to the admin sources, strong SSH crypto, and MAC services
and neighbor discovery confined to the Management VLAN.
