import http.server
import json
import sys
import urllib.parse

CONFIG = sys.argv[1]
PORT_FILE = sys.argv[2]


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        with open(CONFIG, encoding="utf-8") as handle:
            config = json.load(handle)
        url = urllib.parse.urlparse(self.path)
        query = urllib.parse.parse_qs(url.query)
        page = int(query.get("page", ["1"])[0])
        parts = [part for part in url.path.split("/") if part]
        if config.get("fail"):
            return self.reply(500, {"message": "boom"})
        if parts[:1] != ["repos"] or len(parts) < 4:
            return self.reply(404, {"message": "not found"})
        rest = parts[3:]
        commits = config.get("commits", {})
        if rest[0] == "compare" and len(rest) == 2:
            if config.get("base") is None or rest[1] != f"{config['base']}...{config['sha']}":
                return self.reply(404, {"message": "unexpected compare"})
            listed = [{"sha": sha, "parents": [{"sha": parent} for parent in commits[sha].get("parents", [])]} for sha in config["range"]]
            return self.reply(200, {"commits": listed if page == 1 else []})
        if rest[0] == "commits" and len(rest) == 2:
            commit = commits.get(rest[1])
            if commit is None:
                return self.reply(404, {"message": "no commit"})
            body = {"sha": rest[1], "files": commit.get("files", [])}
            body["commit"] = {"tree": {"sha": commit.get("tree") or f"root-{rest[1]}"}}
            return self.reply(200, body)
        if rest[0] == "git" and len(rest) == 3 and rest[1] == "trees":
            if config.get("fail_trees"):
                return self.reply(500, {"message": "boom"})
            tree = config.get("trees", {}).get(rest[2])
            if tree is None:
                tree = [{"path": name, "type": "tree", "sha": f"{rest[2]}.{name}"} for name in ("docs", "modules", "core", "code", "infra")]
            return self.reply(200, {"sha": rest[2], "tree": tree})
        if rest[0] == "commits" and len(rest) == 3 and rest[2] == "pulls":
            commit = commits.get(rest[1])
            if commit is None:
                return self.reply(404, {"message": "no commit"})
            return self.reply(200, commit.get("pulls", []) if page == 1 else [])
        if rest[0] == "commits" and len(rest) == 3 and rest[2] == "check-runs":
            state = config.get("checks", {}).get(rest[1], {})
            runs = [{"name": name, "conclusion": conclusion} for name, conclusion in state.items()]
            return self.reply(200, {"check_runs": runs if page == 1 else []})
        if rest[0] == "pulls" and len(rest) == 3 and rest[2] == "files":
            files = config.get("pull_files", {}).get(rest[1])
            if files is None:
                return self.reply(404, {"message": "no pull"})
            return self.reply(200, files if page == 1 else [])
        return self.reply(404, {"message": "not found"})


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(PORT_FILE, "w", encoding="utf-8") as handle:
    handle.write(str(server.server_address[1]))
server.serve_forever()
