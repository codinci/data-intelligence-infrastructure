"""Submit an HTML form the way a browser does, keeping every value it has.

Usage: submit_form.py URL COOKIE_JAR FORM_ID BUTTON [FIELD=VALUE ...]

Prints any error messages of the resulting page. Exits with 1 if the form is
missing. Standard library only.
"""

import re
import sys
import urllib.parse
import urllib.request
from html.parser import HTMLParser


class Forms(HTMLParser):
    """Collects the successful controls of every form on a page."""

    def __init__(self):
        super().__init__()
        self.forms, self.current, self.open = [], None, None

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == "form":
            self.current = {"action": a.get("action", ""), "fields": {}}
            self.forms.append(self.current)
        if self.current is None:
            return
        fields, name = self.current["fields"], a.get("name")
        if tag == "input" and name:
            kind = a.get("type", "text")
            if kind in ("checkbox", "radio") and "checked" not in a:
                return
            if kind not in ("submit", "button", "image", "file"):
                fields[name] = a.get("value") or ""
        elif tag == "textarea" and name:
            self.open, fields[name] = ("textarea", name), ""
        elif tag == "select" and name:
            self.open = ("select", name)
        elif tag == "option" and self.open and self.open[0] == "select":
            if "selected" in a or self.open[1] not in fields:
                fields[self.open[1]] = a.get("value") or ""

    def handle_data(self, data):
        if self.current and self.open and self.open[0] == "textarea":
            self.current["fields"][self.open[1]] += data

    def handle_endtag(self, tag):
        if tag == "form":
            self.current = None
        elif tag in ("select", "textarea"):
            self.open = None


def main(url, jar_path, form_id, button, *overrides):
    # Netscape format: seven tab-separated columns, the last two name and value.
    with open(jar_path, encoding="utf-8") as f:
        rows = [line.rstrip("\n").split("\t") for line in f]
    opener = urllib.request.build_opener()
    opener.addheaders = [("Cookie", "; ".join(f"{r[5]}={r[6]}" for r in rows if len(r) == 7))]

    parser = Forms()
    parser.feed(opener.open(url).read().decode())
    form = next((f for f in parser.forms if f["fields"].get("form_id") == form_id), None)
    if form is None:
        print(f"form {form_id} not found on {url}")
        return 1
    data = {**form["fields"], **dict(o.split("=", 1) for o in overrides), "op": button}
    action = urllib.parse.urljoin(url, form["action"])
    page = opener.open(action, urllib.parse.urlencode(data).encode()).read().decode()
    # Themes nest the alert differently, so print the text that follows it.
    for part in page.split('role="alert"')[1:]:
        print(" ".join(re.sub(r"<[^>]*>", " ", part.partition(">")[2][:1500]).split())[:400])
    return 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
