locals {
  images = {
    haproxy          = "docker.io/library/haproxy:3.4.9-alpine"
    crowdsec         = "docker.io/crowdsecurity/crowdsec:v1.8.3"
    blocklist_mirror = "docker.io/crowdsecurity/blocklist-mirror:v0.0.6"
    spoa_bouncer     = "docker.io/crowdsecurity/spoa-bouncer:v0.4.1"
    lego             = "docker.io/goacme/lego:v5.10.3"
    node_exporter    = "docker.io/prom/node-exporter:v1.13.1"
    alloy            = "docker.io/grafana/alloy:v1.23.0"
    mc_router        = "docker.io/itzg/mc-router:1.58.0"
  }
}
