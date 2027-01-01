"""Stands in for the language model, where none is installed.

It answers as Ollama does, and quotes the first sentence about Kenya that it was given. It does not
understand anything. Every prompt is kept, so that the smoke test can look for what no model
should have got.
"""

import json
import re
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

PROMPTS = Path("/tmp/prompts")


class Model(BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        self._send({"version": "0"})

    def do_POST(self) -> None:
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        prompt = request["messages"][-1]["content"]
        with PROMPTS.open("a", encoding="utf-8") as file:
            file.write(prompt + "\n\n")
        found = re.search(r"^Kenya.*$", prompt, re.MULTILINE)
        statements = [{"source": 1, "quote": found[0], "text": found[0]}] if found else []
        self._send(
            {
                "message": {"role": "assistant", "content": json.dumps({"statements": statements})},
                "done_reason": "stop",
                "prompt_eval_count": 1,
                "eval_count": 1,
                "total_duration": 1,
            }
        )

    def _send(self, content: object) -> None:
        body = json.dumps(content).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


PROMPTS.touch()
HTTPServer(("", 11434), Model).serve_forever()
