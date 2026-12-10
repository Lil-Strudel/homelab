data "aws_route53_zone" "all" {
  for_each = local.zones

  provider = aws.dns
  name     = each.value
}

resource "aws_iam_user" "route53" {
  provider = aws.dns
  name     = "homelab-route53"
}

resource "aws_iam_user_policy" "route53" {
  provider = aws.dns
  name     = "homelab-route53-dns"
  user     = aws_iam_user.route53.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "route53:GetChange"
        Resource = "arn:aws:route53:::change/*"
      },
      {
        Effect = "Allow"
        Action = [
          "route53:ChangeResourceRecordSets",
          "route53:ListResourceRecordSets",
          "route53:ListTagsForResources",
        ]
        Resource = [
          for z in data.aws_route53_zone.all : "arn:aws:route53:::hostedzone/${z.zone_id}"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "route53:ListHostedZones",
          "route53:ListHostedZonesByName",
        ]
        Resource = "*"
      },
    ]
  })
}

resource "aws_iam_access_key" "route53" {
  provider = aws.dns
  user     = aws_iam_user.route53.name
}

output "route53_access_key_id" {
  description = "Access key ID for the Route53 user (cert-manager DNS-01). Copy into the SOPS secrets."
  value       = aws_iam_access_key.route53.id
  sensitive   = true
}

output "route53_secret_access_key" {
  description = "Secret access key for the Route53 user (cert-manager DNS-01). Copy into the SOPS secrets."
  value       = aws_iam_access_key.route53.secret
  sensitive   = true
}

data "aws_route53_zone" "public" {
  provider = aws.dns
  name     = local.public_zone
}

resource "aws_route53_record" "public_wildcard" {
  count = local.public_ingress_ip != "" ? 1 : 0

  provider = aws.dns
  zone_id  = data.aws_route53_zone.public.zone_id
  name     = "*.${local.public_zone}"
  type     = "CNAME"
  ttl      = 300
  # The ddns job matches names literally and Route53 returns a wildcard as `\052`, so the
  # wildcard follows the WAN address through vpn's record instead of being managed itself.
  records = [aws_route53_record.vpn.fqdn]
}

resource "aws_iam_user" "edge_acme" {
  provider = aws.dns
  name     = "homelab-edge-acme"
}

resource "aws_iam_user_policy" "edge_acme" {
  provider = aws.dns
  name     = "homelab-edge-acme-route53"
  user     = aws_iam_user.edge_acme.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "route53:GetChange"
        Resource = "arn:aws:route53:::change/*"
      },
      {
        Effect   = "Allow"
        Action   = "route53:ChangeResourceRecordSets"
        Resource = "arn:aws:route53:::hostedzone/${data.aws_route53_zone.public.zone_id}"
        Condition = {
          "ForAllValues:StringEquals" = {
            "route53:ChangeResourceRecordSetsNormalizedRecordNames" = ["_acme-challenge.${local.public_zone}"]
            "route53:ChangeResourceRecordSetsRecordTypes"           = ["TXT"]
            "route53:ChangeResourceRecordSetsActions"               = ["UPSERT", "DELETE"]
          }
        }
      },
      {
        Effect   = "Allow"
        Action   = "route53:ListResourceRecordSets"
        Resource = "arn:aws:route53:::hostedzone/${data.aws_route53_zone.public.zone_id}"
      },
    ]
  })
}

resource "aws_iam_access_key" "edge_acme" {
  provider = aws.dns
  user     = aws_iam_user.edge_acme.name
}

resource "aws_route53_record" "vpn" {
  provider = aws.dns
  zone_id  = data.aws_route53_zone.all[local.domain].zone_id
  name     = "vpn.${local.domain}"
  type     = "A"
  ttl      = 300
  records  = [data.sops_file.secrets.data["vpn_public_ip"]]

  lifecycle {
    # The ddns CronJob owns the address; Terraform only owns the record's existence.
    ignore_changes = [records]
  }
}

locals {
  # Records the in-cluster ddns CronJob keeps pointed at the current WAN address, as
  # fqdn => hosted zone. This list is the IAM blast radius: the credential can rewrite
  # exactly these names and nothing else. Adding one here also means adding a line to
  # the `ddns-records` ConfigMap under kubernetes/infrastructure/controllers/ddns/.
  ddns_records = {
    "vpn.${local.domain}" = local.domain
  }
}

resource "aws_iam_user" "ddns" {
  provider = aws.dns
  name     = "homelab-ddns"
}

resource "aws_iam_user_policy" "ddns" {
  provider = aws.dns
  name     = "homelab-ddns-route53"
  user     = aws_iam_user.ddns.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = "route53:ChangeResourceRecordSets"
        Resource = [
          for z in distinct(values(local.ddns_records)) :
          "arn:aws:route53:::hostedzone/${data.aws_route53_zone.all[z].zone_id}"
        ]
        Condition = {
          "ForAllValues:StringEquals" = {
            # Normalized names are lowercase and carry no trailing dot.
            "route53:ChangeResourceRecordSetsNormalizedRecordNames" = [
              for name in keys(local.ddns_records) : lower(name)
            ]
            "route53:ChangeResourceRecordSetsRecordTypes" = ["A"]
            "route53:ChangeResourceRecordSetsActions"     = ["UPSERT"]
          }
        }
      },
      {
        Effect = "Allow"
        Action = "route53:ListResourceRecordSets"
        Resource = [
          for z in distinct(values(local.ddns_records)) :
          "arn:aws:route53:::hostedzone/${data.aws_route53_zone.all[z].zone_id}"
        ]
      },
      {
        Effect   = "Allow"
        Action   = "route53:ListHostedZonesByName"
        Resource = "*"
      },
    ]
  })
}

resource "aws_iam_access_key" "ddns" {
  provider = aws.dns
  user     = aws_iam_user.ddns.name
}

output "ddns_access_key_id" {
  description = "Access key ID for the ddns user. Copy into the ddns-aws-credentials SOPS secret."
  value       = aws_iam_access_key.ddns.id
  sensitive   = true
}

output "ddns_secret_access_key" {
  description = "Secret access key for the ddns user. Copy into the ddns-aws-credentials SOPS secret."
  value       = aws_iam_access_key.ddns.secret
  sensitive   = true
}

locals {
  public_zone_policy = {
    caa = {
      name = local.public_zone
      type = "CAA"
      records = [
        "0 issue \"letsencrypt.org; validationmethods=dns-01\"",
        "0 issuewild \"letsencrypt.org; validationmethods=dns-01\"",
      ]
    }
    null-mx = { name = local.public_zone, type = "MX", records = ["0 ."] }
    spf     = { name = local.public_zone, type = "TXT", records = ["v=spf1 -all"] }
    dmarc   = { name = "_dmarc.${local.public_zone}", type = "TXT", records = ["v=DMARC1; p=reject; sp=reject; adkim=s; aspf=s"] }
    # Any record at www shadows the wildcard, leaving www with no address: a visitor who
    # guesses it never reaches the edge and gets banned for an unknown hostname.
    www-spf = { name = "www.${local.public_zone}", type = "TXT", records = ["v=spf1 -all"] }
  }
}

resource "aws_route53_record" "public_zone_policy" {
  for_each = local.public_zone_policy

  provider = aws.dns
  zone_id  = data.aws_route53_zone.public.zone_id
  name     = each.value.name
  type     = each.value.type
  ttl      = 3600
  records  = each.value.records
}

resource "aws_route53_record" "minecraft_srv" {
  for_each = local.public_ingress_ip != "" ? toset(local.minecraft.hostnames) : toset([])

  provider = aws.dns
  zone_id  = data.aws_route53_zone.public.zone_id
  name     = "_minecraft._tcp.${each.value}"
  type     = "SRV"
  ttl      = 3600
  # The client puts the SRV target in its handshake, so the target must be the published
  # name itself for mc-router to route it.
  records = ["0 0 ${local.minecraft.wan_port} ${each.value}."]
}
