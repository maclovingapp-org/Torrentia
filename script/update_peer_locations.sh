#!/usr/bin/env bash
# Refreshes Resources/PeerCountries.bin from this month's DB-IP Lite Country release (CC BY 4.0)
# and Natural Earth country label points (public domain). Run monthly-ish; commit the result.
#
#   script/update_peer_locations.sh [YYYY-MM]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MONTH="${1:-$(date +%Y-%m)}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
curl -fsSL -o "$WORK/dbip.csv.gz" "https://download.db-ip.com/free/dbip-country-lite-$MONTH.csv.gz"
curl -fsSL -o "$WORK/countries.geojson" \
  "https://raw.githubusercontent.com/nvkelso/natural-earth-vector/master/geojson/ne_50m_admin_0_countries.geojson"
python3 -I "$ROOT/script/tools/pack_peer_countries.py" "$WORK/dbip.csv.gz" "$WORK/countries.geojson" \
  "$ROOT/Resources/PeerCountries.bin" "$MONTH"
echo "Updated Resources/PeerCountries.bin for $MONTH. Update the DB-IP row in THIRD_PARTY_NOTICES.md too."
