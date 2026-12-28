#!/bin/sh
# End-to-end checks through the proxy. Needs a running stack.
set -eu
cd "$(dirname "$0")/.."
port=$(sed -n 's/^HTTP_PORT=//p' .env)
base="http://localhost:${port:-8090}"
jar=$(mktemp)
# On Windows, python3 can be a stub that only opens the Store.
for python in python3 python; do "$python" -c '' 2>/dev/null && break; done
"$python" -c '' || { echo "Python 3 is needed." >&2; exit 1; }
failed=0

fixtures() {
  docker compose exec -T -e SMOKE_ACTION="$1" cms \
    sh -c 'cat > /tmp/fixtures.php && dr --url=http://localhost php:script /tmp/fixtures.php' < tests/fixtures.php
}
cleanup() {
  rm -f "$jar" "$jar.out"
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

sign_in() { rm -f "$jar"; curl -s -L -c "$jar" -b "$jar" -o /dev/null "$(via_proxy "$1")/login"; }
submit() { "$python" tests/submit_form.py "$@" || echo "submission failed"; }
state() {
  docker compose exec -T cms dr php:eval \
    "\$s = \\Drupal::entityTypeManager()->getStorage('node'); echo \$s->loadRevision(\$s->getLatestRevisionId($REVIEW_NID))->get('moderation_state')->value;" \
    | tr -d '[:space:]'
}

# A reviewer approves from the document page, without permission to edit it.
sign_in "$REVIEWER_LOGIN"
check "reviewer sees the restricted document" 200 "$(status -b "$jar" "$base/node/$RESTRICTED_NID")"
check "reviewer cannot edit" 403 "$(status -b "$jar" "$base/node/$REVIEW_NID/edit")"
moderation=content_moderation_entity_moderation_form
submit "$base/node/$REVIEW_NID" "$jar" $moderation Apply new_state=approved reviewed_revision=1 > "$jar.out"
check "approving an outdated revision is refused" 1 "$(count 'changed after you opened' < "$jar.out")"
check "refused approval changes nothing" editorial_review "$(state)"
submit "$base/node/$REVIEW_NID" "$jar" $moderation Apply new_state=approved
check "reviewer approves" approved "$(state)"
check "approved is still not public" 403 "$(status "$base/node/$REVIEW_NID")"

# An editor publishes through the full edit form.
sign_in "$EDITOR_LOGIN"
edit="$base/node/$REVIEW_NID/edit"
published='moderation_state[0][state]=published'
submit "$edit" "$jar" node_dataset_edit_form Save "$published" 'title[0][value]=smoke-altered' > "$jar.out"
check "editor cannot alter approved content while publishing" 1 "$(count 'exactly as it was reviewed' < "$jar.out")"
check "refused publication changes nothing" approved "$(state)"
submit "$edit" "$jar" node_dataset_edit_form Save "$published"
check "editor publishes approved content" published "$(state)"
check "published is public" 200 "$(status "$base/node/$REVIEW_NID")"

if [ "$failed" -eq 0 ]; then
  echo "All smoke checks passed."
fi
exit "$failed"
