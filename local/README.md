# Stock API: Local Infrastructure and Deployment Lab

This lab runs the actual Stock API from a separate Git checkout. It practices release
automation, private database networking, persistent storage, readiness checks and
application rollback before deploying to a cloud provider. It creates no cloud resources.

## Architecture

```mermaid
flowchart LR
    Git[Committed Stock API source] --> Build[Docker build]
    Build --> Image[Immutable local image ID]
    Image --> Deploy[Bash release controller]
    Deploy --> API
    Browser[localhost:18080] --> Nginx
    subgraph frontend[Frontend Docker network]
      Nginx[Nginx reverse proxy] --> API[Stock API]
    end
    subgraph database[Internal database network]
      API --> DB[PostgreSQL 17]
      DB --> Volume[Persistent named volume]
    end
    API --> Readiness[GET /ready]
    Readiness -->|failure| Rollback[Restore previous image]
    Rollback --> API
```

Only Nginx binds a host port, on `127.0.0.1:18080`. PostgreSQL has no published port
and joins an internal network. The API joins both networks. Docker manages service
DNS; Nginx refreshes the API address after a container replacement.

## Requirements and first run

Use a local Linux Docker Engine, Docker Compose supporting `up --wait`, Bash, Git,
curl, jq, OpenSSL, tar, and util-linux (`flock`). The Docker daemon must be accessible
to your user. A remote Docker daemon will not have the local bind-mounted files.
Internet access is needed for initial base-image/dependency downloads. This runs
as a separate Compose project from any existing Stock API setup.

Expected layout:

```text
projects/
  stock-api/          # application Git checkout
  stock-cloud-infra/  # this repository
```

From the infrastructure repository:

```bash
bash scripts/lab.sh build
bash scripts/lab.sh deploy
bash scripts/lab.sh smoke
bash scripts/lab.sh status
```

`build` archives the application's current Git commit and builds only that snapshot;
uncommitted changes are excluded. It generates a random database password locally
and copies the initialization SQL from the same commit on the first run. After that,
the database schema is preserved; schema changes need an explicit migration.

For another checkout, set `STOCK_API_SOURCE=/absolute/path/to/stock-api`. To change
the port, export `LAB_PORT=18082` consistently for subsequent commands. To create
another independent lab, export `LAB_PROJECT=stock-cloud-demo2`. Each lab has its
own credentials, volume, containers, lock and deployment history. Use different ports.

## Add sample inventory

```bash
curl -fsS http://127.0.0.1:18080/ready
curl -fsS http://127.0.0.1:18080/products \
  -H 'Content-Type: application/json' \
  -d '{"name":"Local lab demo","stock":5}'
curl -fsS http://127.0.0.1:18080/products
```

The smoke command only reads `/health`, `/ready`, and `/products`. Creating a product
is an explicit separate step so repeated smoke checks do not fill the database.

## Release and rollback

After committing a compatible application change in `stock-api`:

```bash
bash scripts/lab.sh build
bash scripts/lab.sh deploy
bash scripts/lab.sh rollback
```

The deployment controller:

1. Takes an exclusive lock for this lab.
2. Resolves a locally available image to its immutable image ID before changing services.
3. Waits for the database and proxy to be healthy.
4. Replaces the API and checks container readiness and readiness through Nginx.
5. Records the current/previous image only after successful readiness.
6. Restores the previous image if the candidate fails. The command still returns a
   nonzero status so CI reports the failed release even when recovery succeeds.

You can deploy a published image after pulling it explicitly:

```bash
docker pull ghcr.io/reyhanhad/stock-api:REAL_PUBLISHED_COMMIT_SHA
bash scripts/lab.sh deploy ghcr.io/reyhanhad/stock-api:REAL_PUBLISHED_COMMIT_SHA
```

Replace the placeholder with a real published revision. The image must be compatible
with the initialized schema. The application rollback does not roll back database changes.
Initial deployment has no previous image to restore; an unhealthy API is removed while
the database remains. Releases cause brief downtime; this is not a zero-downtime design.

## Verification

See [the recorded local verification results](VERIFICATION.md), including the known
application dependency finding and the remaining cloud/CI validation work.

```bash
bash tests/local-e2e.sh
```

The test uses a disposable `stock-cloud-check-*` project and port 18081 (override with
`TEST_LAB_PORT`). It builds two compatible local images and one deliberately unhealthy
local image, then checks:

- readiness and product reads;
- creating a product and keeping it across a new release;
- manual rollback;
- data persistence after stopping/recreating containers;
- rejecting a missing image before touching the running API;
- failing an unhealthy deployment, automatically restoring the previous image, and
  retaining the product.

The test deletes its own database on exit and retains built images for inspection/cache.
It does not publish images. `.github/workflows/local-lab.yml` runs the same scenarios
without cloud credentials, against a pinned Stock API commit. Update that ref deliberately
when adopting application changes. Remote CI execution still needs this repo pushed to GitHub.

## Operations and state

```bash
bash scripts/lab.sh logs
bash scripts/lab.sh down           # remove lab containers; retain database and state
bash scripts/lab.sh deploy         # start using the most recently built candidate
bash scripts/lab.sh destroy --yes  # delete this lab's containers, database and credentials
```

After `down`, use an explicit image ID from `current` to resume that exact release if
the most recently built candidate is different. State lives under `.local/<project>/`,
which is ignored by Git. `current` and `previous` contain image IDs; `deployments.tsv`
records successful/failed releases. `db.env` contains the database credentials and is
mode 600. Docker administrators can still read container environment variables.

Keep `db.env` as long as its database volume exists. If credentials are lost, the
controller refuses to generate replacements for an existing volume. Do not prune images
needed for rollback. Logs are rotated. The API is read-only and runs as the image's
non-root user; Nginx runs as UID 101 with dropped capabilities.

If a deployment is interrupted, the controller attempts rollback on normal termination
signals. Power failure/SIGKILL cannot run that recovery. If container image and recorded
state differ afterward, inspect the lab, run `down`, then deploy the last successful
image from `.local/<project>/current`. Data is preserved. A failed rollback requires
manual investigation; the script does not claim success.

## Portfolio scope

After running the verification, an accurate description is:

> Built and tested a local container deployment lab for a Node.js/PostgreSQL application,
> with a Nginx reverse proxy, isolated database networking, persistent storage, readiness
> checks, immutable-image deployments, and automatic application rollback.

AWS Terraform configuration is available in `infra/` and has been validated locally.
AWS provisioning, SSM, cloud OIDC deployment and Azure deployment are not completed
by this local lab. Cloud migration will need provider-specific networking, identities,
remote execution and storage choices once an account is available.

## References

- [Docker Compose startup and wait behavior](https://docs.docker.com/reference/cli/docker/compose/up/)
- [Docker Compose networking](https://docs.docker.com/compose/how-tos/networking/)
