terraform {
  required_providers {
    butane = {
      source = "poseidon/butane"
    }
    tls = {
      source = "hashicorp/tls"
    }
  }
}

locals {
  ip = split("/", var.address)[0]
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
      admin_sources = var.admin_sources
    })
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
