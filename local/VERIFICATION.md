# Local verification — 2026-12-13

## Environment

- Application: `Reyhanhad/stock-api`, commit `db285aa9b07539543ba7d501fbc73c66c05b5c20`.
- Docker Engine 29.9.3, Docker Compose 5.7.1, local Linux host.
- PostgreSQL `17.11-alpine`, Nginx `1.30.6-alpine`.
- Built application image: `sha256:e719296457f5c9cc23877075c76a33a68e1bef2ca2bae74aa85c4f531e3e53b0`.
- Command: `bash tests/local-e2e.sh`; final run exited with code 0.
- Disposable project: `stock-cloud-check-27706`, port 18081; its containers,
  networks and database volume were removed after the run.

## Results

| Scenario | Observed result |
| --- | --- |
| Initial deployment | Database, proxy and API became healthy |
| Smoke checks | `/health`, `/ready`, `/products` passed |
| Compatible release B | New immutable image deployed; product remained with stock 7 |
| Manual rollback | Release A image restored; product remained |
| Stop and redeploy | Persisted product remained after container/network recreation |
| Missing local image | Deployment returned nonzero; running API container ID unchanged |
| Application returning HTTP 503 | Deployment returned nonzero; previous healthy image restored automatically |
| After automatic rollback | All smoke checks passed; product still present |
| Shell syntax | All five scripts passed `bash -n` |

An earlier development run also exercised recovery from an application startup
failure. The final failure fixture uses a running HTTP server that responds with
503, so the final pass specifically covers readiness failure rather than only a crash.

## Known dependency finding

`npm audit --omit=dev --json` on the application image reported one **high** advisory
for its transitive `body-parser` dependency:
[GHSA-27r3-jxmh-p828](https://github.com/advisories/GHSA-27r3-jxmh-p828), a denial of
service involving compressed request bodies. The report lists affected versions
`>=2.0.0 <2.4.0` and indicates a fix is available.

This infrastructure change does not update the application's dependency lockfile.
Update and retest that dependency in `stock-api` before exposing the application
publicly, then rebuild the image and update the application revision pinned in CI.
The local lab binds only to loopback; local deployment tests are not a security audit.

## What remains unverified

- GitHub Actions execution on the hosted runner: this report records local results
  only; check the repository's Actions tab for hosted runs after publication.
- AWS provisioning, SSM sessions and cloud OIDC deployment.
- Azure account activation or Azure resource deployment.
- Backup/restore, database migrations, zero-downtime releases and host-failure recovery.

This evidence supports a **local DevOps deployment lab** portfolio claim. It does not
support a claim that the application has been deployed to AWS or Azure.
