#!/bin/sh
set -eu
dir=/var/lib/node-exporter
mkdir -p "$dir"
tmp="$dir/certificates.prom.tmp"
: > "$tmp"
for crt in /var/lib/lego/certificates/*.crt; do
  case "$crt" in *.issuer.crt) continue ;; esac
  [ -e "$crt" ] || continue
  domain=$(basename "$crt" .crt | sed 's/^_\./*./')
  not_after=$(openssl x509 -noout -enddate -in "$crt" | cut -d= -f2)
  echo "edge_certificate_not_after_seconds{domain=\"$domain\"} $(date -d "$not_after" +%s)" >> "$tmp"
done
mv "$tmp" "$dir/certificates.prom"
