#!/bin/sh
# Creates .env from .env.example with random secrets. Never overwrites .env.
set -eu
cd "$(dirname "$0")/.."
if [ -e .env ]; then
  echo ".env already exists; leaving it alone."
  exit 0
fi
umask 077
while IFS= read -r line; do
  case "$line" in
    *=) printf '%s%s\n' "$line" "$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')" ;;
    *) printf '%s\n' "$line" ;;
  esac
done < .env.example > .env
echo "Created .env. The admin password is DRUPAL_ADMIN_PASSWORD in that file."
