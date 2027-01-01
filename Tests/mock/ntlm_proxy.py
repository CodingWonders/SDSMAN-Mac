#!/usr/bin/env python3
"""Asks for NTLM inside "Negotiate" in front of the mock server, as an SDS server does.

  ntlm_proxy.py --port N --upstream PORT [--mic]

From the Qt client. --mic is new: it sends a time, as Windows does, and checks the message integrity code.

Accounts: SDS\\admin with the password "admin", SDS\\reader with "reader". Like the real thing it signs in the connection
and not the request. The connections are counted, so that the test sees when an account is not asked for again.
"""
import argparse, base64, hashlib, hmac, http.client, json, os, struct
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PASSWORDS = {"admin": "admin", "reader": "reader"}


def md4(data):
    rot = lambda x, n: ((x << n) | (x >> (32 - n))) & 0xFFFFFFFF
    size = len(data) * 8
    data += b"\x80" + b"\0" * ((55 - len(data)) % 64) + struct.pack("<Q", size)
    state = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476]
    rounds = [(lambda x, y, z: (x & y) | (~x & z), 0, list(range(16)), (3, 7, 11, 19)),
              (lambda x, y, z: (x & y) | (x & z) | (y & z), 0x5A827999, [0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15], (3, 5, 9, 13)),
              (lambda x, y, z: x ^ y ^ z, 0x6ED9EBA1, [0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15], (3, 9, 11, 15))]
    for at in range(0, len(data), 64):
        words, now = struct.unpack("<16I", data[at:at + 64]), list(state)
        for f, k, order, shifts in rounds:
            for i, w in enumerate(order):
                a, b, c, d = now
                now = [d, rot((a + f(b, c, d) + words[w] + k) & 0xFFFFFFFF, shifts[i % 4]), b, c]
        state = [(x + y) & 0xFFFFFFFF for x, y in zip(state, now)]
    return struct.pack("<4I", *state)


assert md4(b"abc").hex() == "a448017aaf21d8525fc10ae87aa6729d"


def check(message, challenge, before=b""):
    """The account of an AUTHENTICATE message, or None."""
    part = lambda at: (lambda n, _, o: message[o:o + n])(*struct.unpack_from("<HHI", message, at))
    nt, domain, user = part(20), part(28).decode("utf-16le"), part(36).decode("utf-16le")
    password = PASSWORDS.get(user.lower())
    if password is None or len(nt) < 24 or domain.upper() not in ("SDS", ""):
        return None
    key = hmac.new(md4(password.encode("utf-16le")), (user.upper() + domain).encode("utf-16le"), hashlib.md5).digest()
    if options.mic:
        code = hmac.new(hmac.new(key, nt[:16], hashlib.md5).digest(), before + message[:72] + b"\0" * 16 + message[88:], hashlib.md5).digest()
        if not hmac.compare_digest(code, message[72:88]): return None
    return user.lower() if hmac.compare_digest(hmac.new(key, challenge + nt[16:], hashlib.md5).digest(), nt[:16]) else None


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    account = challenge = cookie = None

    def log_message(self, *args): pass

    def answer(self, status, body=b"", headers=()):
        self.send_response(status)
        for name, value in headers: self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        kind, _, token = (self.headers.get("Authorization") or "").partition(" ")
        message = base64.b64decode(token) if kind == "Negotiate" else b""
        if message.startswith(b"NTLMSSP\0\1"):
            self.challenge = os.urandom(8)
            info = b"".join(struct.pack("<HH", i, len(t.encode("utf-16le"))) + t.encode("utf-16le") for i, t in ((2, "SDS"), (1, "MOCK"))) + (struct.pack("<HHQ", 7, 8, 133_000_000_000_000_000) if options.mic else b"") + b"\0\0\0\0"
            name = "SDS".encode("utf-16le")
            answer = b"NTLMSSP\0" + struct.pack("<IHHII", 2, len(name), len(name), 56, 0xA2898205) + self.challenge + b"\0" * 8 + struct.pack("<HHI", len(info), len(info), 56 + len(name)) + b"\x0a\0\0\0\0\0\0\x0f" + name + info
            self.before = message + answer
            return self.answer(401, headers=[("WWW-Authenticate", "Negotiate " + base64.b64encode(answer).decode())])
        if message.startswith(b"NTLMSSP\0\3") and self.challenge:
            self.account, self.challenge = check(message, self.challenge, self.before), None
            print("sign-in", self.account, flush=True)
            if self.account:
                upstream = http.client.HTTPConnection("127.0.0.1", options.upstream)
                upstream.request("POST", "/api/auth/login", json.dumps(dict(userName=self.account, password=PASSWORDS[self.account])), {"X-SDS-Request": "1", "Content-Type": "application/json"})
                self.cookie = upstream.getresponse().getheader("Set-Cookie").split(";")[0]
        if not self.account:
            return self.answer(401, headers=[("WWW-Authenticate", "Negotiate")])
        upstream = http.client.HTTPConnection("127.0.0.1", options.upstream)
        headers = {k: v for k, v in self.headers.items() if k.lower() not in ("authorization", "host", "connection")}
        upstream.request(self.command, self.path, body, dict(headers, Cookie=self.cookie))
        r = upstream.getresponse()
        self.answer(r.status, r.read(), [(k, v) for k, v in r.getheaders() if k.lower() in ("content-type",)])

    do_POST = do_PUT = do_PATCH = do_DELETE = do_GET


parser = argparse.ArgumentParser()
parser.add_argument("--port", type=int, required=True)
parser.add_argument("--upstream", type=int, required=True)
parser.add_argument("--mic", action="store_true")
options = parser.parse_args()
ThreadingHTTPServer(("127.0.0.1", options.port), Handler).serve_forever()
