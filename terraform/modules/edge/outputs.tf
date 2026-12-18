output "ignition" {
  description = "Rendered Ignition config, for the first install with flatcar-install -i"
  value       = data.butane_config.edge.rendered
  sensitive   = true
}

output "host_key" {
  description = "The host's SSH public key, for known_hosts"
  value       = tls_private_key.host.public_key_openssh
}

output "ip" {
  value = local.ip
}

output "metrics_ports" {
  value = local.metrics_ports
}

output "public_ports" {
  value = local.public_ports
}

output "blocklist_url" {
  value = "http://${local.ip}:${local.blocklist_port}/security/blocklist"
}

output "egress_https_hosts" {
  description = "Hostnames the edge reaches on TCP 443: CrowdSec's central API, hub and version check, Flatcar updates, ACME and Route53, and Docker Hub for image pulls at reprovision"
  value = [
    "api.crowdsec.net",
    "cdn-hub.crowdsec.net",
    "hub-data.crowdsec.net",
    "version.crowdsec.net",
    "public.update.flatcar-linux.net",
    "update.release.flatcar-linux.net",
    "acme-v02.api.letsencrypt.org",
    "route53.amazonaws.com",
    "registry-1.docker.io",
    "auth.docker.io",
    "production.cloudfront.docker.com",
    "production.cloudflare.docker.com",
  ]
}
