# data-intelligence-infrastructure

The Compose stack, reverse proxy and cross-service tests.

```sh
sh scripts/init-env.sh           # creates .env with random secrets; after an update, adds new ones
docker compose up -d --build
sh tests/smoke.sh                # creates and removes content named smoke-*, and has the search index rebuilt
docker compose logs -f cms
docker compose down              # keeps the data
docker compose down --volumes    # DELETES the database and all documents
```

| Service | Reachable | Memory limit |
|---|---|---|
| `proxy` (Nginx) | <http://localhost:8090>, this machine only | 64 MB |
| `web` (Next.js portal) | <http://localhost:8091>, through the proxy | 256 MB |
| `cms` (Drupal) | Through the proxy | 512 MB |
| `cms-init` | Runs once per start, then exits | 512 MB |
| `mariadb` | Only by the CMS | 384 MB |
| `cms-worker` | Sends documents to the engine | 320 MB |
| `engine-api` (FastAPI) | Only by `cms-worker` and `web` | 256 MB |
| `engine-worker` (Celery) | Nothing connects to it | 512 MB |
| `engine-migrate` | Runs once per start, then exits | 128 MB |
| `postgres`, `redis` | Only by the engine | 256 MB, 96 MB |
| `opensearch` | Only by the engine | 1.25 GB |

Everything from `cms-worker` to `redis` belongs to the profile `engine`, `opensearch` to `search`, and `web` to `web`. `COMPOSE_PROFILES` in `.env` turns them on; empty it for the CMS alone. In an `.env` from before the search, set it to `engine,search,web` yourself, or empty `ENGINE_SEARCH_URL` to stay without: `init-env.sh` changes no existing value.

People sign in to the portal with their CMS account. An installation from before that needs two new secrets and a new module, once:

```sh
sh scripts/init-env.sh
CMS_CONFIG_IMPORT=true docker compose up -d --build   # discards configuration that you have not exported
```

Change `HTTP_PORT` in `.env` if 8090 is taken. Changing a database password in `.env` does not change it in an existing volume.

Start-up behaviour, resources and production notes: deployment (`docs/deployment.md` in the `nuruiq` repository).
