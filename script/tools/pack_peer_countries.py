#!/usr/bin/env python3
"""Packs DB-IP Lite Country (CSV, CC BY 4.0) and Natural Earth country label points (public domain)
into Torrentia's compact PeerCountries.bin.

Usage: pack_peer_countries.py <dbip-country-lite-YYYY-MM.csv.gz> <ne_50m_admin_0_countries.geojson> <out.bin> [YYYY-MM]

Format (little-endian):
  "TGEO" u8 version=1, 3 bytes reserved, u32 data date (YYYYMMDD)
  u16 countryCount, then per country: 2 ASCII bytes code, i16 lat*100, i16 lon*100
  u32 v4Count, v4Count x u32 range starts, v4Count x u16 country index
  u32 v6Count, v6Count x u64 range starts (top 64 bits), v6Count x u16 country index
Index 0xFFFF means "no country" (reserved, private or unknown space). Ranges are sorted and
adjacent ranges with the same country are merged; a lookup takes the last start <= address.
"""
import csv, gzip, ipaddress, json, re, struct, sys

src, geo, out = sys.argv[1:4]
month = re.search(r'(\d{4})-(\d{2})', sys.argv[4] if len(sys.argv) > 4 else src)
date = int(month.group(1) + month.group(2) + "01") if month else 0

# Country label points from Natural Earth.
points = {}
for f in json.load(open(geo))['features']:
    p = f['properties']
    code = p.get('ISO_A2') if p.get('ISO_A2') not in (None, '-99') else p.get('ISO_A2_EH')
    if not code or code == '-99' or len(code) != 2:
        continue
    lat, lon = p.get('LABEL_Y'), p.get('LABEL_X')
    if lat is None or lon is None:
        continue
    points.setdefault(code.upper(), (float(lat), float(lon)))

# Places Natural Earth's 1:50m countries file folds into a neighbour or leaves out.
EXTRA = {'TW': (23.7, 121.0), 'GF': (4.0, -53.0), 'RE': (-21.1, 55.5), 'GP': (16.25, -61.55), 'MQ': (14.65, -61.0),
         'YT': (-12.8, 45.15), 'GI': (36.14, -5.35), 'CX': (-10.49, 105.62), 'CC': (-12.17, 96.83), 'BQ': (12.18, -68.25),
         'SJ': (78.2, 15.6), 'TK': (-9.2, -171.8), 'UM': (19.3, 166.6), 'BV': (-54.4, 3.4)}
for code, point in EXTRA.items():
    points.setdefault(code, point)

codes, index = [], {}
def country(code):
    code = code.upper()
    if code == 'ZZ' or code not in points:
        return 0xFFFF
    if code not in index:
        index[code] = len(codes); codes.append(code)
    return index[code]

v4, v6 = [], []
missing = set()
with gzip.open(src, 'rt') as fh:
    for start, end, code in csv.reader(fh):
        ip = ipaddress.ip_address(start)
        c = country(code)
        if c == 0xFFFF and code.upper() != 'ZZ':
            missing.add(code)
        if ip.version == 4:
            v4.append((int(ip), c))
        else:
            v6.append((int(ip) >> 64, c))

def merge(rows):
    rows.sort()
    out = []
    for start, c in rows:
        if out and out[-1][0] == start:
            out[-1] = (start, c)          # later row for the same /64 wins
        elif out and out[-1][1] == c:
            continue
        else:
            out.append((start, c))
    return out

v4, v6 = merge(v4), merge(v6)
with open(out, 'wb') as fh:
    fh.write(b'TGEO' + struct.pack('<B3xI', 1, date))
    fh.write(struct.pack('<H', len(codes)))
    for code in codes:
        lat, lon = points[code]
        fh.write(code.encode('ascii') + struct.pack('<hh', round(lat * 100), round(lon * 100)))
    fh.write(struct.pack('<I', len(v4)))
    fh.write(b''.join(struct.pack('<I', s) for s, _ in v4))
    fh.write(b''.join(struct.pack('<H', c) for _, c in v4))
    fh.write(struct.pack('<I', len(v6)))
    fh.write(b''.join(struct.pack('<Q', s) for s, _ in v6))
    fh.write(b''.join(struct.pack('<H', c) for _, c in v6))
print(f"countries {len(codes)}, v4 ranges {len(v4)}, v6 ranges {len(v6)}, date {date}")
if missing:
    print("no label point (left unplaced):", " ".join(sorted(missing)))
