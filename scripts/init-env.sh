#!/bin/sh
# Creates .env from .env.example with random secrets. In an existing .env it
# only adds variables that are missing; it never changes a value.
set -eu
cd "$(dirname "$0")/.."
umask 077
touch .env
# A last line without a newline would otherwise merge with the first addition.
if [ -s .env ] && [ -n "$(tail -c 1 .env)" ]; then echo >> .env; fi

added=0
empty=
while IFS= read -r line; do
  case "$line" in
    '#'* | '') continue ;;
  esac
  name=${line%%=*}
  if grep -q "^$name=" .env; then
    # Somebody may have emptied it on purpose, so it stays that way.
    case "$line" in *=) if grep -Eq "^$name=(\"\"|'')?$" .env; then empty="$empty $name"; fi ;; esac
    continue
  fi
  case "$line" in
    *=) line="$line$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')" ;;
  esac
  printf '%s\n' "$line" >> .env
  added=$((added + 1))
done < .env.example
echo "Added $added variables to .env. DRUPAL_ADMIN_PASSWORD in that file signs you in."
if [ -n "$empty" ]; then
  echo "These have no value, and what needs them does not work:$empty. Delete their lines and run this again for random ones." >&2
fi
