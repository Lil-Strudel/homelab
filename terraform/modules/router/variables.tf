variable "identity" {
  type = string
}

variable "wan_interface" {
  type = string
}

variable "base_ip" {
  type = string
}

variable "vlans" {
  type = map(number)
}

variable "trunk_ports" {
  type = list(string)
}

variable "access_ports" {
  type = map(number)
}

variable "bgp_peers" {
  description = "eBGP peers, keyed by connection name -> remote node IP"
  type        = map(string)
  default     = {}
}

variable "enforce_firewall" {
  description = "When false, the catch-all input/forward drop rules are created but disabled, so a bad apply can't lock you out. Verify the accept rules, then set true for stage 2."
  type        = bool
  default     = false
}

variable "internet_vlans" {
  description = "VLAN names permitted to reach the WAN. Any VLAN left out has no internet access."
  type        = list(string)
  default     = ["Home", "Guest", "DMZ", "Trusted", "Management"]
}

variable "services_cidr" {
  description = "Routed range holding cluster LoadBalancer IPs. Not a VLAN and not an L2 segment — the router only ever learns /32s in it over BGP, so rules must match dst-address rather than out-interface."
  type        = string
}

variable "control_plane_vip" {
  description = "kube-vip's control-plane address, the one BGP-learned route outside services_cidr"
  type        = string
}

variable "admin_sources" {
  description = "Comma-separated prefixes allowed to reach the router's ssh, winbox and www-ssl services"
  type        = string
}

variable "snmp_targets" {
  description = "Management-VLAN hosts the cluster may poll over SNMP (UDP 161). Pod egress is SNAT'd to a Trusted-VLAN node address, so this is the one hole from Trusted into Management."
  type        = list(string)
  default     = []
}

variable "dns_records" {
  description = "Internal static DNS A records served by the router's resolver, keyed by FQDN -> IP"
  type        = map(string)
  default     = {}
}

variable "dns_subdomain_records" {
  description = "Internal static DNS A records that also answer for every subdomain beneath them, keyed by FQDN -> IP"
  type        = map(string)
  default     = {}
}

variable "dhcp_leases" {
  description = "Static DHCP reservations, keyed by a stable name"
  type = map(object({
    address     = string
    mac_address = string
    server      = string
    client_id   = optional(string)
  }))
  default = {}
}

variable "wg_home_private_key" {
  type      = string
  sensitive = true
}

variable "wg_management_private_key" {
  type      = string
  sensitive = true
}

variable "wg_home_port" {
  type    = number
  default = 51820
}

variable "wg_management_port" {
  type    = number
  default = 51821
}

variable "wg_home_peers" {
  description = "WireGuard clients for the home tunnel, keyed by a stable name. address is the client's /32 on 10.69.70.0/24."
  type = map(object({
    public_key    = string
    address       = string
    preshared_key = optional(string)
  }))
  default = {}
}

variable "wg_management_peers" {
  description = "WireGuard clients for the management tunnel, keyed by a stable name. address is the client's /32 on 10.69.80.0/24."
  type = map(object({
    public_key    = string
    address       = string
    preshared_key = optional(string)
  }))
  default = {}
}

variable "edge_address" {
  description = "The DMZ edge host"
  type        = string
}

variable "edge_metrics_ports" {
  description = "Ports on the edge host the cluster's vmagent scrapes"
  type        = list(number)
}

variable "dmz_pinholes" {
  description = "The only destinations the DMZ may reach on the LAN, keyed by name"
  type = map(object({
    address  = string
    protocol = string
    port     = number
  }))
}

variable "address_list_sources" {
  description = "Address lists the router refreshes on a schedule, keyed by list name: where to fetch them, the widest prefix accepted, and the fewest entries that count as a good fetch"
  type = map(object({
    url         = string
    interval    = string
    min_prefix  = number
    min_entries = number
    ttl         = string
  }))
}

variable "public_ports" {
  description = "WAN ports forwarded to the edge host, mapped WAN port -> edge port. The geo and CrowdSec filters apply to these ports only; the WireGuard ports stay open from anywhere."
  type        = map(number)
}

variable "public_ingress_enabled" {
  description = "Whether the public ports are actually forwarded. False keeps the filters in place with nothing behind them."
  type        = bool
}

variable "public_conn_limit" {
  description = "Concurrent connections one source address may hold through the public ports; new ones beyond it are dropped."
  type        = number
  default     = 32
}

variable "dmz_egress" {
  description = "Hostnames the DMZ may reach on the internet: HTTPS on 443, and authoritative nameservers on 53. Resolved by the router into address lists."
  type = object({
    https = list(string)
    dns   = list(string)
  })
}
