# data-intelligence-infrastructure

The Compose stack, reverse proxy and cross-service tests.

```sh
sh scripts/init-env.sh           # once: creates .env with random secrets
docker compose up -d --build
sh tests/smoke.sh                # creates and removes content named smoke-*
docker compose logs -f cms
docker compose down              # keeps the data
docker compose down --volumes    # DELETES the database and all documents
```

| Service | Reachable | Memory limit |
|---|---|---|
| `proxy` (Nginx) | <http://localhost:8090>, this machine only | 64 MB |
| `cms` (Drupal) | Through the proxy | 512 MB |
| `cms-init` | Runs once per start, then exits | 512 MB |
| `mariadb` | Only by the CMS | 384 MB |

Change `HTTP_PORT` in `.env` if 8090 is taken. Changing a database password in `.env` does not change it in an existing volume.

Start-up behaviour, resources and production notes: deployment (`docs/deployment.md` in the `nuruiq` repository).
