#!/usr/bin/env bash
set -euo pipefail
umask 077
[[ $(id -u) == 0 ]] || { echo 'Run as root'; exit 1; }
tag=${1:-}
[[ $tag =~ ^[0-9a-f]{40}$ ]] || { echo 'Expected a full lowercase commit SHA'; exit 2; }
base=/opt/stock-cloud
[[ -f $base/bootstrap-complete ]] || { echo 'Bootstrap not complete'; exit 3; }
exec 9>"$base/deploy.lock"
flock -w 30 9 || { echo 'Another deployment is active'; exit 4; }
image="ghcr.io/reyhanhad/stock-api:$tag"
# Pull before touching the running application.
docker pull "$image"
if [[ ! -f $base/db.env ]]; then
  { echo POSTGRES_USER=stockuser; echo POSTGRES_DB=stockdb; printf 'POSTGRES_PASSWORD=%s\n' "$(openssl rand -hex 32)"; } > "$base/db.env.tmp"
  mv "$base/db.env.tmp" "$base/db.env"
fi
docker network inspect stock-cloud >/dev/null 2>&1 || docker network create stock-cloud >/dev/null
docker volume create stock-cloud-data >/dev/null
if ! docker container inspect stock-db >/dev/null 2>&1; then
  # Use schema from the same source commit; initialization only runs for an empty volume.
  rm -rf "$base/source"
  git init -q "$base/source"
  git -C "$base/source" fetch --depth 1 https://github.com/Reyhanhad/stock-api.git "$tag"
  git -C "$base/source" checkout --detach FETCH_HEAD
  test -f "$base/source/db/init/001-create-products.sql"
  docker run -d --name stock-db --restart unless-stopped \
    --network stock-cloud --network-alias db --env-file "$base/db.env" \
    -v stock-cloud-data:/var/lib/postgresql/data \
    -v "$base/source/db/init:/docker-entrypoint-initdb.d:ro" postgres:17-alpine >/dev/null
else
  docker start stock-db >/dev/null
fi
ready=false
for _ in $(seq 1 60); do
  if docker exec stock-db pg_isready -U stockuser -d stockdb >/dev/null 2>&1; then ready=true; break; fi
  sleep 2
done
[[ $ready == true ]] || { echo 'Database did not become ready'; exit 5; }
run_api() {
  docker run -d --name stock-api --restart unless-stopped --network stock-cloud \
    --env-file "$base/db.env" -e PORT=3000 -e DB_HOST=db -e DB_PORT=5432 \
    -p 127.0.0.1:3001:3000 "$1" >/dev/null
}
check_api() {
  for _ in $(seq 1 30); do
    if curl -fsS --max-time 3 http://127.0.0.1:8080/ready >/dev/null; then return 0; fi
    sleep 2
  done
  return 1
}
old=''
if docker container inspect stock-api >/dev/null 2>&1; then
  old=$(docker inspect --format '{{.Image}}' stock-api)
  docker rm -f stock-api >/dev/null
fi
if run_api "$image" && check_api; then
  printf '%s\n' "$tag" > "$base/current-sha"
  echo "Deployment successful: $tag"
  exit 0
fi
echo 'New deployment failed; attempting application rollback.' >&2
docker logs --tail 30 stock-api >&2 || true
docker rm -f stock-api >/dev/null 2>&1 || true
if [[ -n $old ]] && run_api "$old" && check_api; then
  echo 'Previous application image restored.' >&2
else
  echo 'No healthy previous image restored; investigate the host.' >&2
fi
exit 6
