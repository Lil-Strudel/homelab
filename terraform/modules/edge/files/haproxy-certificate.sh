set -eu
set -- /var/lib/lego/certificates/*.pem
src=$1
dir=/var/lib/edge-haproxy
mkdir -p "$dir"
[ -f "$src" ] || exit 0
if ! cmp -s "$src" "$dir/wildcard.pem"; then
    install -o 99 -g 99 -m 0400 "$src" "$dir/wildcard.pem.tmp"
    mv "$dir/wildcard.pem.tmp" "$dir/wildcard.pem"
    [ "${1:-}" = restart ] && systemctl restart haproxy.service
fi
exit 0
