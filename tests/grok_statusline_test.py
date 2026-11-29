import io
import json
import runpy
import tempfile
import urllib.error
import urllib.request
from pathlib import Path
from unittest.mock import patch

statusline = Path(__file__).resolve().parents[1] / "grok" / "statusline.sh"
fetch_weekly = runpy.run_path(str(statusline))["fetch_weekly"]


class MockBillingResponse(urllib.request.HTTPSHandler):
    def __init__(self, status, headers=None):
        super().__init__()
        self.status = status
        self.headers = headers or {}
        self.opened = []

    def https_open(self, request):
        self.opened.append(request.full_url)
        body = io.BytesIO(b'{"config":{"creditUsagePercent":25}}')
        response = urllib.response.addinfourl(body, self.headers, request.full_url, self.status)
        response.msg = "mock response"
        return response


def fetch_with(response):
    build_opener = urllib.request.build_opener
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        auth, cache = root / "auth.json", root / "cache.json"
        auth.write_text('{"test":{"key":"test-token"}}')
        with (
            patch.dict(fetch_weekly.__globals__, AUTH=auth, CACHE=cache),
            patch("urllib.request.build_opener", side_effect=lambda *handlers: build_opener(response, *handlers)),
        ):
            try:
                fetch_weekly()
            except urllib.error.HTTPError as error:
                assert error.code == response.status
                assert not cache.exists()
            else:
                assert response.status == 200
                assert json.loads(cache.read_text())["percent"] == 25
    assert response.opened == [fetch_weekly.__globals__["URL"]]


fetch_with(MockBillingResponse(200))
fetch_with(MockBillingResponse(302, {"location": "https://billing.example.invalid/"}))
print("PASS: Grok billing updates the cache and refuses redirects")
