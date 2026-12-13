#!/usr/bin/env bash
# All runtime files and Docker resources belong to one named local lab.
set -euo pipefail
umask 077
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
project=${LAB_PROJECT:-stock-cloud-local}
[[ $project =~ ^stock-cloud-[a-z0-9][a-z0-9-]*$ ]] || { echo 'LAB_PROJECT must start with stock-cloud- and use lowercase letters/digits/hyphens.' >&2; exit 2; }
export LAB_STATE="$root/.local/$project"
mkdir -p "$LAB_STATE"
# Serialize builds, deployments, rollback, and cleanup for this lab.
exec 9>"$LAB_STATE/operation.lock"
flock -n 9 || { echo 'Another lab operation is running.' >&2; exit 2; }
export LAB_PORT=${LAB_PORT:-18080}
[[ $LAB_PORT =~ ^[0-9]{4,5}$ ]] && ((10#$LAB_PORT >= 1024 && 10#$LAB_PORT <= 65535)) || { echo 'LAB_PORT must be between 1024 and 65535.' >&2; exit 2; }
source_dir=${STOCK_API_SOURCE:-"$root/../stock-api"}
timeout=${LAB_WAIT_SECONDS:-90}
[[ $timeout =~ ^[1-9][0-9]*$ ]] || { echo 'LAB_WAIT_SECONDS must be a positive integer.' >&2; exit 2; }
export STOCK_API_IMAGE=stock-cloud-api:unbuilt
[[ ! -f $LAB_STATE/current ]] || STOCK_API_IMAGE=$(cat "$LAB_STATE/current")
temporary=''
transaction=false
old=''

compose() {
  docker compose --project-name "$project" --file "$root/local/compose.yaml" "$@"
}
write_state() {
  printf '%s\n' "$2" > "$LAB_STATE/$1.tmp"
  mv "$LAB_STATE/$1.tmp" "$LAB_STATE/$1"
}
check_proxy() {
  local attempt
  for attempt in $(seq 1 15); do
    if curl --noproxy '*' -fsS --max-time 4 "http://127.0.0.1:$LAB_PORT/ready" >/dev/null 2>&1; then return 0; fi
    sleep 1
  done
  return 1
}
restore() {
  if [[ -n $old ]]; then
    export STOCK_API_IMAGE=$old
    if compose up -d --no-deps --wait --wait-timeout "$timeout" api && check_proxy; then
      echo 'ROLLBACK OK: previous application image restored.' >&2
      return 0
    fi
    echo 'ROLLBACK FAILED: inspect lab status/logs; current records the last successful deployment.' >&2
    return 1
  fi
  compose rm --stop --force api || true
  echo 'First deployment failed; removed the unhealthy API. Database is preserved.' >&2
}
cleanup() {
  local result=$?
  trap - EXIT INT TERM
  if [[ $transaction == true ]]; then
    echo 'Deployment interrupted or failed; restoring the previous image.' >&2
    restore || true
    result=1
  fi
  [[ -z $temporary ]] || rm -rf -- "$temporary"
  exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

init_lab() {
  local sha
  sha=$(git -C "$source_dir" rev-parse HEAD)
  if [[ ! -f $LAB_STATE/db.env ]]; then
    # Refuse to invent a password for a volume whose original credentials were lost.
    if docker volume inspect "${project}_data" >/dev/null 2>&1; then
      echo 'Existing database volume but missing db.env. Restore the original credentials first.' >&2
      return 1
    fi
    { printf 'POSTGRES_USER=stockuser\nPOSTGRES_DB=stockdb\nPOSTGRES_PASSWORD='; openssl rand -hex 32; } > "$LAB_STATE/db.env.tmp"
    mv "$LAB_STATE/db.env.tmp" "$LAB_STATE/db.env"
  fi
  if [[ ! -f $LAB_STATE/schema-sha ]]; then
    mkdir -p "$LAB_STATE/init"
    git -C "$source_dir" show "$sha:db/init/001-create-products.sql" > "$LAB_STATE/init/001-create-products.sql"
    chmod 755 "$LAB_STATE/init"
    chmod 644 "$LAB_STATE/init/001-create-products.sql"
    write_state schema-sha "$sha"
  fi
  echo "Lab initialized: $project (schema $(cat "$LAB_STATE/schema-sha"))"
}
require_init() {
  [[ -f $LAB_STATE/db.env && -f $LAB_STATE/schema-sha ]] || { echo 'Run scripts/lab.sh init first.' >&2; exit 2; }
}
deploy() {
  local requested=$1 candidate container actual
  require_init
  # Resolve the immutable local image ID before changing any running service.
  candidate=$(docker image inspect --format '{{.Id}}' "$requested") || return 1
  old=''
  [[ ! -f $LAB_STATE/current ]] || old=$(cat "$LAB_STATE/current")
  container=$(compose ps -a -q api)
  if [[ -n $container ]]; then
    actual=$(docker inspect --format '{{.Image}}' "$container")
    if [[ $actual != "$old" ]]; then
      echo 'API image differs from recorded state. Inspect logs, run down, then deploy the last successful image.' >&2
      return 1
    fi
  fi
  export STOCK_API_IMAGE=$candidate
  # Database/proxy failures leave the existing API container untouched.
  compose up -d --wait --wait-timeout "$timeout" db proxy
  transaction=true
  if compose up -d --no-deps --wait --wait-timeout "$timeout" api && check_proxy; then
    if [[ -n $old && $old != "$candidate" ]]; then write_state previous "$old"; fi
    write_state current "$candidate"
    transaction=false
    printf '%s\t%s\t%s\n' "$(date -u +%FT%TZ)" success "$candidate" >> "$LAB_STATE/deployments.tsv"
    echo "DEPLOY OK: $candidate -> http://127.0.0.1:$LAB_PORT"
  else
    echo 'Readiness failed; restoring the previous application.' >&2
    compose logs --tail 20 api >&2 || true
    restore || true
    transaction=false
    printf '%s\t%s\t%s\n' "$(date -u +%FT%TZ)" failed "$candidate" >> "$LAB_STATE/deployments.tsv"
    return 1
  fi
}

case ${1:-help} in
  init) init_lab ;;
  build)
    init_lab
    sha=$(git -C "$source_dir" rev-parse HEAD)
    temporary=$(mktemp -d)
    # Source files must remain readable by the non-root user in the image.
    # The stricter process umask still protects runtime credentials/state.
    git -C "$source_dir" archive "$sha" | (umask 022; tar -x -C "$temporary")
    docker build --label "org.opencontainers.image.revision=$sha" -t "stock-cloud-api:$sha" "$temporary"
    write_state candidate "$(docker image inspect --format '{{.Id}}' "stock-cloud-api:$sha")"
    echo "Built committed source $sha. Uncommitted changes are excluded."
    ;;
  deploy)
    image=${2:-}
    if [[ -z $image ]]; then
      [[ -f $LAB_STATE/candidate ]] || { echo 'Run build first, or supply a local image reference.' >&2; exit 2; }
      image=$(cat "$LAB_STATE/candidate")
    fi
    deploy "$image"
    ;;
  rollback)
    [[ -s $LAB_STATE/previous ]] || { echo 'No previous successful image recorded.' >&2; exit 2; }
    deploy "$(cat "$LAB_STATE/previous")"
    ;;
  smoke) require_init; bash "$root/scripts/smoke-local.sh" "http://127.0.0.1:$LAB_PORT" ;;
  status) require_init; compose ps; if [[ -f $LAB_STATE/current ]]; then printf 'Current image: '; cat "$LAB_STATE/current"; fi ;;
  logs) require_init; compose logs --tail 80 ;;
  down) require_init; compose down; echo 'Lab stopped. Database volume and deployment state retained.' ;;
  destroy)
    [[ ${2:-} == --yes ]] || { echo 'Deletes this lab database. Usage: scripts/lab.sh destroy --yes' >&2; exit 2; }
    require_init
    compose down --volumes
    # Keep the locked directory/inode; remove only known runtime files.
    rm -f -- "$LAB_STATE"/{current,previous,candidate,db.env,schema-sha,deployments.tsv} "$LAB_STATE/init/001-create-products.sql"
    echo "Destroyed $project containers, networks, database and local credentials. Build images retained."
    ;;
  help|--help|-h)
    cat <<'HELP'
Usage: bash scripts/lab.sh init|build|deploy [IMAGE]|rollback|smoke|status|logs|down|destroy --yes
Defaults: sibling ../stock-api, project stock-cloud-local, localhost:18080.
Overrides: STOCK_API_SOURCE, LAB_PROJECT (stock-cloud-*), LAB_PORT, LAB_WAIT_SECONDS.
Build uses committed source only. Deploy uses local images; docker pull GHCR images explicitly first.
down preserves data. destroy --yes deletes only this lab's data. No AWS/Azure credentials required.
HELP
    ;;
  *) echo 'Unknown command. Use --help.' >&2; exit 2 ;;
esac
