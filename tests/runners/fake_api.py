import http.server
import json
import sys
import time
import urllib.parse

CONFIG = sys.argv[1]
PORT_FILE = sys.argv[2]
HITS = sys.argv[3]
PAGE_SIZE = 100


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body, headers=None):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        with open(HITS, "a", encoding="utf-8") as handle:
            handle.write(self.path + "\n")
        with open(CONFIG, encoding="utf-8") as handle:
            config = json.load(handle)
        if config.get("hang"):
            time.sleep(float(config["hang"]))
            return self.reply(200, {"total_count": 0, "runners": []})
        if config.get("status"):
            return self.reply(config["status"], {"message": "failure"})
        url = urllib.parse.urlparse(self.path)
        query = urllib.parse.parse_qs(url.query)
        page = int(query.get("page", ["1"])[0])
        parts = [part for part in url.path.split("/") if part]
        if parts != ["orgs", "brazza-tech", "actions", "runners"]:
            return self.reply(404, {"message": "not found"})
        if self.headers.get("Authorization") not in ("Bearer tok", "token tok"):
            return self.reply(401, {"message": "bad credentials"})
        runners = config.get("runners", [])
        chunk = runners[(page - 1) * PAGE_SIZE:page * PAGE_SIZE]
        headers = {}
        if page * PAGE_SIZE < len(runners):
            host = self.headers.get("Host")
            headers["Link"] = f'<http://{host}{url.path}?per_page={PAGE_SIZE}&page={page + 1}>; rel="next"'
        return self.reply(200, {"total_count": len(runners), "runners": chunk}, headers)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(PORT_FILE, "w", encoding="utf-8") as handle:
    handle.write(str(server.server_address[1]))
server.serve_forever()
