#!/bin/sh
# End-to-end checks through the proxy. Needs a running stack.
set -eu
cd "$(dirname "$0")/.."
port=$(sed -n 's/^HTTP_PORT=//p' .env)
base="http://localhost:${port:-8090}"
jar=$(mktemp)
failed=0

fixtures() {
  docker compose exec -T -e SMOKE_ACTION="$1" cms \
    sh -c 'cat > /tmp/fixtures.php && dr --url=http://localhost php:script /tmp/fixtures.php' < tests/fixtures.php
}
cleanup() {
  rm -f "$jar"
  fixtures delete >/dev/null || echo "Fixture cleanup failed" >&2
}
trap cleanup EXIT

check() { # description, expected, actual
  if [ "$2" = "$3" ]; then
    echo "ok    $1"
  else
    echo "FAIL  $1 (expected '$2', got '$3')"
    failed=1
  fi
}
status() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
via_proxy() { echo "$base/$(echo "$1" | sed 's#^[a-z]*://[^/]*/##')"; }
count() { grep -c "$1" || true; }

variables=$(fixtures create | grep -E '^[A-Z_]+=')
eval "$variables"

check "health" 200 "$(status "$base/health")"
check "login page" 200 "$(status "$base/user/login")"
check "admin is closed to the public" 403 "$(status "$base/admin/content")"
check "registration is closed" 403 "$(status "$base/user/register")"
check "settings.php is not disclosed" "" "$(curl -s "$base/sites/default/settings.php" | grep -o 'databases' || true)"
check "unknown host is rejected" 400 "$(status -H 'Host: evil.example' "$base/user/login")"

check "public document page" 200 "$(status "$base/node/$PUBLIC_NID")"
check "public document file" 200 "$(status "$(via_proxy "$PUBLIC_FILE")")"
check "restricted document page" 403 "$(status "$base/node/$RESTRICTED_NID")"
check "restricted document file" 403 "$(status "$(via_proxy "$RESTRICTED_FILE")")"
check "unpublished document page" 403 "$(status "$base/node/$REVIEW_NID")"
check "unpublished document file" 403 "$(status "$(via_proxy "$REVIEW_FILE")")"

list=$(curl -sg "$base/jsonapi/node/dataset?filter[t][condition][path]=title&filter[t][condition][operator]=STARTS_WITH&filter[t][condition][value]=smoke-")
check "JSON:API lists the public document" 1 "$(echo "$list" | count "$PUBLIC_UUID")"
check "JSON:API hides the restricted document" 0 "$(echo "$list" | count "$RESTRICTED_UUID")"
check "JSON:API hides the unpublished document" 0 "$(echo "$list" | count "$REVIEW_UUID")"
check "JSON:API hides processing status" 0 "$(echo "$list" | count processing_status)"
check "JSON:API restricted item" 403 "$(status "$base/jsonapi/node/dataset/$RESTRICTED_UUID")"
check "JSON:API is read-only" 405 "$(status -X POST -H 'Content-Type: application/vnd.api+json' -d '{}' "$base/jsonapi/node/dataset")"

# A reviewer approves from the document page, without permission to edit it.
curl -s -L -c "$jar" -b "$jar" -o /dev/null "$(via_proxy "$LOGIN")/login"
check "reviewer sees the restricted document" 200 "$(status -b "$jar" "$base/node/$RESTRICTED_NID")"
check "reviewer cannot edit" 403 "$(status -b "$jar" "$base/node/$REVIEW_NID/edit")"
form=$(curl -s -b "$jar" "$base/node/$REVIEW_NID" | tr '\n' ' ' \
  | grep -o '<form[^>]*content-moderation-entity-moderation-form.*' | sed 's#</form>.*##')
hidden() { echo "$form" | grep -o "name=\"$1\" value=\"[^\"]*\"" | head -1 | sed 's/.*value="\(.*\)"/\1/'; }
curl -s -b "$jar" -o /dev/null "$base/node/$REVIEW_NID" \
  --data-urlencode "form_build_id=$(hidden form_build_id)" \
  --data-urlencode "form_token=$(hidden form_token)" \
  --data-urlencode "form_id=$(hidden form_id)" \
  -d new_state=approved -d op=Apply
state=$(docker compose exec -T cms dr php:eval \
  "\$s = \\Drupal::entityTypeManager()->getStorage('node'); echo \$s->loadRevision(\$s->getLatestRevisionId($REVIEW_NID))->get('moderation_state')->value;" \
  | tr -d '[:space:]')
check "reviewer approves" approved "$state"
check "approved is still not public" 403 "$(status "$base/node/$REVIEW_NID")"

if [ "$failed" -eq 0 ]; then
  echo "All smoke checks passed."
fi
exit "$failed"
