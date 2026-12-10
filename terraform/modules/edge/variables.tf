variable "hostname" {
  type = string
}

variable "address" {
  description = "Static address in CIDR form, e.g. 10.69.50.10/24"
  type        = string
}

variable "gateway" {
  description = "Default gateway; also the DNS and NTP server"
  type        = string
}

variable "timezone" {
  type    = string
  default = "America/Denver"
}

variable "ssh_private_key" {
  description = "The admin key (OpenSSH format): its public half is authorized for core, and Terraform reprovisions with it"
  type        = string
  sensitive   = true
}

variable "admin_sources" {
  description = "CIDRs the host firewall accepts SSH from"
  type        = list(string)
}

variable "reboot_window" {
  description = "When update_engine may reboot after applying an update (locksmith syntax)"
  type = object({
    start  = string
    length = string
  })
  default = {
    start  = "Tue 04:00"
    length = "1h"
  }
}

variable "provisioned" {
  description = "False until the first install from the ignition output. True makes every config change reprovision the host over SSH."
  type        = bool
  default     = false
}

variable "keep_paths" {
  description = "Regexes of paths that survive a reprovision (flatcar-reset --keep-paths)"
  type        = list(string)
  default     = ["/var/log", "/var/lib/crowdsec", "/var/lib/lego", "/var/lib/alloy"]
}

variable "metrics_sources" {
  description = "CIDRs allowed to scrape the host's metrics ports"
  type        = list(string)
}

variable "log_relay_url" {
  description = "Loki push endpoint of the cluster's DMZ log relay"
  type        = string
}

variable "acme" {
  description = "Wildcard certificate: the domains to cover and the Route53 credentials scoped to their _acme-challenge record"
  type = object({
    domains           = list(string)
    hosted_zone_id    = string
    access_key_id     = string
    secret_access_key = string
  })
  sensitive = true
}

variable "sni_allowlist" {
  description = "TLS hostnames the edge serves. A connection naming any other host, or none, is dropped and its source banned."
  type        = list(string)
  default     = []
  sensitive   = true
}
