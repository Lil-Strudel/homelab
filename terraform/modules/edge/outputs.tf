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

output "public_port" {
  value = local.public_port
}

output "blocklist_url" {
  value = "http://${local.ip}:${local.blocklist_port}/security/blocklist"
}
