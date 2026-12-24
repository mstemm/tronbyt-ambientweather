"""Tests the app against a fake Ambient Weather server.

LogicTest runs the app's source as Python, which Starlark is close enough to.
RenderTest runs the real app with Pixlet and is skipped if that is missing.
"""
import builtins
import json
import math
import re
import shutil
import subprocess
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from types import SimpleNamespace
from urllib.parse import parse_qs, urlsplit

ROOT = Path(__file__).resolve().parents[1]
STAR = ROOT / "ambient_weather.star"
FIXTURES = ROOT / "tests" / "fixtures"
NOW = 1588132080  # Tue 2020-04-28 23:48 in New York, two minutes after the fixtures' data
SLUG = "0123456789abcdef0123456789abcdef"


def load_app():
    store = {}
    app = {
        "type": lambda value: builtins.type(value).__name__,
        "math": SimpleNamespace(floor=math.floor, log=math.log),
        "json": SimpleNamespace(encode=json.dumps, decode=json.loads),
        "cache": SimpleNamespace(
            get=store.get, set=lambda key, value, ttl_seconds: store.update({key: value})),
    }
    source = re.sub(r"(?m)^load\(.*\)$", "", STAR.read_text())
    exec(compile(source, str(STAR), "exec"), app)
    return app


def device(name, lat=0, lon=0, slug=SLUG):
    return {"info": {"name": name, "slug": slug, "coords": {"coords": {"lat": lat, "lon": lon}}}}


class LogicTest(unittest.TestCase):
    def setUp(self):
        self.app = load_app()

    def test_fixed(self):
        fixed = self.app["fixed"]
        for value, places, want in [
            (78.5, 1, "78.5"), (29.906, 2, "29.91"), (0, 2, "0.00"), (-0.4, 1, "-0.4"),
            (-0.04, 1, "0.0"), (-12.34, 1, "-12.3"), (1.05, 2, "1.05"), (99.96, 1, "100.0"),
            (286.4, 0, "286"), (None, 1, "--.-"), (None, 0, "--"),
        ]:
            self.assertEqual(fixed(value, places), want)

    def test_fit_drops_decimals(self):
        fit = self.app["fit"]
        self.assertEqual([fit(7.8, 1, 3), fit(12.4, 1, 3), fit(112.6, 1, 3)], ["7.8", "12.4", "113"])
        self.assertEqual([fit(7.8, 1, 2), fit(12.4, 1, 2), fit(112.6, 1, 2)], ["7.8", "12", "113"])
        self.assertEqual([fit(12.34, 2, 4), fit(123.45, 2, 4)], ["12.34", "123.5"])

    def test_dew_point(self):
        dew_point = self.app["dew_point"]
        self.assertAlmostEqual(dew_point(70, 100), 70, places=3)
        self.assertAlmostEqual(dew_point(78.5, 58), 62.5, delta=0.3)
        self.assertIsNone(dew_point(70, 0))
        self.assertIsNone(dew_point(None, 50))

    def test_slug(self):
        slug_in = self.app["slug_in"]
        for value in (SLUG, "https://ambientweather.net/dashboard/" + SLUG, SLUG.upper() + "/?x=1"):
            self.assertEqual(slug_in(value), SLUG)
        self.assertIsNone(slug_in("My Weather Station"))
        self.assertIsNone(slug_in(""))

    def test_match(self):
        match = self.app["match"]
        homes = [device("Home Two"), device("home "), device(None)]
        self.assertIs(match(homes, " HOME"), homes[1])
        self.assertIs(match(homes, "two"), homes[0])
        self.assertIsNone(match(homes, "Cabin"))

    def test_match_prefers_nearest(self):
        same = [device("Home", lat=3), device("Home", lat=1)]
        got = self.app["match"](same, "home", lambda d: d["info"]["coords"]["coords"]["lat"])
        self.assertIs(got, same[1])

    def test_moon(self):
        slot = self.app["moon_slot"]
        for unix, want in [
            (1587945600, 1),  # 2020-04-27, waxing crescent
            (1588848300, 4),  # 2020-05-07 10:45 UTC, full
            (1590168000, 0),  # 2020-05-22, new
        ]:
            self.assertEqual(slot(unix), want)

    def test_forecast(self):
        forecast = self.app["forecast"]
        cases = [(None, 50, "partly"), (2, 50, "sunny"), (0, 50, "partly"), (-1, 50, "cloudy"),
                 (-2, 50, "rainy"), (-2, 20, "snowy"), (-2, None, "rainy"), (-5, 50, "stormy")]
        for trend, temp, want in cases:
            self.assertEqual(forecast(trend, temp), want)

    def test_trend_name(self):
        names = [self.app["trend_name"](t) for t in (None, 0, 0.6, -0.6, 0.7, -0.7)]
        self.assertEqual(names, [None, "steady", "steady", "steady", "rising", "falling"])

    def test_pressure_trend(self):
        trend = self.app["pressure_trend"]
        self.assertIsNone(trend("a", 30.0, 0))
        self.assertIsNone(trend("a", 29.9, 1800))
        self.assertAlmostEqual(trend("a", 29.9, 3 * 3600), -3.386, places=2)
        self.assertIsNone(trend("b", 29.9, 3 * 3600))  # stations are kept apart
        self.assertIsNone(trend("a", None, 3 * 3600))


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        url = urlsplit(self.path)
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        self.server.requests.append((url.path, query))
        status, body = 200, None
        if url.path == "/public":
            station = json.loads((FIXTURES / "account.json").read_text())[1]
            station["info"]["slug"] = SLUG
            for key in ("tempinf", "humidityin", "dewPoint"):
                del station["lastData"][key]
            if "public.slug" in query:
                found = query["public.slug"] == SLUG
            else:  # only the widest search reaches the station
                found = float(query["$publicBox[1][1]"]) - float(query["$publicBox[0][1]"]) > 0.5
            body = {"data": [station] if found else []}
        elif query.get("apiKey") != "good":
            status, body = 401, {"error": "apiKey-invalid"}
        else:
            body = json.loads((FIXTURES / (url.path[1:] + ".json")).read_text())
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


@unittest.skipUnless(shutil.which("pixlet"), "pixlet is not installed")
class RenderTest(unittest.TestCase):
    def setUp(self):
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.requests = []
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def render(self, account="account", big=True, now=NOW, **config):
        base = "http://127.0.0.1:%d/" % self.server.server_port
        config.update(public_url=base + "public", account_url=base + account, now=now)
        with tempfile.TemporaryDirectory() as folder:
            out = Path(folder) / "out.webp"
            command = ["pixlet", "render", str(STAR), "-o", str(out)] + (["-2"] if big else [])
            command += ["%s=%s" % item for item in config.items()]
            result = subprocess.run(command, capture_output=True, text=True, timeout=60)
            self.assertEqual(result.returncode, 0, result.stderr)
            return out.read_bytes()

    def test_keys_add_indoor_data(self):
        indoor = self.render(station="test station", api_key="good", app_key="x")
        self.assertEqual([path for path, _ in self.server.requests], ["/account"])
        public = self.render(station=SLUG)
        self.assertEqual(self.server.requests[-1], ("/public", {"public.slug": SLUG}))
        self.assertNotEqual(indoor, public)

    def test_name_and_location(self):
        location = '{"lat": "40.00123", "lng": "-100.00456"}'
        by_name = self.render(station="Test Station", location=location)
        self.assertEqual(len(self.server.requests), 4)  # three searches, then the station
        self.assertAlmostEqual(float(self.server.requests[0][1]["$publicBox[0][1]"]), 39.97)
        self.assertEqual(by_name, self.render(station=SLUG))

    def test_messages(self):
        images = [
            self.render(),
            self.render(station="Test Station"),
            self.render(station="Nowhere", location='{"lat": "40", "lng": "-100"}'),
            self.render(station="x", api_key="good"),
            self.render(station="x", api_key="bad", app_key="x"),
            self.render(station="x", api_key="good", app_key="x"),
            self.render(station="f" * 32),
        ]
        self.assertEqual(len(set(images)), len(images))

    def test_old_data_is_not_shown(self):
        keys = dict(api_key="good", app_key="x")
        later = NOW + 86400  # Cabin is an hour behind, so the clocks match
        self.assertEqual(self.render(station="Test", now=later, **keys),
                         self.render(station="Cabin", now=later + 3600, **keys))

    def test_extreme_and_missing_readings(self):
        self.render(account="extreme", api_key="good", app_key="x")
        self.render(station="Cabin", api_key="good", app_key="x")

    def test_small_display(self):
        keys = dict(api_key="good", app_key="x", big=False)
        images = [
            self.render(station="Test", **keys),
            self.render(station="Cabin", **keys),  # no wind or rain readings
            self.render(station="Test", now=NOW + 86400, **keys),
            self.render(account="extreme", **keys),
            self.render(big=False),
        ]
        self.assertEqual(len(set(images)), len(images))
        # Indoor data is not shown at this size, so keys make no difference.
        self.assertEqual(self.render(station=SLUG, big=False), images[0])


if __name__ == "__main__":
    unittest.main()
