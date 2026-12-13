#!/usr/bin/env bash
# Runs against an isolated disposable lab. Never uses stock-cloud-local's data.
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
export LAB_PROJECT="stock-cloud-check-$$"
export LAB_PORT=${TEST_LAB_PORT:-18081}
export LAB_WAIT_SECONDS=45
state="$root/.local/$LAB_PROJECT"
lab() { bash "$root/scripts/lab.sh" "$@"; }
temp=$(mktemp -d)
cleanup() {
  result=$?
  trap - EXIT
  if ((result != 0)); then lab status || true; fi
  if [[ -f $state/schema-sha ]]; then lab destroy --yes || true; fi
  rm -rf -- "$temp"
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
lab build
good=$(cat "$state/candidate")
# Named base also works with BuildKit, which cannot resolve legacy image-ID FROMs.
base_tag="stock-cloud-test-base:$LAB_PROJECT"
docker tag "$good" "$base_tag"
lab deploy "$good"
lab smoke
url="http://127.0.0.1:$LAB_PORT"
created=$(curl --noproxy '*' -fsS --max-time 10 "$url/products" -H 'Content-Type: application/json' -d '{"name":"Persistence check","stock":7}')
id=$(jq -er .id <<< "$created")
assert_data() {
  curl --noproxy '*' -fsS --max-time 10 "$url/products" | jq -e --argjson id "$id" 'any(.[]; .id == $id and .stock == 7)' >/dev/null
}
# A second compatible image, built locally without publishing a failing image.
printf 'FROM %s\nLABEL lab.release="B"\n' "$base_tag" > "$temp/Dockerfile"
docker build --iidfile "$temp/b.id" "$temp"
second=$(cat "$temp/b.id")
lab deploy "$second"
assert_data
echo 'PASS data survives release B'
lab rollback
[[ $(cat "$state/current") == "$good" ]]
assert_data
echo 'PASS manual rollback restores release A and preserves data'
lab down
lab deploy "$good"
assert_data
echo 'PASS data survives down and redeploy'

before=$(docker ps -q --filter "label=com.docker.compose.project=$LAB_PROJECT" --filter label=com.docker.compose.service=api)
if lab deploy "stock-cloud-missing:$LAB_PROJECT"; then echo 'FAIL missing image accepted'; exit 1; fi
after=$(docker ps -q --filter "label=com.docker.compose.project=$LAB_PROJECT" --filter label=com.docker.compose.service=api)
[[ -n $before && $before == "$after" ]]
lab smoke
echo 'PASS nonexistent image leaves running API untouched'

{
  printf 'FROM %s\n' "$base_tag"
  cat <<'DOCKER'
CMD ["node", "-e", "require('http').createServer((q,s)=>{s.statusCode=503;s.end('lab failure')}).listen(3000,'0.0.0.0')"]
DOCKER
} > "$temp/Dockerfile"
docker build --iidfile "$temp/bad.id" "$temp"
if lab deploy "$(cat "$temp/bad.id")"; then echo 'FAIL unhealthy image accepted'; exit 1; fi
[[ $(cat "$state/current") == "$good" ]]
# The healthy container may be recreated during rollback; inspect by project label.
container=$(docker ps -q --filter "label=com.docker.compose.project=$LAB_PROJECT" --filter label=com.docker.compose.service=api)
actual=$(docker inspect --format '{{.Image}}' "$container")
[[ $actual == "$good" ]]
lab smoke
assert_data
echo 'PASS unhealthy release fails and automatically restores the healthy image'
echo 'PASS all local deployment scenarios'
