terraform {
  required_providers {
    butane = {
      source = "poseidon/butane"
    }
    tls = {
      source = "hashicorp/tls"
    }
    random = {
      source = "hashicorp/random"
    }
  }
}

locals {
  ip = split("/", var.address)[0]

  public_ports   = { https = 8443, minecraft = 25565 }
  metrics_ports  = [9100, 8405, 6060]
  blocklist_port = 41412

  files = [
    { path = "/etc/edge/haproxy/haproxy.cfg", mode = "0644", contents = templatefile("${path.module}/files/haproxy.cfg.tftpl", { services = var.public_services }) },
    { path = "/etc/edge/haproxy/crowdsec.cfg", mode = "0644", contents = file("${path.module}/files/haproxy-spoe-crowdsec.cfg") },
    { path = "/etc/edge/haproxy-certificate.sh", mode = "0644", contents = file("${path.module}/files/haproxy-certificate.sh") },
    { path = "/etc/edge/crowdsec/acquis.d/appsec.yaml", mode = "0644", contents = file("${path.module}/files/crowdsec-acquis-appsec.yaml") },
    { path = "/etc/edge/crowdsec/acquis.d/mc-router.yaml", mode = "0600", contents = templatefile("${path.module}/files/crowdsec-acquis-mc-router.yaml.tftpl", { token = random_password.mc_router_webhook.result }) },
    { path = "/etc/edge/crowdsec/parsers/edge-mc-router.yaml", mode = "0644", contents = file("${path.module}/files/crowdsec-parser-mc-router.yaml") },
    { path = "/etc/edge/crowdsec/scenarios/edge-unknown-minecraft-host.yaml", mode = "0644", contents = file("${path.module}/files/crowdsec-scenario-unknown-minecraft-host.yaml") },
    { path = "/etc/edge/mc-router.env", mode = "0600", contents = "WEBHOOK_HEADERS=X-Webhook-Token=${random_password.mc_router_webhook.result}\n" },
    { path = "/etc/edge/crowdsec/simulation.yaml", mode = "0644", contents = file("${path.module}/files/crowdsec-simulation.yaml") },
    { path = "/etc/edge/crowdsec/spoa-bouncer.yaml", mode = "0600", contents = templatefile("${path.module}/files/crowdsec-spoa-bouncer.yaml.tftpl", { lapi_key = random_password.spoa_key.result }) },
    { path = "/etc/edge/crowdsec/acquis.d/haproxy.yaml", mode = "0644", contents = file("${path.module}/files/crowdsec-acquis-haproxy.yaml") },
    { path = "/etc/edge/crowdsec/config.yaml.local", mode = "0644", contents = file("${path.module}/files/crowdsec-config.yaml.local") },
    { path = "/etc/edge/crowdsec/profiles.yaml", mode = "0644", contents = file("${path.module}/files/crowdsec-profiles.yaml") },
    { path = "/etc/edge/crowdsec/parsers/edge-haproxy-sni.yaml", mode = "0644", contents = file("${path.module}/files/crowdsec-parser-haproxy-sni.yaml") },
    { path = "/etc/edge/crowdsec/scenarios/edge-unknown-sni.yaml", mode = "0644", contents = file("${path.module}/files/crowdsec-scenario-unknown-sni.yaml") },
    # The key's fingerprint is in the bouncer name: the container never re-keys an existing
    # bouncer, and CrowdSec's database outlives reprovisions.
    { path = "/etc/edge/crowdsec/crowdsec.env", mode = "0600", contents = "BOUNCER_KEY_mirror_${substr(sha256(random_password.mirror_key.result), 0, 8)}=${random_password.mirror_key.result}\nBOUNCER_KEY_spoa_${substr(sha256(random_password.spoa_key.result), 0, 8)}=${random_password.spoa_key.result}\nCOLLECTIONS=crowdsecurity/haproxy crowdsecurity/appsec-virtual-patching crowdsecurity/appsec-generic-rules\nCUSTOM_HOSTNAME=${var.hostname}\nLOCAL_API_URL=http://127.0.0.1:8080\n" },
    { path = "/etc/edge/crowdsec/blocklist-mirror.yaml", mode = "0600", contents = templatefile("${path.module}/files/blocklist-mirror.yaml.tftpl", {
      lapi_key    = random_password.mirror_key.result
      trusted_ips = [var.gateway]
    }) },
    { path = "/etc/edge/lego.env", mode = "0600", contents = join("", [for k, v in {
      AWS_ACCESS_KEY_ID     = var.acme.access_key_id
      AWS_SECRET_ACCESS_KEY = var.acme.secret_access_key
      AWS_HOSTED_ZONE_ID    = var.acme.hosted_zone_id
      AWS_REGION            = "us-east-1"
    } : "${k}=${v}\n"]) },
    { path = "/etc/edge/certificate-metric.sh", mode = "0644", contents = file("${path.module}/files/certificate-metric.sh") },
    { path = "/etc/edge/alloy/config.alloy", mode = "0644", contents = templatefile("${path.module}/files/config.alloy.tftpl", {
      relay_url = var.log_relay_url
    }) },
  ]

  crowdsec_mounts = {
    "acquis.d/haproxy.yaml"                      = "acquis.d/haproxy.yaml"
    "acquis.d/appsec.yaml"                       = "acquis.d/appsec.yaml"
    "acquis.d/mc-router.yaml"                    = "acquis.d/mc-router.yaml"
    "parsers/edge-mc-router.yaml"                = "parsers/s01-parse/edge-mc-router.yaml"
    "scenarios/edge-unknown-minecraft-host.yaml" = "scenarios/edge-unknown-minecraft-host.yaml"
    "simulation.yaml"                            = "simulation.yaml"
    "config.yaml.local"                          = "config.yaml.local"
    "profiles.yaml"                              = "profiles.yaml"
    "parsers/edge-haproxy-sni.yaml"              = "parsers/s01-parse/edge-haproxy-sni.yaml"
    "scenarios/edge-unknown-sni.yaml"            = "scenarios/edge-unknown-sni.yaml"
  }

  containers = {
    haproxy = {
      description = "HAProxy (public entry point)"
      pre         = ["sh /etc/edge/haproxy-certificate.sh"]
      run_args    = "--read-only --cap-drop ALL --security-opt no-new-privileges -v /etc/edge/haproxy/haproxy.cfg:/usr/local/etc/haproxy/haproxy.cfg:ro -v /etc/edge/haproxy/crowdsec.cfg:/usr/local/etc/haproxy/crowdsec.cfg:ro -v /var/lib/edge-haproxy:/certs:ro"
      image       = local.images.haproxy
      command     = ""
    }
    crowdsec = {
      description = "CrowdSec engine and local API"
      pre         = ["mkdir -p /var/lib/crowdsec/data /var/lib/crowdsec/config"]
      run_args    = "--cap-drop ALL --security-opt no-new-privileges --env-file /etc/edge/crowdsec/crowdsec.env -v /var/lib/crowdsec/data:/var/lib/crowdsec/data -v /var/lib/crowdsec/config:/etc/crowdsec${join("", [for src, dst in local.crowdsec_mounts : " -v /etc/edge/crowdsec/${src}:/etc/crowdsec/${dst}:ro"])}"
      image       = local.images.crowdsec
      command     = ""
    }
    crowdsec-spoa = {
      description = "CrowdSec bouncer and AppSec relay for HAProxy (SPOA)"
      pre         = []
      run_args    = "--read-only --cap-drop ALL --security-opt no-new-privileges -v /etc/edge/crowdsec/spoa-bouncer.yaml:/etc/crowdsec/bouncers/crowdsec-spoa-bouncer.yaml:ro"
      image       = local.images.spoa_bouncer
      command     = ""
    }
    mc-router = {
      description = "mc-router (public Minecraft entry point)"
      pre         = []
      run_args    = "--read-only --cap-drop ALL --security-opt no-new-privileges --env-file /etc/edge/mc-router.env"
      image       = local.images.mc_router
      command     = "--port=${local.public_ports.minecraft} --mapping=${join(",", [for host, backend in var.minecraft_routes : "${host}=${backend}"])} --use-proxy-protocol --connection-rate-limit=5 --record-logins --webhook-url=http://127.0.0.1:4243/mc-router --webhook-events=connect"
    }
    crowdsec-mirror = {
      description = "CrowdSec blocklist mirror (pulled by the router)"
      pre         = []
      run_args    = "--read-only --cap-drop ALL --security-opt no-new-privileges -v /etc/edge/crowdsec/blocklist-mirror.yaml:/etc/crowdsec/bouncers/crowdsec-blocklist-mirror.yaml:ro"
      image       = local.images.blocklist_mirror
      command     = ""
    }
    node-exporter = {
      description = "Prometheus node exporter"
      pre         = []
      run_args    = "--read-only --pid host -v /:/host:ro,rslave"
      image       = local.images.node_exporter
      command     = "--path.rootfs=/host --web.listen-address=:9100 --collector.textfile.directory=/host/var/lib/node-exporter"
    }
    alloy = {
      description = "Grafana Alloy (journal to the cluster's DMZ log relay)"
      pre         = ["mkdir -p /var/lib/alloy"]
      run_args    = "--read-only --cap-drop ALL --security-opt no-new-privileges -v /var/log/journal:/var/log/journal:ro -v /etc/machine-id:/etc/machine-id:ro -v /var/lib/alloy:/var/lib/alloy -v /etc/edge/alloy/config.alloy:/etc/alloy/config.alloy:ro"
      image       = local.images.alloy
      command     = "run --server.http.listen-addr=127.0.0.1:12345 --storage.path=/var/lib/alloy --disable-reporting /etc/alloy/config.alloy"
    }
  }
}

resource "random_password" "mirror_key" {
  length  = 48
  special = false
}

resource "random_password" "mc_router_webhook" {
  length  = 48
  special = false
}

resource "random_password" "spoa_key" {
  length  = 48
  special = false
}

data "tls_public_key" "admin" {
  private_key_openssh = var.ssh_private_key
}

resource "tls_private_key" "host" {
  algorithm = "ED25519"
}

data "butane_config" "edge" {
  strict = true
  content = templatefile("${path.module}/butane.yaml.tftpl", {
    hostname            = var.hostname
    timezone            = var.timezone
    gateway             = var.gateway
    ssh_authorized_keys = [data.tls_public_key.admin.public_key_openssh]
    host_key_private    = tls_private_key.host.private_key_openssh
    host_key_public     = tls_private_key.host.public_key_openssh
    reboot_window       = var.reboot_window
    network = templatefile("${path.module}/files/dmz.network.tftpl", {
      address = var.address
      gateway = var.gateway
    })
    sshd_config = file("${path.module}/files/sshd_config")
    firewall = templatefile("${path.module}/files/edge.nft.tftpl", {
      admin_sources   = var.admin_sources
      public_ports    = local.public_ports
      metrics_sources = var.metrics_sources
      metrics_ports   = local.metrics_ports
      router_ip       = var.gateway
      blocklist_port  = local.blocklist_port
    })
    files        = local.files
    containers   = local.containers
    lego_image   = local.images.lego
    acme_domains = var.acme.domains
  })
}

resource "terraform_data" "reprovision" {
  count = var.provisioned ? 1 : 0

  triggers_replace = sha256(data.butane_config.edge.rendered)

  connection {
    type        = "ssh"
    host        = local.ip
    user        = "core"
    private_key = var.ssh_private_key
    host_key    = tls_private_key.host.public_key_openssh
  }

  provisioner "file" {
    content     = data.butane_config.edge.rendered
    destination = "/home/core/config.ign"
  }

  provisioner "remote-exec" {
    inline = [
      join(" ", concat(
        ["sudo flatcar-reset --ignition-file /home/core/config.ign --keep-machine-id"],
        length(var.keep_paths) > 0 ? concat(["--keep-paths"], [for p in var.keep_paths : "'${p}'"]) : [],
      )),
      # Scheduled rather than immediate so the SSH session closes cleanly and the provisioner succeeds.
      "sudo systemd-run --on-active=5 systemctl reboot",
    ]
  }
}
