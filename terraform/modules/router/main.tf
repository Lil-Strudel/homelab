terraform {
  required_providers {
    routeros = {
      source = "terraform-routeros/routeros"
    }
  }
}

###############
# Router Config
###############
resource "routeros_system_identity" "identity" {
  name = var.identity
}

#################
# Internet Access
#################
resource "routeros_ip_dhcp_client" "dhcp_client" {
  interface = var.wan_interface
}

locals {
  dns_upstreams = ["9.9.9.9", "149.112.112.112", "8.8.8.8", "1.1.1.1"]
}

resource "routeros_ip_dns" "dns-server" {
  allow_remote_requests = true
  # Applies to the dmz_egress FWD records' entries, which otherwise expire with the record
  # while a connection to the address may still be opening.
  address_list_extra_time = "1h"
  servers                 = local.dns_upstreams
}

resource "routeros_ip_dns_forwarders" "upstream" {
  name        = "upstream"
  dns_servers = local.dns_upstreams
}

resource "routeros_ip_cloud" "cloud" {
  ddns_enabled = "auto"
  update_time  = false
}

resource "routeros_ip_dns_record" "static" {
  for_each = var.dns_records

  name    = each.key
  address = each.value
  type    = "A"
  ttl     = "5m"
}

resource "routeros_ip_dns_record" "subdomain" {
  for_each = var.dns_subdomain_records

  name            = each.key
  match_subdomain = true
  address         = each.value
  type            = "A"
  ttl             = "5m"
}

resource "routeros_ip_firewall_nat" "nat_rule" {
  action        = "masquerade"
  chain         = "srcnat"
  out_interface = var.wan_interface
  comment       = "Masquerade internal traffic"
}

#################
# Creating Bridge 
#################
resource "routeros_interface_bridge" "bridge" {
  name           = "bridge"
  vlan_filtering = true
}

################
# Creating VLANS
################
module "vlan" {
  source   = "../vlan"
  for_each = var.vlans

  bridge  = routeros_interface_bridge.bridge.name
  name    = each.key
  id      = each.value
  base_ip = var.base_ip
}

###################
# Configuring Ports
###################
module "trunk_ports" {
  source = "../trunk_ports"

  bridge     = routeros_interface_bridge.bridge.name
  vlans      = var.vlans
  interfaces = var.trunk_ports
}

module "access_ports" {
  source = "../access_ports"

  bridge       = routeros_interface_bridge.bridge.name
  access_ports = var.access_ports
}

############
# WireGuard
############
resource "routeros_interface_wireguard" "wg_home" {
  name        = "wg-home"
  listen_port = var.wg_home_port
  private_key = var.wg_home_private_key
  comment     = "Home VPN (personal / trusted devices)"
}

resource "routeros_ip_address" "wg_home" {
  interface = routeros_interface_wireguard.wg_home.name
  address   = "10.69.70.1/24"
}

resource "routeros_interface_wireguard_peer" "wg_home" {
  for_each = var.wg_home_peers

  interface       = routeros_interface_wireguard.wg_home.name
  public_key      = each.value.public_key
  preshared_key   = each.value.preshared_key
  allowed_address = [each.value.address]
  is_responder    = true
  client_address  = each.value.address
  client_dns      = "10.69.70.1"
}

resource "routeros_interface_wireguard" "wg_management" {
  name        = "wg-management"
  listen_port = var.wg_management_port
  private_key = var.wg_management_private_key
  comment     = "Management VPN (admin)"
}

resource "routeros_ip_address" "wg_management" {
  interface = routeros_interface_wireguard.wg_management.name
  address   = "10.69.80.1/24"
}

resource "routeros_interface_wireguard_peer" "wg_management" {
  for_each = var.wg_management_peers

  interface       = routeros_interface_wireguard.wg_management.name
  public_key      = each.value.public_key
  preshared_key   = each.value.preshared_key
  allowed_address = [each.value.address]
  is_responder    = true
  client_address  = each.value.address
  client_dns      = "10.69.80.1"
}

###################################
# Interface Lists For Firewall Rules
###################################
resource "routeros_interface_list" "wan_list" {
  name = "WAN_List"
}
resource "routeros_interface_list_member" "wan_list_member" {
  interface = var.wan_interface
  list      = routeros_interface_list.wan_list.name
}

# Every VLAN interface, plus the WireGuard tunnels — used by the router-service (DHCP/DNS/NTP) input rules.
resource "routeros_interface_list" "vlan_list" {
  name = "VLAN_List"
}
resource "routeros_interface_list_member" "vlan_list_member" {
  for_each = var.vlans

  interface = "${each.key}_VLAN"
  list      = routeros_interface_list.vlan_list.name
}
resource "routeros_interface_list_member" "vlan_list_member_wg" {
  for_each = toset([routeros_interface_wireguard.wg_home.name, routeros_interface_wireguard.wg_management.name])

  interface = each.value
  list      = routeros_interface_list.vlan_list.name
}

# Management only. MAC-telnet / MAC-Winbox stay available as a recovery path when IP
# routing is broken, but only from the segment that already has full router access.
resource "routeros_interface_list" "management_list" {
  name = "Management_List"
}
resource "routeros_interface_list_member" "management_list_member" {
  interface = "Management_VLAN"
  list      = routeros_interface_list.management_list.name
}

resource "routeros_interface_list" "internet_list" {
  name = "Internet_List"
}
resource "routeros_interface_list_member" "internet_list_member" {
  for_each = toset(var.internet_vlans)

  interface = "${each.key}_VLAN"
  list      = routeros_interface_list.internet_list.name
}
resource "routeros_interface_list_member" "internet_list_member_wg" {
  for_each = toset([routeros_interface_wireguard.wg_home.name, routeros_interface_wireguard.wg_management.name])

  interface = each.value
  list      = routeros_interface_list.internet_list.name
}

######################
# Input Firewall Rules
######################
resource "routeros_ip_firewall_filter" "input_wireguard" {
  chain        = "input"
  action       = "accept"
  protocol     = "udp"
  dst_port     = "${var.wg_home_port},${var.wg_management_port}"
  comment      = "Allow WireGuard"
  place_before = routeros_ip_firewall_filter.input_established.id
}

resource "routeros_ip_firewall_filter" "input_established" {
  chain            = "input"
  action           = "accept"
  connection_state = "established,related"
  comment          = "Allow Established & Related"
  place_before     = routeros_ip_firewall_filter.input_icmp.id
}

resource "routeros_ip_firewall_filter" "input_invalid" {
  chain            = "input"
  action           = "drop"
  connection_state = "invalid"
  comment          = "Drop Invalid"
  place_before     = routeros_ip_firewall_filter.input_icmp.id
}

resource "routeros_ip_firewall_filter" "input_icmp" {
  chain        = "input"
  action       = "accept"
  protocol     = "icmp"
  comment      = "Allow ICMP"
  place_before = routeros_ip_firewall_filter.input_dhcp.id
}

resource "routeros_ip_firewall_filter" "input_dhcp" {
  chain             = "input"
  action            = "accept"
  protocol          = "udp"
  dst_port          = "67"
  in_interface_list = routeros_interface_list.vlan_list.name
  comment           = "Allow DHCP from all VLANs"
  place_before      = routeros_ip_firewall_filter.input_dns_udp.id
}

resource "routeros_ip_firewall_filter" "input_dns_udp" {
  chain             = "input"
  action            = "accept"
  protocol          = "udp"
  dst_port          = "53"
  in_interface_list = routeros_interface_list.vlan_list.name
  comment           = "Allow DNS (UDP) from all VLANs"
  place_before      = routeros_ip_firewall_filter.input_dns_tcp.id
}

resource "routeros_ip_firewall_filter" "input_dns_tcp" {
  chain             = "input"
  action            = "accept"
  protocol          = "tcp"
  dst_port          = "53"
  in_interface_list = routeros_interface_list.vlan_list.name
  comment           = "Allow DNS (TCP) from all VLANs"
  place_before      = routeros_ip_firewall_filter.input_ntp.id
}

resource "routeros_system_ntp_client" "ntp" {
  enabled = true
  mode    = "unicast"
  servers = ["time.cloudflare.com", "pool.ntp.org"]
}

resource "routeros_system_ntp_server" "ntp" {
  enabled         = true
  broadcast       = false
  multicast       = false
  manycast        = false
  use_local_clock = false
}

resource "routeros_ip_firewall_filter" "input_ntp" {
  chain             = "input"
  action            = "accept"
  protocol          = "udp"
  dst_port          = "123"
  in_interface_list = routeros_interface_list.vlan_list.name
  comment           = "Allow NTP from all VLANs"
  place_before      = routeros_ip_firewall_filter.input_bgp.id
}

resource "routeros_ip_firewall_filter" "input_bgp" {
  chain        = "input"
  action       = "accept"
  protocol     = "tcp"
  dst_port     = "179"
  in_interface = "Trusted_VLAN"
  comment      = "Allow BGP peering from cluster nodes"
  place_before = routeros_ip_firewall_filter.input_management.id
}

resource "routeros_ip_firewall_filter" "input_management" {
  chain        = "input"
  action       = "accept"
  in_interface = "Management_VLAN"
  comment      = "Allow Management VLAN full router access"
  place_before = routeros_ip_firewall_filter.input_wg_management.id
}

resource "routeros_ip_firewall_filter" "input_wg_management" {
  chain        = "input"
  action       = "accept"
  in_interface = routeros_interface_wireguard.wg_management.name
  comment      = "Allow Management VPN full router access"
  place_before = routeros_ip_firewall_filter.input_drop.id
}

resource "routeros_ip_firewall_filter" "input_drop" {
  chain    = "input"
  action   = "drop"
  comment  = "Drop All Input (staged: enforce_firewall)"
  disabled = !var.enforce_firewall
}

########################
# Forward Firewall Rules
########################
resource "routeros_ip_firewall_filter" "forward_established" {
  chain            = "forward"
  action           = "accept"
  connection_state = "established,related"
  comment          = "Allow Established & Related"
  place_before     = routeros_ip_firewall_filter.forward_internet.id
}

resource "routeros_ip_firewall_filter" "forward_invalid" {
  chain            = "forward"
  action           = "drop"
  connection_state = "invalid"
  comment          = "Drop Invalid"
  place_before     = routeros_ip_firewall_filter.forward_internet.id
}

resource "routeros_ip_dns_record" "dmz_egress" {
  for_each = merge(
    { for host in var.dmz_egress.https : "https/${host}" => { list = "dmz-egress-https", host = host } },
    { for host in var.dmz_egress.dns : "dns/${host}" => { list = "dmz-egress-dns", host = host } },
  )

  name         = each.value.host
  type         = "FWD"
  forward_to   = routeros_ip_dns_forwarders.upstream.name
  address_list = each.value.list
  comment      = "DMZ egress allowlist"
}

resource "routeros_ip_firewall_filter" "forward_dmz_egress_https" {
  chain              = "forward"
  action             = "accept"
  protocol           = "tcp"
  dst_port           = "443"
  in_interface       = "DMZ_VLAN"
  out_interface_list = routeros_interface_list.wan_list.name
  dst_address_list   = "dmz-egress-https"
  comment            = "DMZ egress allowlist: HTTPS"
  place_before       = routeros_ip_firewall_filter.forward_dmz_egress_log.id
}

resource "routeros_ip_firewall_filter" "forward_dmz_egress_dns" {
  for_each = toset(["udp", "tcp"])

  chain              = "forward"
  action             = "accept"
  protocol           = each.value
  dst_port           = "53"
  in_interface       = "DMZ_VLAN"
  out_interface_list = routeros_interface_list.wan_list.name
  dst_address_list   = "dmz-egress-dns"
  comment            = "DMZ egress allowlist: authoritative DNS (${each.value})"
  place_before       = routeros_ip_firewall_filter.forward_dmz_egress_log.id
}

resource "routeros_ip_firewall_filter" "forward_dmz_egress_log" {
  chain              = "forward"
  action             = "log"
  connection_state   = "new"
  in_interface       = "DMZ_VLAN"
  out_interface_list = routeros_interface_list.wan_list.name
  log_prefix         = "dmz-egress-denied"
  comment            = "Log DMZ egress outside the allowlist"
  place_before       = routeros_ip_firewall_filter.forward_internet.id
}

resource "routeros_ip_firewall_filter" "forward_internet" {
  chain              = "forward"
  action             = "accept"
  in_interface_list  = routeros_interface_list.internet_list.name
  out_interface_list = routeros_interface_list.wan_list.name
  comment            = "Internet access"
  place_before       = routeros_ip_firewall_filter.forward_home_services.id
}

# Matched on dst-address, not out-interface: service IPs are BGP /32s whose next hop is a
# Trusted-VLAN node, so these packets leave via Trusted_VLAN. Matching the interface would
# also expose the nodes themselves — the Talos API, the kube API, and the smart-home radios.
resource "routeros_ip_firewall_filter" "forward_home_services" {
  chain        = "forward"
  action       = "accept"
  in_interface = "Home_VLAN"
  dst_address  = var.services_cidr
  comment      = "Home -> Services"
  place_before = routeros_ip_firewall_filter.forward_management_all.id
}

resource "routeros_ip_firewall_filter" "forward_management_all" {
  chain              = "forward"
  action             = "accept"
  in_interface       = "Management_VLAN"
  out_interface_list = routeros_interface_list.vlan_list.name
  comment            = "Management -> all VLANs"
  place_before       = routeros_ip_firewall_filter.forward_wg_home_home.id
}

resource "routeros_ip_firewall_filter" "forward_wg_home_home" {
  chain         = "forward"
  action        = "accept"
  in_interface  = routeros_interface_wireguard.wg_home.name
  out_interface = "Home_VLAN"
  comment       = "Home VPN -> Home"
  place_before  = routeros_ip_firewall_filter.forward_wg_home_services.id
}

resource "routeros_ip_firewall_filter" "forward_wg_home_services" {
  chain        = "forward"
  action       = "accept"
  in_interface = routeros_interface_wireguard.wg_home.name
  dst_address  = var.services_cidr
  comment      = "Home VPN -> Services"
  place_before = routeros_ip_firewall_filter.forward_wg_management.id
}

resource "routeros_ip_firewall_filter" "forward_wg_management" {
  chain              = "forward"
  action             = "accept"
  in_interface       = routeros_interface_wireguard.wg_management.name
  out_interface_list = routeros_interface_list.vlan_list.name
  comment            = "Management VPN -> all VLANs"
  place_before       = routeros_ip_firewall_filter.forward_drop.id
}

resource "routeros_ip_firewall_addr_list" "snmp_targets" {
  for_each = toset(var.snmp_targets)

  list    = "SNMP_Targets"
  address = each.value
}

resource "routeros_ip_firewall_filter" "forward_trusted_snmp" {
  chain            = "forward"
  action           = "accept"
  in_interface     = "Trusted_VLAN"
  out_interface    = "Management_VLAN"
  protocol         = "udp"
  dst_port         = "161"
  dst_address_list = "SNMP_Targets"
  comment          = "Cluster -> SNMP targets on Management"
  place_before     = routeros_ip_firewall_filter.forward_drop.id
}

resource "routeros_ip_firewall_filter" "forward_dmz_pinhole" {
  for_each = var.dmz_pinholes

  chain        = "forward"
  action       = "accept"
  in_interface = "DMZ_VLAN"
  dst_address  = each.value.address
  protocol     = each.value.protocol
  dst_port     = tostring(each.value.port)
  comment      = "DMZ -> ${each.key}"
  place_before = routeros_ip_firewall_filter.forward_drop.id
}

resource "routeros_ip_firewall_filter" "forward_trusted_edge_metrics" {
  chain         = "forward"
  action        = "accept"
  in_interface  = "Trusted_VLAN"
  out_interface = "DMZ_VLAN"
  dst_address   = var.edge_address
  protocol      = "tcp"
  dst_port      = join(",", var.edge_metrics_ports)
  comment       = "Cluster -> edge host metrics"
  place_before  = routeros_ip_firewall_filter.forward_drop.id
}

resource "routeros_ip_firewall_filter" "forward_drop" {
  chain    = "forward"
  action   = "drop"
  comment  = "Drop All Forward (staged: enforce_firewall)"
  disabled = !var.enforce_firewall
}

#######################
# IPv6 Firewall Rules
#######################
# Nothing routes IPv6 here, but every interface still has a link-local address and the
# router's services answer on it — without these rules the IPv4 policy is bypassable.
resource "routeros_ipv6_firewall_filter" "input_established" {
  chain            = "input"
  action           = "accept"
  connection_state = "established,related"
  comment          = "Allow Established & Related"
  place_before     = routeros_ipv6_firewall_filter.input_invalid.id
}

resource "routeros_ipv6_firewall_filter" "input_invalid" {
  chain            = "input"
  action           = "drop"
  connection_state = "invalid"
  comment          = "Drop Invalid"
  place_before     = routeros_ipv6_firewall_filter.input_icmp.id
}

resource "routeros_ipv6_firewall_filter" "input_icmp" {
  chain        = "input"
  action       = "accept"
  protocol     = "icmpv6"
  comment      = "Allow ICMPv6"
  place_before = routeros_ipv6_firewall_filter.input_management.id
}

resource "routeros_ipv6_firewall_filter" "input_management" {
  chain        = "input"
  action       = "accept"
  in_interface = "Management_VLAN"
  comment      = "Allow Management VLAN full router access"
  place_before = routeros_ipv6_firewall_filter.input_drop.id
}

resource "routeros_ipv6_firewall_filter" "input_drop" {
  chain    = "input"
  action   = "drop"
  comment  = "Drop All Input (staged: enforce_firewall)"
  disabled = !var.enforce_firewall
}

resource "routeros_ipv6_firewall_filter" "forward_drop" {
  chain    = "forward"
  action   = "drop"
  comment  = "Drop All Forward (staged: enforce_firewall)"
  disabled = !var.enforce_firewall
}

#################
# Service Hardening
#################
resource "routeros_ip_service" "disabled" {
  for_each = {
    "telnet"  = 23
    "ftp"     = 21
    "www"     = 80
    "api"     = 8728
    "api-ssl" = 8729
  }

  numbers  = each.key
  port     = each.value
  disabled = true
}

resource "routeros_ip_service" "ssh" {
  numbers = "ssh"
  port    = 22
  address = var.admin_sources
}

resource "routeros_ip_service" "winbox" {
  numbers = "winbox"
  port    = 8291
  address = var.admin_sources
}

# certificate must be declared: leaving it out strips the cert from the REST endpoint every
# provider alias uses, and the next apply cannot connect.
resource "routeros_ip_service" "www_ssl" {
  numbers     = "www-ssl"
  port        = 6729
  certificate = "tls-cert"
  tls_version = "only-1.2"
  address     = var.admin_sources
}

resource "routeros_ip_ssh_server" "ssh" {
  strong_crypto = true
  host_key_type = "ed25519"
}

resource "routeros_system_user_settings" "users" {
  minimum_password_length = 16
}

resource "routeros_tool_bandwidth_server" "btest" {
  enabled = false
}

resource "routeros_ip_settings" "hardening" {
  accept_redirects    = false
  accept_source_route = false
  tcp_syncookies      = true
  rp_filter           = "loose" # not strict: BGP + the kube-vip VIP make return paths asymmetric
}

resource "routeros_tool_mac_server" "mac_server" {
  allowed_interface_list = routeros_interface_list.management_list.name
}

resource "routeros_tool_mac_server_winbox" "mac_winbox" {
  allowed_interface_list = routeros_interface_list.management_list.name
}

resource "routeros_ip_neighbor_discovery_settings" "discovery" {
  discover_interface_list = routeros_interface_list.management_list.name
}

####################
# Raw (pre-conntrack)
####################
# The raw table drops before connection tracking, so scan and flood traffic costs no
# conntrack state. Reputation and geo lists land here once the edge host feeds them.
resource "routeros_ip_firewall_raw" "wan_dns_drop" {
  chain             = "prerouting"
  action            = "drop"
  protocol          = "udp"
  dst_port          = "53"
  in_interface_list = routeros_interface_list.wan_list.name
  comment           = "Never answer DNS from WAN (the resolver has allow-remote-requests on)"
  place_before      = routeros_ip_firewall_raw.wan_icmp_limit.id
}

# Order is load-bearing: the accept must precede the drop, or every ICMP packet from the
# WAN is discarded rather than just the excess — which black-holes PMTUD.
resource "routeros_ip_firewall_raw" "wan_icmp_limit" {
  chain             = "prerouting"
  action            = "accept"
  protocol          = "icmp"
  limit             = "10,20:packet"
  in_interface_list = routeros_interface_list.wan_list.name
  comment           = "Rate-limit ICMP from WAN"
  place_before      = routeros_ip_firewall_raw.wan_icmp_drop.id
}

resource "routeros_ip_firewall_raw" "wan_icmp_drop" {
  chain             = "prerouting"
  action            = "drop"
  protocol          = "icmp"
  in_interface_list = routeros_interface_list.wan_list.name
  comment           = "Drop ICMP from WAN above the rate limit"
}

resource "routeros_ip_firewall_raw" "dmz_dhcp_discover" {
  chain        = "prerouting"
  action       = "accept"
  protocol     = "udp"
  src_address  = "0.0.0.0"
  src_port     = "68"
  dst_port     = "67"
  in_interface = "DMZ_VLAN"
  comment      = "DMZ anti-spoofing: let DHCP discovery through"
  place_before = routeros_ip_firewall_raw.dmz_antispoof.id
}

# The edge host's NIC also carries a provisioned Intel AMT stack on a foreign static address,
# so nothing sourced outside the DMZ subnet may enter the router from that segment.
resource "routeros_ip_firewall_raw" "dmz_antispoof" {
  chain        = "prerouting"
  action       = "drop"
  src_address  = "!${var.base_ip}.${var.vlans["DMZ"]}.0/24"
  in_interface = "DMZ_VLAN"
  comment      = "DMZ anti-spoofing: drop sources outside the DMZ subnet"
}

###################
# Static DHCP Leases
###################
resource "routeros_ip_dhcp_server_lease" "lease" {
  for_each = var.dhcp_leases

  address     = each.value.address
  mac_address = each.value.mac_address
  server      = each.value.server
  client_id   = each.value.client_id
}

#############
# BGP Peering
#############
resource "routeros_routing_filter_rule" "cluster_in" {
  chain   = "cluster-in"
  rule    = "if ((dst in ${var.services_cidr} && dst-len == 32) || dst == ${var.control_plane_vip}/32) { accept } else { reject }"
  comment = "Cluster nodes may only announce service /32s and the control-plane VIP"
}

resource "routeros_routing_bgp_connection" "peer" {
  for_each = var.bgp_peers

  as            = "65100"
  name          = each.key
  router_id     = "10.69.60.1"
  routing_table = "main"

  local {
    role = "ebgp"
  }

  remote {
    address = "${each.value}/32"
    as      = "65000"
  }

  input {
    filter = routeros_routing_filter_rule.cluster_in.chain
  }

  output {
    default_originate = "always"
  }

  lifecycle {
    # RouterOS 7.22 dropped add-path-out and moved router-id to the BGP instance, but the
    # provider still sends both (terraform-provider-routeros#959). Any in-place update is
    # rejected, yet the provider saves the new state anyway: make the change on the router
    # by hand too, or state silently diverges from the device.
    ignore_changes = [add_path_out, router_id]
  }
}

#########################
# Scheduled address lists
#########################
# Each list alternates between <name>-a and <name>-b: a refresh fills the idle one, then
# empties the other, so there is never a moment with no list loaded. Entries carry a TTL so
# they stay dynamic: static ones are written to flash and logged as config changes, one
# line per entry.
resource "routeros_system_script" "address_list_refresh" {
  for_each = var.address_list_sources

  name                     = "refresh-${each.key}"
  policy                   = ["ftp", "read", "write", "test"]
  dont_require_permissions = false
  source = templatefile("${path.module}/scripts/address-list-refresh.rsc.tftpl", {
    url         = each.value.url
    list        = each.key
    min_prefix  = each.value.min_prefix
    min_entries = each.value.min_entries
    ttl         = each.value.ttl
  })
}

resource "routeros_system_scheduler" "address_list_refresh" {
  for_each = var.address_list_sources

  name       = "refresh-${each.key}"
  start_time = "startup"
  interval   = each.value.interval
  policy     = ["ftp", "read", "write", "test"]
  on_event   = "/system script run ${routeros_system_script.address_list_refresh[each.key].name}"
}

#################
# Public ingress
#################
locals {
  public_wan_ports = join(",", keys(var.public_ports))
}

resource "routeros_ip_firewall_raw" "public_crowdsec_drop" {
  for_each = toset(["crowdsec-a", "crowdsec-b"])

  chain             = "prerouting"
  action            = "drop"
  protocol          = "tcp"
  dst_port          = local.public_wan_ports
  in_interface_list = routeros_interface_list.wan_list.name
  src_address_list  = each.value
  log               = true
  log_prefix        = "public-blocked-crowdsec"
  comment           = "Public ports: drop CrowdSec-banned sources (${each.value})"
  place_before      = routeros_ip_firewall_raw.public_geo_accept["geo-us-a"].id
}

resource "routeros_ip_firewall_raw" "public_geo_accept" {
  for_each = toset(["geo-us-a", "geo-us-b"])

  chain             = "prerouting"
  action            = "accept"
  protocol          = "tcp"
  dst_port          = local.public_wan_ports
  in_interface_list = routeros_interface_list.wan_list.name
  src_address_list  = each.value
  comment           = "Public ports: allow US sources (${each.value})"
  place_before      = routeros_ip_firewall_raw.public_drop.id
}

resource "routeros_ip_firewall_raw" "public_drop" {
  chain             = "prerouting"
  action            = "drop"
  protocol          = "tcp"
  dst_port          = local.public_wan_ports
  in_interface_list = routeros_interface_list.wan_list.name
  log               = true
  log_prefix        = "public-blocked-geo"
  comment           = "Public ports: drop everything not allowed above"
}

resource "routeros_ip_firewall_nat" "public_dstnat" {
  for_each = var.public_ingress_enabled ? var.public_ports : {}

  chain             = "dstnat"
  action            = "dst-nat"
  protocol          = "tcp"
  dst_port          = each.key
  in_interface_list = routeros_interface_list.wan_list.name
  to_addresses      = var.edge_address
  to_ports          = tostring(each.value)
  comment           = "Public ingress: WAN ${each.key} -> edge ${each.value}"
}

resource "routeros_ip_firewall_filter" "forward_public_ingress" {
  count = var.public_ingress_enabled ? 1 : 0

  chain                = "forward"
  action               = "accept"
  connection_nat_state = "dstnat"
  in_interface_list    = routeros_interface_list.wan_list.name
  out_interface        = "DMZ_VLAN"
  dst_address          = var.edge_address
  comment              = "Public ingress: WAN -> edge (dst-nat only)"
  place_before         = routeros_ip_firewall_filter.forward_drop.id
}

resource "routeros_ip_firewall_filter" "forward_public_conn_limit" {
  count = var.public_ingress_enabled ? 1 : 0

  chain                = "forward"
  action               = "drop"
  protocol             = "tcp"
  connection_state     = "new"
  connection_nat_state = "dstnat"
  connection_limit     = "${var.public_conn_limit},32"
  in_interface_list    = routeros_interface_list.wan_list.name
  log                  = true
  log_prefix           = "public-blocked-connlimit"
  comment              = "Public ingress: drop sources over ${var.public_conn_limit} concurrent connections"
  place_before         = routeros_ip_firewall_filter.forward_public_ingress[0].id
}
