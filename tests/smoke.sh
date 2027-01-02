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
  docker compose exec -T -e SMOKE_ACTION="$1" -e SMOKE_NID="${2:-}" cms \
    sh -c 'cat > /tmp/fixtures.php && dr --url=http://localhost php:script /tmp/fixtures.php' < tests/fixtures.php
}
cleanup() {
  rm -f "$jar" "$jar.out" "$jar.reviewer" "$jar.editor" "$jar.researcher" "$jar.author" "$jar.old"
  if [ -n "${worker_stopped:-}" ]; then docker compose start cms-worker >/dev/null 2>&1 || true; fi
  if [ -n "${stand_in:-}" ]; then docker compose rm -sf model-stand-in >/dev/null 2>&1 || true; fi
  if [ -n "${worker_paused:-}" ]; then docker compose unpause engine-worker >/dev/null 2>&1 || true; fi
  fixtures delete >/dev/null || echo "Fixture cleanup failed" >&2
}
trap cleanup EXIT

# The engine is optional, but if .env asks for it, a stopped engine is a failure.
engine=$(grep '^COMPOSE_PROFILES=.*engine' .env || true)
search=$(grep '^COMPOSE_PROFILES=.*search' .env || true)
web=$(grep '^COMPOSE_PROFILES=.*web' .env || true)
ai=$(grep '^COMPOSE_PROFILES=.*ai' .env || true)
portal_port=$(sed -n 's/^PORTAL_PORT=//p' .env)
portal="http://localhost:${portal_port:-8091}"
sql() { docker compose exec -T postgres psql -U engine -d engine -Atc "$1" | tr -d '\r'; }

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

found() { docker compose exec -T engine-api python - "$1" < tests/search.py 2>&1 | tail -1 | tr -d '\r'; }
finds() { # Waits until a search has this result. Prints the last one.
  for _ in $(seq 40); do
    result=$(found "$1")
    if [ "$result" = "$2" ]; then break; fi
    sleep 3
  done
  echo "$result"
}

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
# Not echo: some shells turn the "\n" inside the JSON into a new line.
listed() { printf '%s\n' "$list" | count "$1"; }
check "JSON:API lists the public document" 1 "$(listed "$PUBLIC_UUID")"
check "JSON:API hides the restricted document" 0 "$(listed "$RESTRICTED_UUID")"
check "JSON:API hides the unpublished document" 0 "$(listed "$REVIEW_UUID")"
check "JSON:API hides processing status" 0 "$(listed processing_status)"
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
# The link works only once.
cp "$jar" "$jar.reviewer"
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

if [ -z "$engine" ]; then
  echo "skip  document processing: COMPOSE_PROFILES has no engine"
else
  ids="'$PUBLIC_UUID', '$RESTRICTED_UUID', '$REVIEW_UUID'"
  settled() { # Waits until the CMS knows the result.
    for _ in $(seq 40); do
      result=$(fixtures status "$1" | tr -d '[:space:]')
      case "$result" in completed | failed | not_submitted) break ;; esac
      sleep 3
    done
    echo "$result"
  }
  text() { sql "SELECT content FROM section s JOIN document_version v ON v.id = s.version_id WHERE v.document_id = '$1'"; }
  level() { sql "SELECT access_level FROM document WHERE id = '$1'"; }

  check "public document is processed" completed "$(settled "$PUBLIC_NID")"
  check "restricted document is processed" completed "$(settled "$RESTRICTED_NID")"
  check "document published by the editor is processed" completed "$(settled "$REVIEW_NID")"
  check "extracted text equals the file" "$(printf 'country,year,value\npublic,2020,1.50\npublic,2021,')" "$(text "$PUBLIC_UUID")"
  check "Word document is processed" completed "$(settled "$WORD_NID")"
  check "Word text keeps its heading and place" '["Rivers"]|1|2|Rivers The level was 1.50 m.' \
    "$(sql "SELECT headings, block_start, block_end, replace(content, E'\\n\\n', ' ') FROM section s JOIN document_version v ON v.id = s.version_id WHERE v.document_id = '$WORD_UUID'")"
  check "PDF document is processed" completed "$(settled "$PDF_NID")"
  check "PDF text keeps its pages, without what a black bar covers" '1 The level was 1.50 m./2 Measured by' \
    "$(sql "SELECT string_agg(page || ' ' || trim(content), '/' ORDER BY page) FROM section s JOIN document_version v ON v.id = s.version_id WHERE v.document_id = '$PDF_UUID'")"
  check "PDF reports the covered text" '["hidden_text"]' \
    "$(sql "SELECT warnings FROM processing_job j JOIN document_version v ON v.id = j.version_id WHERE v.document_id = '$PDF_UUID'")"
  check "engine knows the public document is public" public "$(level "$PUBLIC_UUID")"
  check "engine knows the restricted document is restricted" restricted "$(level "$RESTRICTED_UUID")"
  check "each publication was processed once" "3|3" "$(sql "SELECT count(*), sum(attempts) FROM processing_job j JOIN document_version v ON v.id = j.version_id WHERE v.document_id IN ($ids)")"

  # An editor has a document processed again, also after the engine lost its file.
  jobs() { sql "SELECT count(*), count(DISTINCT v.id), min(j.status), max(j.status) FROM processing_job j JOIN document_version v ON v.id = j.version_id WHERE v.document_id = '$1'"; }
  again() { submit "$base/admin/content/documents/$WORD_NID/process" "$jar" nuruiq_ingestion_process_again 'Process again'; }
  check "the editor sees how documents are processed" 200 "$(status -b "$jar" "$base/admin/content/documents")"
  check "the public does not" 403 "$(status "$base/admin/content/documents")"
  again
  check "a document is processed again" completed "$(settled "$WORD_NID")"
  check "by a second job" "2|1|completed|completed" "$(jobs "$WORD_UUID")"
  docker compose exec -T engine-worker sh -c "rm /var/lib/engine/files/??/$(sql "SELECT sha256 FROM document_version WHERE document_id = '$WORD_UUID'" | tr -d '[:space:]')"
  again
  check "a file that the engine lost is sent again" completed "$(settled "$WORD_NID")"
  check "and read by a third job" "3|1|completed|completed" "$(jobs "$WORD_UUID")"

  # Figures: found once, checked by a person, and never shown to those who may not see them.
  figure() { sql "SELECT string_agg(concat_ws(' ', o.indicator_key, o.measure_key, trim_scale(o.value), o.unit, o.period, o.place_code, o.status), '/') FROM observation o JOIN document_version v ON v.id = o.version_id WHERE v.document_id = '$FOREST_UUID'"; }
  check "a report with a figure is processed" completed "$(settled "$FOREST_NID")"
  check "and so is one that contradicts it" completed "$(settled "$RIVAL_NID")"
  found="environment.forest_cover area 500 ha [2020-01-01,2021-01-01) KE"
  check "the figure is stored, and nothing for a missing value" "$found accepted" "$(figure)"
  figures="$base/node/$FOREST_NID/figures"
  shows() { # Whether the page has a text. The second argument is how often to look.
    for _ in $(seq "${2:-1}"); do
      case "$(curl -s -b "$jar" "$figures?show=all")" in *"$1"*) echo yes; return ;; esac
      sleep 3
    done
    echo no
  }
  cp "$jar" "$jar.editor"
  # First somebody who may see the contradiction. Until it is there, that others do not see
  # it proves nothing.
  cp "$jar.reviewer" "$jar"
  check "a reviewer sees the contradiction" yes "$(shows '600 ha' 20)"
  check "and in which report it is" yes "$(shows 'smoke-rival')"
  sign_in "$RESEARCHER_LOGIN"
  cp "$jar" "$jar.researcher"
  check "a researcher may see the page" 200 "$(status -b "$jar" "$figures?show=all")"
  check "and the figure" yes "$(shows '500 ha')"
  for secret in '600 ha' smoke-rival 'Another document says'; do
    check "but not that a restricted report disagrees: $secret" no "$(shows "$secret")"
  done
  check "and has no button to confirm" no "$(shows 'value="Confirm"')"
  check "nor to reject" no "$(shows 'value="Reject"')"
  check "the public does not see the page" 403 "$(status "$figures")"
  cp "$jar.reviewer" "$jar"
  figure_id() { sql "SELECT o.id FROM observation o JOIN document_version v ON v.id = o.version_id WHERE v.document_id = '$FOREST_UUID'" | tr -d '[:space:]'; }
  id=$(figure_id)
  submit "$figures?show=all" "$jar" nuruiq_ingestion_figures Confirm "figures[$id]=$id" confirmed=Confirm
  for _ in $(seq 20); do
    case "$(figure)" in *confirmed) break ;; esac
    sleep 3
  done
  check "the engine hears what the reviewer decided" "$found confirmed" "$(figure)"
  cp "$jar.editor" "$jar"
  submit "$base/admin/content/documents/$FOREST_NID/process" "$jar" nuruiq_ingestion_process_again 'Process again'
  check "the report is read again" completed "$(settled "$FOREST_NID")"
  check "by a second job as well" "2|1|completed|completed" "$(jobs "$FOREST_UUID")"
  check "which gives the figure a new ID" yes "$([ "$(figure_id)" != "$id" ] && echo yes || echo no)"
  check "and the decision still holds" "$found confirmed" "$(figure)"

  if [ -z "$search" ]; then
    echo "skip  search: COMPOSE_PROFILES has no search"
  else
    # The restricted one has the same words. "600" and "restricted" are only in its text or title.
    check "a report is found by its text" "1|smoke-forest|dataset:1" "$(finds 'forest area' '1|smoke-forest|dataset:1')"
    check "a Word file and a PDF file too" "2|smoke-pdf,smoke-word|dataset:2" "$(finds '"level was"' '2|smoke-pdf,smoke-word|dataset:2')"
    check "and the first document" "1|smoke-public|dataset:1" "$(finds '"public 2020"' '1|smoke-public|dataset:1')"
    # A document that waits is not found either, so that alone would prove nothing.
    for _ in $(seq 20); do
      waiting=$(sql 'SELECT count(*) FROM search_change' | tr -d '[:space:]')
      if [ "$waiting" = 0 ]; then break; fi
      sleep 3
    done
    check "no document waits for the index" 0 "$waiting"
    check "no search finds the text of a restricted report" "0||" "$(found 600)"
    check "nor its title" "0||" "$(found restricted)"
    if [ -z "$web" ]; then
      echo "skip  portal: COMPOSE_PROFILES has no web"
    else
      on() { # Whether a page of the portal has a text.
        case "$(curl -s "$portal$1")" in *"$2"*) echo yes ;; *) echo no ;; esac
      }
      check "the portal finds the report" yes "$(on '/?q=forest+area' smoke-forest)"
      check "and the page and lines it is from" yes "$(on '/?q=forest+area' 'Rows 1–3')"
      # Otherwise a portal that does not answer would pass the next one.
      check "and nothing for a figure of the restricted one" yes "$(on '/?q=600' 'Nothing found')"
      check "nor its name" no "$(on '/?q=600' smoke-rival)"
      check "nor in the list of all" no "$(on '/' smoke-rival)"
      check "which has the public ones" yes "$(on '/' smoke-pdf)"
      check "a document has a page" yes "$(on "/documents/dataset/$FOREST_UUID" 'smoke-forest.csv')"
      file=$(curl -s "$portal/documents/dataset/$FOREST_UUID" | grep -o 'href="[^"]*smoke-forest[^"]*"' | head -1 | cut -d'"' -f2)
      check "with a link that opens the file" 200 "$(status "$file")"
      check "a restricted one has none" 404 "$(status "$portal/documents/dataset/$RIVAL_UUID")"
      check "which does not say that it exists" no "$(on "/documents/dataset/$RIVAL_UUID" smoke-rival)"
      # The last column is what other documents say. The one that disagrees is restricted.
      row=$(curl -s "$portal/figures.csv" | grep smoke-forest | tr -d '\r')
      check "the figure is public, with its place and year" yes "$(case "$row" in *'Forest area,500,ha,Kenya,KE,2020,'*) echo yes ;; *) echo "$row" ;; esac)"
      check "and who checked it, but not that a restricted report disagrees" yes "$(case "$row" in *,person,) echo yes ;; *) echo "$row" ;; esac)"
      # The public one has to be there, or an outage would pass.
      table=$(curl -s "$portal/figures.csv?place=KE")
      check "no figure of the restricted report is there" yes "$(case "$table" in *600,ha* | *"600 ha"* | *smoke-rival*) echo leak ;; *smoke-forest*) echo yes ;; *) echo "$table" ;; esac)"
      check "the page of the document shows the figure" yes "$(on "/documents/dataset/$FOREST_UUID" 'class="figures"')"
      check "and its source opens the file" 200 "$(status -L "$portal/documents/dataset/$FOREST_UUID/source")"
      check "but not that of the restricted report" 404 "$(status -L "$portal/documents/dataset/$RIVAL_UUID/source")"
      check "the overview has what the domain pack chose" yes "$(on /overview 'Forest as a share of the land area')"
      # Kenya has 500 ha from a public report, and 600 from a restricted one.
      compared=$(curl -s "$portal/compare?measure=environment.forest_cover.area&country=KE")
      check "the comparison shows the public figure, and no contradiction with a restricted one" yes "$(case "$compared" in *'Sources disagree'*) echo leak ;; *'Kenya: 500 (2020)'*) echo yes ;; *) echo no ;; esac)"

      # Questions. What the page names as read is what the model got.
      ask='/ask?q=What+was+the+forest+area+of+Kenya+in+2020'
      check "the portal has a page for questions" yes "$(on /ask 'Ask the reports')"
      if [ -z "$ai" ]; then
        check "which says if there is no model" yes "$(on "$ask" 'no answers at the moment')"
        stand_in=1
        docker compose up -d model-stand-in >/dev/null 2>&1
        for _ in $(seq 20); do
          if docker compose exec -T model-stand-in sh -c 'test -e /tmp/prompts' 2>/dev/null; then break; fi
          sleep 1
        done
      fi
      answered=$(curl -s "$portal$ask")
      said() { case "$answered" in *"$1"*) echo yes ;; *) echo no ;; esac; }
      check "an answer quotes the public report, and the model did not read the restricted one" "yes yes no no" \
        "$(said 'Kenya | 2020 | 500') $(said smoke-forest) $(said 'Kenya | 2020 | 600') $(said smoke-rival)"

      # Now with accounts of the CMS. The restricted report belongs to the author.
      cp "$jar" "$jar.old"
      sign_in "$AUTHOR_LOGIN"
      cp "$jar" "$jar.author"
      cp "$jar.old" "$jar"
      check "the cookie of the CMS does not open what is for the portal" 403 "$(status -b "$jar.author" "$base/portal/reader")"
      rival="$portal/documents/dataset/$RIVAL_UUID"
      part() { # Whether one page has a text, if it also has what everybody sees. Otherwise it is broken.
        case "$(curl -s -f -b "$jar.$1" "$portal$2" || echo failed)" in
          *failed) echo broken ;;
          *"$3"*"$4"* | *"$4"*"$3"*) echo yes ;;
          *"$3"*) echo no ;;
          *) echo broken ;;
        esac
      }
      sees() { # What somebody sees of the restricted report: search, page, file, figure, contradiction.
        echo "$(part "$1" '/?q=smoke' smoke-forest smoke-rival)" \
          "$(status -b "$jar.$1" "$rival")" \
          "$(status -L -b "$jar.$1" "$rival/source")" \
          "$(part "$1" '/figures.csv?place=KE' smoke-forest ,restricted,)" \
          "$(part "$1" '/compare?measure=environment.forest_cover.area' 'Kenya: ' 'Sources disagree')"
      }
      knows() { curl -s -b "$jar.$1" "$portal/" | grep -q "smoke-$1" && echo yes || echo no; }
      for who in author researcher reviewer editor; do
        signed=$(curl -s -L -b "$jar.$who" -c "$jar.$who" -o /dev/null -w '%{url_effective}' "$portal/sign-in?to=/figures")
        check "the $who signs in to the portal" "$portal/figures" "$signed"
        check "which knows the name" yes "$(knows "$who")"
      done
      check "the author sees the own restricted report" "yes 200 200 yes yes" "$(sees author)"
      check "a researcher sees nothing of it" "no 404 404 no no" "$(sees researcher)"
      check "a reviewer sees it" "yes 200 200 yes yes" "$(sees reviewer)"
      check "and an editor" "yes 200 200 yes yes" "$(sees editor)"
      check "the model reads it for the author and a reviewer, but not for a researcher" "yes yes no" \
        "$(part author "$ask" smoke-forest smoke-rival) $(part reviewer "$ask" smoke-forest smoke-rival) $(part researcher "$ask" smoke-forest smoke-rival)"
      if [ -n "${stand_in:-}" ]; then
        # Four questions so far, and two of them by people who may see the restricted report.
        prompts() { docker compose exec -T model-stand-in sh -c "grep -cF '$1' /tmp/prompts" | tr -d '\r'; }
        check "no other prompt had the restricted report" "4 2" "$(prompts '| 500') $(prompts '| 600')"
        docker compose rm -sf model-stand-in >/dev/null 2>&1
        stand_in=
      fi
      check "a visitor still sees nothing" "404 no" "$(status "$rival") $(on '/?q=600' smoke-rival)"
      token=$(awk '$6 == "nuruiq-session" { print $7 }' "$jar.editor")
      bearer() { status -H "Authorization: Bearer $token" "$@"; }
      check "a stolen token of an editor reads" 200 "$(bearer "$base/jsonapi/node/dataset/$RIVAL_UUID")"
      check "but does not edit" 403 "$(bearer "$base/node/$FOREST_NID/edit")"
      check "nor open the administration" 403 "$(bearer "$base/admin/content")"
      check "the portal cannot sign for a reader" no "$(docker compose exec -T web sh -c 'if env | grep -q READER; then echo yes; else echo no; fi' | tr -d '\r')"
      fixtures demote >/dev/null
      check "who loses a role is asked to sign in again" "$portal/session?to=%2F" "$(curl -s -L -b "$jar.reviewer" -o /dev/null -w '%{url_effective}' "$portal/")"
      curl -s -L -b "$jar.reviewer" -c "$jar.reviewer" -o /dev/null "$portal/sign-in"
      check "and can do so" yes "$(knows reviewer)"
      check "and then sees no more than others" "no 404 404 no no" "$(sees reviewer)"
      cp "$jar.author" "$jar.old"
      check "the author signs out" "$portal/session?out" "$(curl -s -L -d "" -b "$jar.author" -c "$jar.author" -o /dev/null -w '%{url_effective}' "$portal/sign-out" 2>/dev/null)"
      mv "$jar.old" "$jar.author"
      check "which ends the session for copies of the cookie too" "$portal/session?to=%2F" "$(curl -s -L -b "$jar.author" -o /dev/null -w '%{url_effective}' "$portal/")"
      check "the portal does not reach a database" closed "$(docker compose exec -T web node -e "
        const nets = ['mariadb:3306', 'postgres:5432', 'opensearch:9200'].map((one) => one.split(':'));
        Promise.any(nets.map(([host, port]) => new Promise((yes, no) => {
          require('net').connect(port, host, yes).on('error', no).setTimeout(5000, no);
        }))).then(() => console.log('open'), () => console.log('closed')).finally(() => process.exit());" | tr -d '\r')"
    fi
    # Paused, or it could have built a new one before we look.
    worker_paused=1
    docker compose pause engine-worker >/dev/null 2>&1
    docker compose exec -T engine-api python -c "
from nuruiq_engine.config import get_settings
from nuruiq_engine.search_index import OpenSearch
with OpenSearch(get_settings().search_url, 30) as client:
    for index in client.indices():
        client.drop(index.name)" >/dev/null
    check "without an index there is no answer" 503 "$(found 'forest area')"
    docker compose unpause engine-worker >/dev/null 2>&1
    worker_paused=
    check "the engine builds a lost index again" "1|smoke-forest|dataset:1" "$(finds 'forest area' '1|smoke-forest|dataset:1')"
    check "still without the restricted report" "0||" "$(found 600)"
  fi

  docker compose restart redis >/dev/null 2>&1
  nonce=$(sql "SELECT nonce FROM used_nonce LIMIT 1" | wc -c)
  check "used nonces survive a restart of Redis" 33 "$((nonce))"

  worker_curl() { docker compose exec -T cms-worker curl -s -o /dev/null -w '%{http_code}' "$@"; }
  check "engine rejects unsigned requests" 401 "$(worker_curl "http://engine-api:8000/v1/documents/$PUBLIC_UUID/status")"
  check "web server cannot reach the engine" 000 "$(docker compose exec -T cms curl -s -m 5 -o /dev/null -w '%{http_code}' http://engine-api:8000/health || true)"
  check "web server does not hold the key" no "$(docker compose exec -T cms sh -c 'if [ -n "${INGESTION_SECRET:-}" ]; then echo yes; else echo no; fi' | tr -d '\r')"
  check "proxy does not expose the engine" 404 "$(status "$base/v1/documents/$PUBLIC_UUID/status")"
  check "parser has no internet access" blocked "$(docker compose exec -T engine-worker python -c "
import socket
try:
    socket.create_connection(('1.1.1.1', 443), 5)
    print('open')
except OSError:
    print('blocked')" | tr -d '\r')"
fi

# The document gets a second, restricted edition. The editor then brings back
# the first one, which was public, with each of the forms that core has.
first=$(fixtures restrict "$REVIEW_NID" | tr -d '[:space:]')
check "second edition is online" published "$(state)"
check "second edition is restricted" 403 "$(status "$base/node/$REVIEW_NID")"
revert="$base/node/$REVIEW_NID/revisions/$first/revert"
submit "$revert" "$jar" node_revision_revert_confirm Revert
check "reverting to an old revision only makes a draft" draft "$(state)"
fixtures restrict "$REVIEW_NID" >/dev/null
submit "$revert/en" "$jar" node_revision_revert_translation_confirm Revert
check "so does reverting a translation" draft "$(state)"
check "the public edition stays offline" 403 "$(status "$base/node/$REVIEW_NID")"

# Somebody saves the public version again while it is being replaced.
fixtures restrict-slowly "$PUBLIC_NID" > "$jar.out" &
until grep -q waiting "$jar.out" || ! kill -0 $! 2>/dev/null; do sleep 1; done
loaded=$(fixtures resave "$PUBLIC_NID" 2>/dev/null | grep -o '^[a-z]*' | head -1)
wait $!
check "a simultaneous save starts from the public version" public "$loaded"
check "and does not restore public access" 403 "$(status "$base/node/$PUBLIC_NID")"

# What is no longer published leaves the engine: text, jobs and file.
if [ -n "$engine" ]; then
  in_engine() { sql "SELECT count(*) FROM document_version WHERE document_id IN ($1)" | tr -d '[:space:]'; }
  gone() { # Waits until the engine has nothing left.
    for _ in $(seq 40); do
      left=$(in_engine "$1")
      if [ "$left" = 0 ]; then break; fi
      sleep 3
    done
    echo "$left"
  }
  stored() { docker compose exec -T engine-api sh -c "test -e /var/lib/engine/files/??/$1 && echo yes || echo no" | tr -d '[:space:]'; }
  hash=$(sql "SELECT sha256 FROM document_version WHERE document_id = '$RESTRICTED_UUID'" | tr -d '[:space:]')
  check "engine has the file of the document" yes "$(stored "$hash")"
  fixtures archive "$RESTRICTED_NID" >/dev/null
  # First, because the engine answers only after it has tried to delete the file.
  check "archiving is confirmed by the engine" not_submitted "$(settled "$RESTRICTED_NID")"
  check "the text has left the engine" 0 "$(in_engine "'$RESTRICTED_UUID'")"
  check "and so has the file" no "$(stored "$hash")"
  check "other documents stay in the engine" 2 "$(sql "SELECT count(DISTINCT document_id) FROM document_version WHERE document_id IN ($ids)" | tr -d '[:space:]')"

  # Withdrawn and published again before the worker could tell the engine.
  worker_stopped=1
  docker compose stop cms-worker >/dev/null 2>&1
  fixtures archive "$PUBLIC_NID" >/dev/null
  fixtures restrict "$PUBLIC_NID" >/dev/null
  docker compose start cms-worker >/dev/null 2>&1
  worker_stopped=
  check "a new edition is processed" completed "$(settled "$PUBLIC_NID")"
  check "and nothing older is left" "1|restricted" "$(sql "SELECT count(*), min(access_level) FROM document_version v JOIN document d ON d.id = v.document_id WHERE d.id = '$PUBLIC_UUID'")"

  # Without the versions, nothing would tell whose figures are left.
  versions=$(sql "SELECT string_agg(id::text, ',') FROM document_version WHERE document_id IN ('$FOREST_UUID', '$RIVAL_UUID')" | tr -d '[:space:]')
  if [ -n "$search" ]; then
    check "a search finds the report until it is deleted" "1|smoke-forest|dataset:1" "$(finds 'forest area' '1|smoke-forest|dataset:1')"
    check "but not the one that became restricted" "0||" "$(found '"public 2020"')"
  fi
  figures_left() { sql "SELECT count(*) FROM observation WHERE version_id IN ($versions)" | tr -d '[:space:]'; }
  check "both reports have a figure" 2 "$(figures_left)"
  fixtures delete >/dev/null
  check "deleting removes them as well" 0 "$(gone "$ids, '$FOREST_UUID', '$RIVAL_UUID'")"
  if [ -n "$search" ]; then
    # At once: the engine has forgotten it, whether the index knows that or not.
    check "and no search finds them" "0||" "$(found 'forest area')"
  fi
  check "with their figures" 0 "$(figures_left)"
  check "and what was decided about them" 0 "$(sql "SELECT count(*) FROM observation_review WHERE document_id = '$FOREST_UUID'" | tr -d '[:space:]')"
fi

if [ "$failed" -eq 0 ]; then
  echo "All smoke checks passed."
fi
exit "$failed"
