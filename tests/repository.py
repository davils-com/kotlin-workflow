"""A Maven release repository for the tests of the staged upload.

Serves the directory <root>: GET reads a file, a directory answers 200 while it exists. PUT stores a
file and, as a release repository, refuses with 409 to overwrite one, except maven-metadata.xml and
its checksums; with KW_STUB_SNAPSHOTS=true it takes every file again, as a snapshot repository. Anyone may read; with a token every upload has to carry it as Basic authentication,
else 401.

Faults are planted as files: <root>/.faults/<path with / as _> holds one of
  reset             store the file, then drop the connection without an answer
  truncate          store the first half of the file, then drop the connection
  fail <n>          answer 503 to the first n uploads of the file, then store it
The fault of a file is used up by the upload it breaks.

Every request is appended to <root>/.requests as "<method> <path>".

Usage: python3 -I repository.py <root> <port file> [<user:password>]
"""

import base64
import http.server
import os
import socket
import sys

root = os.path.abspath(sys.argv[1])
port_file = sys.argv[2]
token = sys.argv[3] if len(sys.argv) > 3 else ""
snapshots = os.environ.get("KW_STUB_SNAPSHOTS", "") == "true"


def overwritable(path):
    return os.path.basename(path).startswith("maven-metadata.xml")


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *arguments):
        pass

    def record(self):
        with open(os.path.join(root, ".requests"), "a", encoding="utf-8") as handle:
            handle.write("%s %s\n" % (self.command, self.path))

    def target(self):
        return os.path.join(root, *[part for part in self.path.split("?")[0].split("/") if part])

    def authorized(self):
        if not token:
            return True
        expected = "Basic " + base64.b64encode(token.encode("utf-8")).decode("ascii")
        if self.headers.get("Authorization") == expected:
            return True
        self.answer(401)
        return False

    def answer(self, status, body=b""):
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def drop(self):
        self.close_connection = True
        try:
            self.connection.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass

    def do_GET(self):
        self.record()
        path = self.target()
        if os.path.isfile(path):
            with open(path, "rb") as handle:
                self.answer(200, handle.read())
        elif os.path.isdir(path):
            self.answer(200, "\n".join(sorted(os.listdir(path))).encode("utf-8"))
        else:
            self.answer(404)

    def do_PUT(self):
        self.record()
        body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        if not self.authorized():
            return
        path = self.target()
        relative = os.path.relpath(path, root).replace(os.sep, "/")
        fault_file = os.path.join(root, ".faults", relative.replace("/", "_"))
        fault = ""
        if os.path.exists(fault_file):
            with open(fault_file, encoding="utf-8") as handle:
                fault = handle.read().strip()
        if fault.startswith("fail"):
            remaining = int(fault.split()[1])
            if remaining > 0:
                with open(fault_file, "w", encoding="utf-8") as handle:
                    handle.write("fail %d" % (remaining - 1))
                self.answer(503)
                return
            os.unlink(fault_file)
            fault = ""
        if os.path.exists(path) and not snapshots and not overwritable(path):
            self.answer(409)
            return
        os.makedirs(os.path.dirname(path), exist_ok=True)
        if fault == "truncate":
            body = body[: len(body) // 2]
        with open(path, "wb") as handle:
            handle.write(body)
        if fault in ("reset", "truncate"):
            os.unlink(fault_file)
            self.drop()
            return
        self.answer(201)


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(port_file + ".tmp", "w", encoding="utf-8") as handle:
    handle.write(str(server.server_address[1]))
os.replace(port_file + ".tmp", port_file)
server.serve_forever()
