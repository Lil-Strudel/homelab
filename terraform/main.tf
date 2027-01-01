terraform {
  backend "s3" {
    bucket       = "strudelan-tfstate-3c9b7ca5"
    key          = "homelab/terraform.tfstate"
    region       = "us-west-2"
    profile      = "strudelan"
    encrypt      = true
    use_lockfile = true
  }
  required_providers {
    routeros = {
      source  = "terraform-routeros/routeros"
      version = "1.99.1"
    }
    sops = {
      source  = "carlpett/sops"
      version = "~> 1.4"
    }
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
    butane = {
      source  = "poseidon/butane"
      version = "0.15.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.4"
    }
  }
}

provider "aws" {
  region  = "us-west-2"
  profile = "strudelan"
}

provider "aws" {
  alias   = "dns"
  region  = "us-east-1"
  profile = "lil-strudel"
}

resource "random_id" "tfstate_suffix" {
  byte_length = 4
}

resource "aws_s3_bucket" "tfstate" {
  bucket = "strudelan-tfstate-${random_id.tfstate_suffix.hex}"
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

output "tfstate_bucket" {
  description = "Name of the S3 bucket holding Terraform state"
  value       = aws_s3_bucket.tfstate.bucket
}

data "sops_file" "secrets" {
  source_file = "secrets.sops.yaml"
}

locals {
  vlans = {
    Home       = 10,
    Guest      = 20,
    Security   = 30,
    IoT        = 40,
    DMZ        = 50,
    Trusted    = 60,
    Management = 100,
  }
  base_ip = "10.69"
  domain  = "lilstrudel.io"

  # Cluster LoadBalancer IPs. Deliberately outside every VLAN's /24: no interface owns it,
  # so no host ever treats a service IP as directly connected and ARPs for it on-segment.
  # The router only ever learns /32s here over BGP from the Trusted-VLAN workers.
  services_cidr = "10.69.65.0/24"

  control_plane_vip = "10.69.60.10"

  # Management VLAN + the wg-management tunnel: the only sources allowed to reach any
  # device's ssh, winbox or REST endpoint.
  admin_sources = "${local.base_ip}.${local.vlans["Management"]}.0/24,${local.base_ip}.80.0/24"

  # Listing a zone here grants the cert-manager IAM user write access to it — a zone
  # left out cannot be issued certs via DNS-01. See route53.tf.
  zones = toset([
    local.domain,
    "16e.link",
    "strudelconsulting.com",
    "aaronsanto.com",
  ])

  # Kept out of local.zones on purpose: the cluster must never be able to write public DNS.
  public_zone = "lilstrudel.com"

  # Single source of truth for cluster services, keyed by FQDN, and the allocation record
  # for the services range: this is the one place to look up a taken IP or claim a free
  # one. `ip` is the pinned Cilium LoadBalancer IP, `zone` must be one of local.zones.
  #
  # `expose` is the whole internet-facing decision for a service: it drives the edge's
  # HAProxy config, its TLS hostname allowlist and the DMZ -> service pinhole together, so
  # a service without it cannot be reached from the WAN. `null` means internal-only.
  # `hostname_key` names the SOPS secret holding the public hostname's first label.
  services = {
    "vault.lilstrudel.io"       = { ip = "10.69.65.20", zone = local.domain, expose = null }
    "dashy.lilstrudel.io"       = { ip = "10.69.65.24", zone = local.domain, expose = null }
    "immich.lilstrudel.io"      = { ip = "10.69.65.25", zone = local.domain, expose = null }
    "period.lilstrudel.io"      = { ip = "10.69.65.27", zone = local.domain, expose = null }
    "secret.lilstrudel.io"      = { ip = "10.69.65.26", zone = local.domain, expose = null }
    "ceph.lilstrudel.io"        = { ip = "10.69.65.10", zone = local.domain, expose = null }
    "mc.lilstrudel.io"          = { ip = "10.69.65.30", zone = local.domain, expose = null, match_subdomain = true }
    "grafana.lilstrudel.io"     = { ip = "10.69.65.40", zone = local.domain, expose = null }
    "loki.lilstrudel.io"        = { ip = "10.69.65.41", zone = local.domain, expose = null }
    "vmsingle.lilstrudel.io"    = { ip = "10.69.65.42", zone = local.domain, expose = null }
    "syslog.lilstrudel.io"      = { ip = "10.69.65.43", zone = local.domain, expose = null }
    "alloy.lilstrudel.io"       = { ip = "10.69.65.44", zone = local.domain, expose = null }
    "hubble.lilstrudel.io"      = { ip = "10.69.65.45", zone = local.domain, expose = null }
    "alloy-dmz.lilstrudel.io"   = { ip = "10.69.65.46", zone = local.domain, expose = null }
    "jellyfin.lilstrudel.io"    = { ip = "10.69.65.50", zone = local.domain, expose = null }
    "seerr.lilstrudel.io"       = { ip = "10.69.65.51", zone = local.domain, expose = null }
    "shoko.lilstrudel.io"       = { ip = "10.69.65.52", zone = local.domain, expose = null }
    "sonarr.lilstrudel.io"      = { ip = "10.69.65.53", zone = local.domain, expose = null }
    "radarr.lilstrudel.io"      = { ip = "10.69.65.54", zone = local.domain, expose = null }
    "prowlarr.lilstrudel.io"    = { ip = "10.69.65.55", zone = local.domain, expose = null }
    "bazarr.lilstrudel.io"      = { ip = "10.69.65.56", zone = local.domain, expose = null }
    "qbittorrent.lilstrudel.io" = { ip = "10.69.65.57", zone = local.domain, expose = null }
    "sabnzbd.lilstrudel.io"     = { ip = "10.69.65.58", zone = local.domain, expose = null }
    "kavita.lilstrudel.io" = { ip = "10.69.65.59", zone = local.domain, expose = {
      hostname_key = "public_hostname_kavita"
      deny_paths   = ["/api/plugin/", "/swagger"]
      login_paths  = ["/api/account/login"]
    } }
    "audiobookshelf.lilstrudel.io" = { ip = "10.69.65.60", zone = local.domain, expose = {
      hostname_key = "public_hostname_audiobookshelf"
      deny_paths   = ["/feed/", "/share/", "/public/share/"]
      login_paths  = ["/login"]
    } }
    "shelfmark.lilstrudel.io"   = { ip = "10.69.65.61", zone = local.domain, expose = null }
    "suwayomi.lilstrudel.io"    = { ip = "10.69.65.62", zone = local.domain, expose = null }
    "jellystat.lilstrudel.io"   = { ip = "10.69.65.63", zone = local.domain, expose = null }
    "cleanuparr.lilstrudel.io"  = { ip = "10.69.65.64", zone = local.domain, expose = null }
    "qbit-manage.lilstrudel.io" = { ip = "10.69.65.65", zone = local.domain, expose = null }
    "home.lilstrudel.io"        = { ip = "10.69.65.70", zone = local.domain, expose = null }
    "z2m.lilstrudel.io"         = { ip = "10.69.65.71", zone = local.domain, expose = null }
    "zwave.lilstrudel.io"       = { ip = "10.69.65.72", zone = local.domain, expose = null }
    "16e.link"                  = { ip = "10.69.65.21", zone = "16e.link", expose = null }
    "admin.16e.link"            = { ip = "10.69.65.22", zone = "16e.link", expose = null }
  }

  # The hostname must also reach the server's mc-router.itzg.me/externalServerName
  # annotation (Flux substitutes it from minecraft-substitutions), since mc-router replays
  # the handshake.
  minecraft = {
    hostname = "${data.sops_file.secrets.data["public_hostname_minecraft"]}.${local.public_zone}"
    wan_port = 30565
  }

  exposed_services = {
    for fqdn, s in local.services : split(".", fqdn)[0] => merge(s.expose, { internal_name = fqdn, address = s.ip })
    if s.expose != null
  }

  # WAN-side entry point for exposed services: the DMZ edge host, reached via dst-nat.
  # Empty until that host exists, which keeps the public wildcard record dormant.
  public_ingress_ip = "10.69.50.10"
}

provider "routeros" {
  hosturl  = "10.69.100.1:6729"
  username = data.sops_file.secrets.data["routeros_username"]
  password = data.sops_file.secrets.data["routeros_password"]
  insecure = true
  alias    = "ccr2004"
}

provider "routeros" {
  hosturl  = "10.69.100.10:6729"
  username = data.sops_file.secrets.data["routeros_username"]
  password = data.sops_file.secrets.data["routeros_password"]
  insecure = true
  alias    = "crs326"
}

provider "routeros" {
  hosturl  = "10.69.100.11:6729"
  username = data.sops_file.secrets.data["routeros_username"]
  password = data.sops_file.secrets.data["routeros_password"]
  insecure = true
  alias    = "crs312"
}

provider "routeros" {
  hosturl  = "10.69.100.12:6729"
  username = data.sops_file.secrets.data["routeros_username"]
  password = data.sops_file.secrets.data["routeros_password"]
  insecure = true
  alias    = "crs310"
}

provider "routeros" {
  hosturl  = "10.69.100.14:6729"
  username = data.sops_file.secrets.data["routeros_username"]
  password = data.sops_file.secrets.data["routeros_password"]
  insecure = true
  alias    = "hexs"
}

provider "routeros" {
  hosturl  = "10.69.100.20:6729"
  username = data.sops_file.secrets.data["routeros_username"]
  password = data.sops_file.secrets.data["routeros_password"]
  insecure = true
  alias    = "cAPax-1"
}

provider "routeros" {
  hosturl  = "10.69.100.21:6729"
  username = data.sops_file.secrets.data["routeros_username"]
  password = data.sops_file.secrets.data["routeros_password"]
  insecure = true
  alias    = "cAPax-2"
}

module "router" {
  source = "./modules/router"
  providers = {
    routeros = routeros.ccr2004
  }

  identity      = "router"
  wan_interface = "ether1"

  base_ip = local.base_ip

  vlans             = local.vlans
  services_cidr     = local.services_cidr
  control_plane_vip = local.control_plane_vip
  admin_sources     = local.admin_sources

  dns_records           = { for fqdn, svc in local.services : fqdn => svc.ip if !try(svc.match_subdomain, false) }
  dns_subdomain_records = { for fqdn, svc in local.services : fqdn => svc.ip if try(svc.match_subdomain, false) }

  enforce_firewall = true

  internet_vlans = ["Home", "Guest", "IoT", "Trusted", "Management"]

  trunk_ports = ["sfp-sfpplus2", "ether10"]
  access_ports = {
    "ether2"  = local.vlans["DMZ"]
    "ether5"  = local.vlans["Management"]
    "ether6"  = local.vlans["Management"]
    "ether7"  = local.vlans["Management"]
    "ether8"  = local.vlans["Management"]
    "ether12" = local.vlans["Management"]
  }

  bgp_peers = {
    "Makima-1 Peer" = "10.69.60.11"
    "Makima-2 Peer" = "10.69.60.12"
    "Makima-3 Peer" = "10.69.60.13"
    "Rem-1 Peer"    = "10.69.60.21"
    "Rem-2 Peer"    = "10.69.60.22"
    "Rem-3 Peer"    = "10.69.60.23"
    "Rem-4 Peer"    = "10.69.60.24"
  }

  dhcp_leases = {
    makima-1   = { address = "10.69.60.11", mac_address = "6C:B3:11:87:36:A8", server = "Trusted_DHCP_Server" }
    makima-2   = { address = "10.69.60.12", mac_address = "6C:B3:11:86:A5:32", server = "Trusted_DHCP_Server" }
    makima-3   = { address = "10.69.60.13", mac_address = "6C:B3:11:87:3A:C6", server = "Trusted_DHCP_Server" }
    trusted-21 = { address = "10.69.60.21", mac_address = "6C:B3:11:87:38:AC", server = "Trusted_DHCP_Server" }
    trusted-22 = { address = "10.69.60.22", mac_address = "6C:B3:11:87:3A:5C", server = "Trusted_DHCP_Server" }
    trusted-23 = { address = "10.69.60.23", mac_address = "6C:B3:11:74:89:C0", server = "Trusted_DHCP_Server" }
    trusted-24 = { address = "10.69.60.24", mac_address = "24:6E:96:BA:41:A0", server = "Trusted_DHCP_Server" }
    trusted-30 = { address = "10.69.60.30", mac_address = "D8:3A:DD:F8:00:79", server = "Trusted_DHCP_Server", client_id = "1:d8:3a:dd:f8:0:79" }
    mgmt-30    = { address = "10.69.100.30", mac_address = "D8:3A:DD:68:92:7C", server = "Management_DHCP_Server", client_id = "1:d8:3a:dd:68:92:7c" }
    mgmt-32    = { address = "10.69.100.32", mac_address = "18:66:DA:9A:5F:63", server = "Management_DHCP_Server" }
    mgmt-40    = { address = "10.69.100.40", mac_address = "28:29:86:8C:51:59", server = "Management_DHCP_Server" }
    mgmt-41    = { address = "10.69.100.41", mac_address = "28:29:86:A7:11:36", server = "Management_DHCP_Server" }
  }

  snmp_targets = ["10.69.100.40", "10.69.100.41"]

  edge_address       = module.edge.ip
  edge_metrics_ports = module.edge.metrics_ports
  public_ports = {
    "443"                              = module.edge.public_ports.https
    tostring(local.minecraft.wan_port) = module.edge.public_ports.minecraft
  }
  public_ingress_enabled = local.public_ingress_ip != ""

  address_list_sources = {
    geo-us   = { url = "https://www.ipdeny.com/ipblocks/data/aggregated/us-aggregated.zone", interval = "1w", min_prefix = 6, min_entries = 10000, ttl = "15d" }
    crowdsec = { url = module.edge.blocklist_url, interval = "1h", min_prefix = 16, min_entries = 1, ttl = "3h" }
  }
  dmz_egress = {
    https = module.edge.egress_https_hosts
    dns   = [for ns in data.aws_route53_zone.public.name_servers : trimsuffix(ns, ".")]
  }
  dmz_pinholes = merge(
    { "alloy-dmz" = { address = local.services["alloy-dmz.lilstrudel.io"].ip, protocol = "tcp", port = 443 } },
    { for name, s in local.exposed_services : name => { address = s.address, protocol = "tcp", port = 443 } },
    { "minecraft" = { address = local.services["mc.lilstrudel.io"].ip, protocol = "tcp", port = 25565 } },
  )

  wg_home_private_key       = data.sops_file.secrets.data["wireguard_home_private_key"]
  wg_management_private_key = data.sops_file.secrets.data["wireguard_management_private_key"]

  wg_home_peers = {
    home-phone    = { public_key = "X7PrlehY0YkbVyv5hC0/xokHpnt927U8FTk3LFLF3lc=", address = "10.69.70.2/32" }
    home-laptop   = { public_key = "Q9orqASTgur6XGd/A7shxZM54tnPUhQ2gAlZgS4jYiM=", address = "10.69.70.3/32" }
    sabrina-phone = { public_key = "S+ky/cNuY3WUszdJEdDU5TtmmU+TYwkRtSnNB4w8fXI=", address = "10.69.70.4/32" }
    alyssa-phone  = { public_key = "Q4NUoFxMKaYcu4ZXCXGL456r3SNbbn6YiUbZr67A0Ds=", address = "10.69.70.5/32" }
  }
  wg_management_peers = {
    mgmt-laptop = { public_key = "/cXRdojMazZKohtJy5v7BkYz8FoqhsydZvr9j25jfS0=", address = "10.69.80.2/32" }
  }
}

output "wg_home_public_key" {
  description = "Public key of the home WireGuard tunnel, for building client configs"
  value       = module.router.wg_home_public_key
}

output "wg_management_public_key" {
  description = "Public key of the management WireGuard tunnel, for building client configs"
  value       = module.router.wg_management_public_key
}

module "core_switch" {
  source = "./modules/switch"
  providers = {
    routeros = routeros.crs326
  }

  identity        = "core_switch"
  bridge_priority = "0x1000"

  base_ip    = local.base_ip
  ip_address = "10"

  vlans           = local.vlans
  management_vlan = local.vlans["Management"]
  admin_sources   = local.admin_sources

  trunk_ports = ["sfp-sfpplus2", "sfp-sfpplus8", "sfp-sfpplus24"]
  access_ports = {
    sfp-sfpplus1  = local.vlans["Trusted"]
    sfp-sfpplus3  = local.vlans["Trusted"]
    sfp-sfpplus9  = local.vlans["Trusted"]
    sfp-sfpplus11 = local.vlans["Trusted"]
    sfp-sfpplus17 = local.vlans["Trusted"]
    sfp-sfpplus19 = local.vlans["Trusted"]
    sfp-sfpplus23 = local.vlans["Trusted"]
  }
}

module "ethernet_switch" {
  source = "./modules/switch"
  providers = {
    routeros = routeros.crs312
  }

  identity = "ethernet_switch"

  base_ip    = local.base_ip
  ip_address = "11"

  vlans           = local.vlans
  management_vlan = local.vlans["Management"]
  admin_sources   = local.admin_sources

  trunk_ports = ["ether3", "ether4", "combo1"]
  access_ports = {
    ether1 = local.vlans["Management"]
    ether5 = local.vlans["Management"]
    ether6 = local.vlans["Management"]
    ether7 = local.vlans["Management"]
    ether8 = local.vlans["Management"]
  }
}

module "office_switch" {
  source = "./modules/switch"
  providers = {
    routeros = routeros.crs310
  }

  identity = "office_switch"

  base_ip    = local.base_ip
  ip_address = "12"

  vlans           = local.vlans
  management_vlan = local.vlans["Management"]
  admin_sources   = local.admin_sources

  trunk_ports = ["sfp-sfpplus1"]
  access_ports = {
    ether2 = local.vlans["Home"]
    ether3 = local.vlans["Home"]
    ether4 = local.vlans["Home"]
    ether5 = local.vlans["Home"]
    ether6 = local.vlans["Management"]
    ether8 = local.vlans["Management"]
  }
}

module "media_switch" {
  source = "./modules/switch"
  providers = {
    routeros = routeros.hexs
  }

  identity = "media_switch"

  base_ip    = local.base_ip
  ip_address = "14"

  vlans           = local.vlans
  management_vlan = local.vlans["Management"]
  admin_sources   = local.admin_sources

  trunk_ports = ["ether2"]
  access_ports = {
    ether3 = local.vlans["IoT"]
    ether4 = local.vlans["Home"]
    ether5 = local.vlans["Trusted"]
  }
}

module "wifi_config" {
  source = "./modules/wifi_config"
  providers = {
    routeros = routeros.cAPax-1
  }

  ssid       = "Strudel"
  passphrase = data.sops_file.secrets.data["wifi_strudel_password"]
  bridge     = module.access_point_1.bridge
  vlan_id    = local.vlans["Home"]

  iot_ssid       = "Strudel-IoT"
  iot_passphrase = data.sops_file.secrets.data["wifi_iot_password"]
  iot_vlan_id    = local.vlans["IoT"]

  manager_identity = module.access_point_1.identity
  channel_plan = {
    access_point_1 = { "2ghz" = ["2412"], "5ghz" = ["5180", "5200", "5220", "5240"] }
    access_point_2 = { "2ghz" = ["2462"], "5ghz" = ["5745", "5765", "5785", "5805"] }
  }
}

module "access_point_1" {
  source = "./modules/access_point"
  providers = {
    routeros = routeros.cAPax-1
  }

  capsman_role = "manager"
  radio_configurations = {
    wifi1 = module.wifi_config.configuration_names["access_point_1"]["5ghz"]
    wifi2 = module.wifi_config.configuration_names["access_point_1"]["2ghz"]
  }
  virtual_radio_configurations = {
    wifi1-iot = { master = "wifi1", configuration = module.wifi_config.iot_configuration_name }
    wifi2-iot = { master = "wifi2", configuration = module.wifi_config.iot_configuration_name }
  }

  identity = "access_point_1"

  base_ip    = local.base_ip
  ip_address = "20"

  vlans           = local.vlans
  management_vlan = local.vlans["Management"]
  admin_sources   = local.admin_sources

  trunk_ports = ["ether1"]
}

module "access_point_2" {
  source = "./modules/access_point"
  providers = {
    routeros = routeros.cAPax-2
  }

  capsman_role = "client"

  identity = "access_point_2"

  base_ip    = local.base_ip
  ip_address = "21"

  vlans           = local.vlans
  management_vlan = local.vlans["Management"]
  admin_sources   = local.admin_sources

  trunk_ports = ["ether1"]
}

module "edge" {
  source = "./modules/edge"

  hostname        = "edge"
  address         = "${local.base_ip}.${local.vlans["DMZ"]}.10/24"
  gateway         = "${local.base_ip}.${local.vlans["DMZ"]}.1"
  ssh_private_key = data.sops_file.secrets.data["edge_ssh_private_key"]
  admin_sources   = split(",", local.admin_sources)
  provisioned     = true

  metrics_sources  = ["${local.base_ip}.${local.vlans["Trusted"]}.0/24"]
  log_relay_url    = "https://alloy-dmz.${local.domain}/loki/api/v1/push"
  minecraft_routes = { (local.minecraft.hostname) = "${local.services["mc.lilstrudel.io"].ip}:25565" }
  public_services = { for name, s in local.exposed_services : name => {
    public_name   = "${data.sops_file.secrets.data[s.hostname_key]}.${local.public_zone}"
    internal_name = s.internal_name
    address       = s.address
    deny_paths    = s.deny_paths
    login_paths   = s.login_paths
  } }
  acme = {
    domains           = ["*.${local.public_zone}"]
    hosted_zone_id    = data.aws_route53_zone.public.zone_id
    access_key_id     = aws_iam_access_key.edge_acme.id
    secret_access_key = aws_iam_access_key.edge_acme.secret
  }
}

output "edge_ignition" {
  description = "Ignition config for the first install of the DMZ edge host (flatcar-install -i)."
  value       = module.edge.ignition
  sensitive   = true
}

output "edge_host_key" {
  description = "The DMZ edge host's SSH public key, for known_hosts."
  value       = "${module.edge.ip} ${module.edge.host_key}"
}

##########################################
# Syslog: every device ships to Loki
##########################################
module "syslog_router" {
  source = "./modules/syslog"
  providers = {
    routeros = routeros.ccr2004
  }

  target_ip = local.services["syslog.lilstrudel.io"].ip
}

module "syslog_core_switch" {
  source = "./modules/syslog"
  providers = {
    routeros = routeros.crs326
  }

  target_ip = local.services["syslog.lilstrudel.io"].ip
}

module "syslog_ethernet_switch" {
  source = "./modules/syslog"
  providers = {
    routeros = routeros.crs312
  }

  target_ip = local.services["syslog.lilstrudel.io"].ip
}

module "syslog_office_switch" {
  source = "./modules/syslog"
  providers = {
    routeros = routeros.crs310
  }

  target_ip = local.services["syslog.lilstrudel.io"].ip
}

module "syslog_media_switch" {
  source = "./modules/syslog"
  providers = {
    routeros = routeros.hexs
  }

  target_ip = local.services["syslog.lilstrudel.io"].ip
}

module "syslog_access_point_1" {
  source = "./modules/syslog"
  providers = {
    routeros = routeros.cAPax-1
  }

  target_ip = local.services["syslog.lilstrudel.io"].ip
}

module "syslog_access_point_2" {
  source = "./modules/syslog"
  providers = {
    routeros = routeros.cAPax-2
  }

  target_ip = local.services["syslog.lilstrudel.io"].ip
}
