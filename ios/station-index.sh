#!/usr/bin/env bash
# Regenerates ios/App/Stations.json for every rail station (metro, Ankaray,
# Başkentray):
#   - its coordinates (EGO),
#   - the stop codes within 300 m (EGO) — bus stops and other platforms; rail
#     station names never match bus stop names, so this is how the trip planner
#     links buses and trains,
#   - its entrances with names where mapped ("Meşrutiyet çıkışı"), from
#     OpenStreetMap (railway=subway_entrance / train_station_entrance, © OSM
#     contributors, ODbL), each attached to the nearest station within 350 m.
# Rerun when EGO opens a station or OSM gains entrances.
#
# Usage: bash ios/station-index.sh
set -euo pipefail
cd "$(dirname "$0")"

UA="EGO Cepte/8 CFNetwork/1568.300.101 Darwin/24.0.0"
API="https://egocptsrvand.ego.gov.tr/hibrit/action.asp"
OVERPASS="https://overpass-api.de/api/interpreter"
RADIUS=300
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
get() { curl -ks --max-time 15 -A "$UA" "$API?$1"; }

lines=$(get "FNC=HatAra&QUERY=" | jq -r '.table[] | select(.tur | test("METRO|ANKARAY|BANL")) | .kod')
stations=$(for line in $lines; do get "FNC=DuraklardanGecisSaatleri&HAT=$line" | jq -r '.table[].kod'; done | sort -u)

for station in $stations; do
  read -r lat lng < <(get "FNC=Durak&KOD=$station" | jq -r '.table[0] | "\(.lat // "") \(.lng // "")"')
  [[ -n "$lat" && -n "$lng" ]] || { echo "  · no coordinates for $station" >&2; continue; }
  get "FNC=YakinDuraklar&MSF=$RADIUS&LAT=$lat&LNG=$lng" \
    | jq -c --arg s "$station" --argjson lat "$lat" --argjson lng "$lng" \
        '{code: $s, lat: $lat, lng: $lng, neighbours: [.table[].kod | select(. != $s)]}'
done > "$WORK/stations.jsonl"

# Overpass is shared and often busy: back off and retry.
query='[out:json][timeout:90];(node["railway"="subway_entrance"](39.70,32.40,40.15,33.10);node["railway"="train_station_entrance"](39.70,32.40,40.15,33.10););out body;'
for wait in 0 20 60 120; do
  sleep "$wait"
  curl -s --max-time 120 -A "egomac-ios station-index (github.com/byigitt/egomac)" \
    "$OVERPASS" --data-urlencode "data=$query" > "$WORK/entrances.json" || true
  jq -e '.elements' "$WORK/entrances.json" >/dev/null 2>&1 && break
done
jq -e '.elements' "$WORK/entrances.json" >/dev/null || { echo "✗ Overpass unavailable, try later" >&2; exit 1; }

python3 - "$WORK/stations.jsonl" "$WORK/entrances.json" App/Stations.json <<'PY'
import json, math, sys
stations_path, entrances_path, out_path = sys.argv[1:]
stations = {s["code"]: {"lat": s["lat"], "lng": s["lng"], "neighbours": s["neighbours"], "entrances": []}
            for s in map(json.loads, open(stations_path))}

def metres(a_lat, a_lng, b_lat, b_lng):
    x = math.radians(b_lng - a_lng) * math.cos(math.radians((a_lat + b_lat) / 2))
    return math.hypot(x, math.radians(b_lat - a_lat)) * 6_371_000

for node in json.load(open(entrances_path))["elements"]:
    code, station = min(stations.items(), key=lambda kv: metres(node["lat"], node["lon"], kv[1]["lat"], kv[1]["lng"]))
    if metres(node["lat"], node["lon"], station["lat"], station["lng"]) <= 350:
        tags = node.get("tags", {})
        station["entrances"].append({"name": tags.get("name") or tags.get("ref"), "lat": node["lat"], "lng": node["lon"]})

json.dump(dict(sorted(stations.items())), open(out_path, "w"), ensure_ascii=False, separators=(",", ":"))
named = sum(1 for s in stations.values() for e in s["entrances"] if e["name"])
total = sum(len(s["entrances"]) for s in stations.values())
print(f"✓ {len(stations)} stations, {total} entrances ({named} named) → {out_path}")
PY
