"""Serves a folder on this computer only: serve.py DIR PORT. The browser asks again on every load, so a
rebuilt page is never mixed with an old one."""
import http.server
import sys


class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, ".wasm": "application/wasm", ".js": "text/javascript"}

    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=sys.argv[1], **kwargs)

    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()

    def log_message(self, *args):
        pass


try:
    with http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2])), Handler) as server:
        print(f"http://127.0.0.1:{sys.argv[2]}/  (Ctrl+C stops it)", flush=True)
        server.serve_forever()
except KeyboardInterrupt:
    pass
except OSError as e:
    sys.exit(f"web: port {sys.argv[2]}: {e.strerror}")
