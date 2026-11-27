# Web zone: reads db_host AND the password file on every request.
import os, socket, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from common import connect, db_host

ZONE = os.environ.get("ZONE", "?")

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        if self.path == "/health":
            self._send(200, "ok\n"); return
        try:
            with connect() as c:
                n = c.execute("SELECT count(*) FROM notes").fetchone()[0]
            db = f"db=ok notes={n}"
        except Exception as e:
            db = f"db=DOWN ({type(e).__name__})"
        self._send(200, f"zone={ZONE} host={socket.gethostname()} {db} dbhost={db_host()} "
                        f"checked {time.strftime('%H:%M:%S')}\n")
    def _send(self, code, body):
        b = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

ThreadingHTTPServer(("0.0.0.0", 8000), H).serve_forever()
