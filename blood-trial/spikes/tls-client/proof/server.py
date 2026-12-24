"""TLS test server: picks a certificate by SNI name, and misbehaves by path. Logs each request."""
import gzip, http.server, ssl, sys, threading, time, os
here = os.path.dirname(os.path.abspath(__file__)); certs = os.path.join(here, "certs")
base = int(sys.argv[1]); counts = {}; lock = threading.Lock()
def ctx(name, suite=None, only12=False):
    c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(f"{certs}/{name}.pem", f"{certs}/{name}.key")
    if only12: c.maximum_version = ssl.TLSVersion.TLSv1_2
    if suite: c.set_ciphersuites(suite)
    return c
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a): pass
    def reply(self, code, body=b"", **h):
        self.send_response(code)
        for k, v in h.items(): self.send_header(k.replace("_", "-"), v)
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        with lock: counts[self.path] = n = counts.get(self.path, 0) + 1
        print(f"{time.time():.3f} {self.path} #{n}", flush=True)
        p = self.path
        if p == "/flaky": return self.reply(503 if n < 3 else 200, b"third time lucky")
        if p == "/down": return self.reply(503)
        if p == "/busy": return self.reply(429, Retry_After="1") if n == 1 else self.reply(200, b"after a wait")
        if p == "/slow": time.sleep(3); return self.reply(200, b"late")
        if p == "/stall":
            self.send_response(200); self.send_header("Content-Length", "10"); self.end_headers(); self.wfile.write(b"abc"); self.wfile.flush(); time.sleep(3); return
        if p == "/cut":
            self.send_response(200); self.send_header("Content-Length", "10"); self.end_headers(); self.wfile.write(b"abc"); self.wfile.flush(); self.close_connection = True; return
        if p == "/gzip": return self.reply(200, gzip.compress(b"squeezed " * 1000), Content_Encoding="gzip")
        if p == "/badgzip": return self.reply(200, gzip.compress(b"squeezed " * 1000)[:-6], Content_Encoding="gzip")
        if p == "/loop": return self.reply(302, Location="/loop")
        if p == "/downgrade": return self.reply(302, Location="http://good.test/")
        c = self.connection.cipher(); self.reply(200, f"{c[1]} {c[0]}".encode())
def serve(port, context):
    s = http.server.ThreadingHTTPServer(("127.0.0.1", port), H); s.daemon_threads = True
    s.handle_error = lambda *a: print("handshake refused by client:", repr(sys.exc_info()[1]), flush=True)
    get = s.get_request
    def wrapped():
        conn, addr = get(); conn.settimeout(10); return context.wrap_socket(conn, server_side=True, do_handshake_on_connect=False), addr
    s.get_request = wrapped; threading.Thread(target=s.serve_forever, daemon=True).start()
main = ctx("good"); named = {n + ".test": ctx(n) for n in ["good", "expired", "future", "wrong", "untrusted"]}
main.sni_callback = lambda sock, name, c: setattr(sock, "context", named.get(name, main))
serve(base, main); serve(base + 1, ctx("good", only12=True))
for i, suite in enumerate(["TLS_AES_128_GCM_SHA256", "TLS_AES_256_GCM_SHA384", "TLS_CHACHA20_POLY1305_SHA256"]): serve(base + 2 + i, ctx("good", suite))
print("ready", flush=True); threading.Event().wait()
