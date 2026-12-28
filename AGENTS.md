# Infrastructure

- Add a service only in the milestone that uses it, behind a profile, with a pinned version, a memory limit and a health check.
- Publish ports on `127.0.0.1` only, and only from the proxy. Databases join an `internal` network with their owner and nobody else.
- The proxy overwrites forwarding headers. Never append to what a client sent.
- `docker compose down --volumes` destroys content. Ask first unless the content is disposable.
- This machine runs other projects' containers. Do not stop or prune them.
- Every rule about who may see something needs a check in `tests/smoke.sh`, run on a stack installed from empty volumes.
- Shell scripts are POSIX `sh` with LF endings and must work in Git Bash.
