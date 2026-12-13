#!/usr/bin/env bash
set -euo pipefail
url=${1:-http://127.0.0.1:18080}
for endpoint in health ready products; do
  response=$(curl --noproxy '*' -fsS --max-time 10 "$url/$endpoint")
  case $endpoint in
    health) jq -e '.status == "ok"' <<< "$response" >/dev/null ;;
    ready) jq -e '.status == "ready" and .database == "connected"' <<< "$response" >/dev/null ;;
    products) jq -e 'type == "array"' <<< "$response" >/dev/null ;;
  esac
  printf 'PASS /%s\n' "$endpoint"
done
