"""Asks the search of the engine, as the server of the portal does.

Runs inside of the engine's container, which has the key. Prints the number of documents, their
titles and how many there are of each type, or the status if there is no answer.
"""

import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.request

from nuruiq_engine.signing import signature

key_id, _, secret = os.environ["ENGINE_PORTAL_KEYS"].partition(":")
path = "/v1/search"
body = json.dumps({"q": sys.argv[1], "sort": "newest", "limit": 50}).encode()
timestamp, nonce = str(int(time.time())), os.urandom(16).hex()
digest = hashlib.sha256(body).hexdigest()
request = urllib.request.Request(
    "http://127.0.0.1:8000" + path,
    body,
    {
        "X-Nuruiq-Key-Id": key_id,
        "X-Nuruiq-Timestamp": timestamp,
        "X-Nuruiq-Nonce": nonce,
        "X-Nuruiq-Content-SHA256": digest,
        "X-Nuruiq-Signature": signature(secret.encode(), "POST", path, key_id, timestamp, nonce, digest),
    },
)
try:
    with urllib.request.urlopen(request, timeout=20) as response:
        found = json.load(response)
except urllib.error.HTTPError as error:
    print(error.code)
else:
    titles = sorted(item["title"] for item in found["items"])
    types = sorted(f"{one['key']}:{one['count']}" for one in found["facets"]["bundles"])
    print(found["total"], ",".join(titles), ",".join(types), sep="|")
