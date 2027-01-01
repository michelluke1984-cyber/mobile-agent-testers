"""A token bucket in front of the Gemini API, for the free tier's requests-per-minute limit.

Gemini CLI sends one HTTPS request per model turn, and it sends them in bursts: 14 turns in 36 s is 23 a minute,
and a free key allows 5 (gemini-3.8-flash) or 15 (gemini-3.5-flash-lite). The provider then answers 429 and the
CLI gives up, so a phone is lost halfway. This addon is the missing piece between the CLI and Google: it holds
every request until the bucket has a token, so the rate never reaches the limit, and it says what it did.

Run it with mitmdump and point the CLI at it:

    HTTPS_PROXY=http://127.0.0.1:8899 NODE_EXTRA_CA_CERTS=<confdir>/mitmproxy-ca-cert.pem \
      gemini -p "..." -o stream-json

GEMINI_PACER_RATE  requests a minute (default 12, under the free tier's 15)
GEMINI_PACER_BURST tokens that may be spent at once (default 1: strictly spaced, no burst)
"""
import os
import threading
import time

from mitmproxy import http

RATE = float(os.environ.get("GEMINI_PACER_RATE") or 12)
BURST = max(1.0, float(os.environ.get("GEMINI_PACER_BURST") or 1))
HOSTS = ("generativelanguage.googleapis.com", "cloudcode-pa.googleapis.com")


class Pacer:
    def __init__(self):
        self.lock = threading.Lock()
        self.tokens = BURST
        self.updated = time.monotonic()
        self.count = 0
        self.refused = 0
        self.started = time.monotonic()

    def _take(self):
        waited = 0.0
        while True:
            with self.lock:
                now = time.monotonic()
                self.tokens = min(BURST, self.tokens + (now - self.updated) * RATE / 60.0)
                self.updated = now
                if self.tokens >= 1:
                    self.tokens -= 1
                    self.count += 1
                    return self.count, waited
                wait = (1 - self.tokens) * 60.0 / RATE
            time.sleep(min(wait, 5))
            waited += min(wait, 5)

    def request(self, flow: http.HTTPFlow):
        if not any(h in flow.request.pretty_host for h in HOSTS):
            return
        n, waited = self._take()
        path = flow.request.path.split("?")[0]
        print("pacer: request %d %s %s%s (waited %.1f s, %.1f a minute)"
              % (n, flow.request.method, flow.request.pretty_host, path, waited, RATE), flush=True)

    def response(self, flow: http.HTTPFlow):
        code = flow.response.status_code if flow.response else 0
        if code in (429, 503):
            self.refused += 1
            print("pacer: the provider answered %d after %d requests, retry-after=%r"
                  % (code, self.count, flow.response.headers.get("retry-after", "")), flush=True)

    def done(self):
        print("pacer: %d requests in %.0f s, %d refused" % (self.count, time.monotonic() - self.started, self.refused),
              flush=True)


addons = [Pacer()]
