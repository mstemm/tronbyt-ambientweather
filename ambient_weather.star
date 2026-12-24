"""
Applet: Ambient Weather
Summary: WS-2902 weather console
Description: Shows an ambientweather.net station in the style of the WS-2902D console, with a shorter version for 64x32 displays.
Author: mstemm
"""

load("cache.star", "cache")
load("encoding/json.star", "json")
load("http.star", "http")
load("math.star", "math")
load("render.star", "canvas", "render")
load("schema.star", "schema")
load("time.star", "time")

# The public website's own (undocumented) API: outdoor data, no credentials.
PUBLIC_URL = "https://lightning.ambientweather.net/devices"

# The documented API: needs both keys, and includes indoor data.
ACCOUNT_URL = "https://rt.ambientweather.net/v1/devices"

DATA_TTL = 60  # stations report about once a minute
SEARCH_TTL = 600
SLUG_TTL = 86400
MAX_AGE = 1800  # older readings are shown as dashes, like a lost sensor

# Half-widths in degrees of the areas searched for a station name. The API
# returns at most 300 stations per search, so start close to the location.
SEARCH_RADII = [0.03, 0.1, 0.3]

YELLOW = "#fd5"
WHITE = "#fff"
BLUE = "#3af"
ORANGE = "#f71"
LINE = "#666"
RING = "#777"
DIM = "#999"
RED = "#f22"
FONT = "CG-pixel-3x5-mono"

# ---------------------------------------------------------------- drawing

def at(x, y, child):
    return render.Padding(pad = (x, y, 0, 0), child = child)

def rect(x, y, w, h, color):
    return at(x, y, render.Box(width = w, height = h, color = color))

def text(x, y, content, color):
    return at(x, y, render.Text(content, font = FONT, color = color))

def label(x, y, content, color):
    """Panel title, inset by a pixel. Returns a list of widgets."""
    return [text(x + 1, y + 1, content, color)]

def bitmap(x, y, rows, colors):
    """Draws rows of characters; characters missing from colors are transparent."""
    out = []
    for dy, row in enumerate(rows):
        start = 0
        for i in range(1, len(row) + 1):
            if i == len(row) or row[i] != row[start]:
                if row[start] in colors:
                    out.append(rect(x + start, y + dy, i - start, 1, colors[row[start]]))
                start = i
    return out

# Lit segments: top, upper left, upper right, middle, lower left, lower right, bottom
SEGMENTS = {
    "0": "abcefg",
    "1": "cf",
    "2": "acdeg",
    "3": "acdfg",
    "4": "bcdf",
    "5": "abdfg",
    "6": "abdefg",
    "7": "acf",
    "8": "abcdefg",
    "9": "abcdfg",
    "-": "d",
}

def digit(x, y, char, w, h, t, color):
    mid = (h - t) // 2
    right = x + w - t
    boxes = {
        "a": (x, y, w, t),
        "b": (x, y, t, mid + t),
        "c": (right, y, t, mid + t),
        "d": (x, y + mid, w, t),
        "e": (x, y + mid, t, h - mid),
        "f": (right, y + mid, t, h - mid),
        "g": (x, y + h - t, w, t),
    }
    return [rect(b[0], b[1], b[2], b[3], color) for b in [boxes[s] for s in chars(SEGMENTS[char])]]

def chars(value):
    return [value[i] for i in range(len(value))]

def number_width(value, w, t):
    return sum_of([t if c in ".:" else w for c in chars(value)]) + len(value) - 1

def sum_of(values):
    total = 0
    for v in values:
        total += v
    return total

def number(right, y, value, w, h, t, color):
    """Seven-segment number whose last pixel column is `right`."""
    x = right + 1 - number_width(value, w, t)
    out = []
    for c in chars(value):
        if c == ".":
            out.append(rect(x, y + h - t, t, t, color))
            x += t + 1
        elif c == ":":
            out.append(rect(x, y + h // 3 - t // 2, t, t, color))
            out.append(rect(x, y + h - h // 3 - t // 2, t, t, color))
            x += t + 1
        else:
            out.extend(digit(x, y, c, w, h, t, color))
            x += w + 1
    return out

DEGREE_F = ["##.###", "##.#..", "...##.", "...#..", "...#.."]
PERCENT = ["#...#", "...#.", "..#..", ".#...", "#...#"]
WATTS = ["#.#..#.....##", "#.#..#.###.##", "###.#..###...", "###.#..#.#..."]
WIFI = [".#####.", "#.....#", "..###..", ".#...#.", "...#..."]

# ---------------------------------------------------------------- formatting

def fixed(value, places):
    """Formats a number with a fixed number of decimals; None becomes dashes."""
    if value == None:
        return "--" + ("." + "-" * places if places else "")
    scale = 1
    for _ in range(places):
        scale *= 10
    n = int(math.floor(abs(value) * scale + 0.5))
    sign = "-" if value < 0 and n > 0 else ""
    if not places:
        return sign + str(n)
    fraction = str(n % scale)
    return "%s%d.%s%s" % (sign, n // scale, "0" * (places - len(fraction)), fraction)

def fit(value, places, digits):
    """Like fixed, but drops decimals until at most `digits` digits are left."""
    for p in range(places, -1, -1):
        out = fixed(value, p)
        if len(out.replace(".", "")) <= digits:
            return out
    return fixed(value, 0)

def reading(data, key):
    """Returns a numeric reading, or None if the station does not report it."""
    value = data.get(key)
    return float(value) if type(value) in ("int", "float") else None

def dew_point(temp_f, humidity):
    if temp_f == None or not humidity or humidity <= 0:
        return None
    c = (temp_f - 32) / 1.8
    g = math.log(humidity / 100.0) + 17.625 * c / (243.04 + c)
    return 243.04 * g / (17.625 - g) * 1.8 + 32

# ---------------------------------------------------------------- panels

def ring(cx, cy, r):
    points = {}
    for i in range(0, 360, 3):
        a = math.radians(i)
        points[(int(math.round(cx + r * math.sin(a))), int(math.round(cy - r * math.cos(a))))] = True
    return [rect(p[0], p[1], 1, 1, RING) for p in points]

def wind_arrow(cx, cy, r, length, direction):
    """Arrowhead on the ring where the wind comes from, pointing inward."""
    a = math.radians(direction)
    sin, cos = math.sin(a), math.cos(a)
    out = []
    for dy in range(-r - 1, r + 1):
        for dx in range(-r - 1, r + 2):
            along = dx * sin - dy * cos
            across = abs(dx * cos + dy * sin)
            behind_tip = along - (r - length)
            if behind_tip >= -0.3 and along <= r + 0.8 and across <= behind_tip * 0.5 + 0.3:
                out.append(rect(cx + dx, cy + dy, 1, 1, YELLOW))
    return out

def wind_panel(data):
    cx, cy, r = 19, 23, 15
    out = label(0, 0, "WIND", YELLOW)
    out.extend(ring(cx, cy, r))
    out.append(text(cx - 5, cy - 7, "MPH", YELLOW))

    direction = reading(data, "winddir")
    for angle, x, y, name in [(0, -1, -13, "N"), (90, 11, -2, "E"), (180, -1, 9, "S"), (270, -13, -2, "W")]:
        # Leave out the letter that the arrowhead would cover.
        if direction == None or abs((direction - angle + 180) % 360 - 180) > 25:
            out.append(text(cx + x, cy + y, name, DIM))

    speed = fit(reading(data, "windspeedmph"), 1, 3)
    width = number_width(speed, 4, 1)
    out.extend(number(cx + width // 2, cy, speed, 4, 8, 1, YELLOW))
    if direction != None:
        out.extend(wind_arrow(cx, cy, r, 6, direction))
    return out

def big_temperature(right, y, value, color):
    """Large whole degrees with a small decimal under the unit."""
    whole, tenth = fixed(value, 1).split(".")
    x = right - 7  # left edge of the decimal point
    out = bitmap(right - 5, y, DEGREE_F, {"#": color})
    out.append(rect(x, y + 10, 2, 2, color))
    out.extend(number(right, y + 6, tenth, 4, 6, 1, color))
    minus = value != None and whole.startswith("-")
    digits = whole[1:] if minus else whole
    out.extend(number(x - 2, y, digits, 6, 12, 2, color))
    if minus:
        out.append(rect(x - 2 - number_width(digits, 6, 2) - 4, y + 5, 4, 2, color))
    return out

def outdoor_panel(data):
    out = label(38, 0, "OUTDOOR", WHITE)
    out.extend(big_temperature(66, 10, reading(data, "tempf"), WHITE))
    out.extend(number(59, 27, fixed(reading(data, "humidity"), 0), 6, 10, 2, WHITE))
    out.extend(bitmap(62, 32, PERCENT, {"#": WHITE}))
    return out

def rain_panel(data):
    out = label(0, 41, "RAIN", BLUE)
    out.append(text(29, 42, "IN", BLUE))
    out.extend(number(35, 48, fit(reading(data, "dailyrainin"), 2, 4), 6, 10, 2, BLUE))
    out.append(text(1, 59, "DAILY", BLUE))
    return out

def small_temperature(y, value, color):
    return (number(59, y, fixed(value, 1), 4, 7, 1, color) +
            bitmap(61, y, DEGREE_F, {"#": color}))

def indoor_panel(data):
    out = label(38, 41, "INDOOR", ORANGE)
    out.extend(small_temperature(49, reading(data, "tempinf"), ORANGE))
    out.extend(number(59, 57, fixed(reading(data, "humidityin"), 0), 4, 7, 1, ORANGE))
    out.extend(bitmap(61, 59, PERCENT, {"#": ORANGE}))
    return out

def feels_panel(data):
    """Stands in for the indoor panel, which needs an API key."""
    temp = reading(data, "tempf")
    feels = reading(data, "feelsLike")
    dew = reading(data, "dewPoint")
    if dew == None:
        dew = dew_point(temp, reading(data, "humidity"))
    out = label(38, 41, "FEELS", WHITE)
    out.extend(small_temperature(49, feels if feels != None else temp, WHITE))
    out.append(text(39, 58, "DP", DIM))
    out.extend(number(66, 57, fixed(dew, 1), 4, 7, 1, WHITE))
    return out

def clock_panel(now, fresh):
    hour = now.hour % 12 or 12
    out = [text(70, 0, "PM" if now.hour >= 12 else "AM", YELLOW)]
    out.extend(bitmap(96, 0, WIFI, {"#": YELLOW if fresh else RED}))
    out.append(text(116, 0, now.format("Mon").upper(), YELLOW))
    out.extend(number(99, 6, "%d:%s" % (hour, now.format("04")), 6, 9, 1, YELLOW))
    out.extend(number(126, 8, "%d.%d" % (now.month, now.day), 4, 7, 1, YELLOW))
    return out

SYNODIC_MONTH = 29.530588853 * 86400
NEW_MOON = 947182440  # 2000-01-06 18:14 UTC

def moon_slot(unix):
    """Phase as eighths of a cycle: 0 new, 2 first quarter, 4 full, 6 last quarter."""
    phase = ((unix - NEW_MOON) % SYNODIC_MONTH) / SYNODIC_MONTH
    return int(phase * 8 + 0.5) % 8

MOON_ROWS = [2, 3, 3, 3, 2]  # half-widths of rows 1 to 5; rows 0 and 6 are 1

def moon_panel(unix, southern):
    slot = moon_slot(unix)
    x0 = 70 + slot * 7

    # Column (of -3..3) where the shadow ends, on the waxing half of the cycle.
    lit_from = [9, 2, 0, -1, -9, -1, 0, 2][slot]
    from_right = (slot < 4) != southern
    out = []
    for y, half in enumerate([1] + MOON_ROWS + [1]):
        for dx in range(-half, half + 1):
            lit = (dx if from_right else -dx) >= lit_from
            out.append(rect(x0 + 3 + dx, 17 + y, 1, 1, "#dde" if lit else "#334"))
    return out

CLOUD = [
    "......####......",
    "....########....",
    "...##########...",
    ".#############..",
    "###############.",
    "################",
    ".##############.",
]
SUN = [
    "......#......",
    ".#....#....#.",
    "..#.......#..",
    "....#####....",
    "...#######...",
    "...#######...",
    "##.#######.##",
    "...#######...",
    "...#######...",
    "....#####....",
    "..#.......#..",
    ".#....#....#.",
    "......#......",
]
SMALL_SUN = [
    "...#...",
    ".#...#.",
    "..###..",
    "#.###.#",
    "..###..",
    ".#...#.",
    "...#...",
]
RAIN = ["..#...#...#...", ".#...#...#...."]
BOLT = ["...##", "..##.", ".####", "..##.", ".##..", ".#..."]
SNOW = ["#.#...#.#...#.#", ".#.....#.....#.", "#.#...#.#...#.#"]

def forecast_icon(kind):
    x, y = 75, 34
    if kind == "sunny":
        return bitmap(x + 1, 34, SUN, {"#": YELLOW})
    cloud = bitmap(x, y + 1, CLOUD, {"#": "#ddd" if kind in ("partly", "cloudy") else "#999"})
    if kind == "partly":
        return bitmap(x + 9, y - 1, SMALL_SUN, {"#": YELLOW}) + bitmap(x, y + 4, CLOUD, {"#": "#ddd"})
    if kind == "cloudy":
        return bitmap(x + 4, y, CLOUD, {"#": "#777"}) + bitmap(x, y + 4, CLOUD, {"#": "#ddd"})
    if kind == "rainy":
        return cloud + bitmap(x + 1, y + 9, RAIN, {"#": BLUE})
    if kind == "stormy":
        return cloud + bitmap(x + 5, y + 7, BOLT, {"#": YELLOW})
    return cloud + bitmap(x, y + 9, SNOW, {"#": WHITE})

def forecast(trend, temp_f):
    """The console's own rule: the icon follows the change in pressure.

    Args:
      trend: change in hPa over three hours, or None while still learning.
      temp_f: outdoor temperature, which separates snow from rain.

    Returns:
      One of sunny, partly, cloudy, rainy, stormy and snowy.
    """
    if trend == None:
        return "partly"  # what the console shows after power-up
    if trend >= 1.5:
        return "sunny"
    if trend > -0.5:
        return "partly"
    if trend > -1.5:
        return "cloudy"
    if temp_f != None and temp_f < 32:
        return "snowy"
    return "rainy" if trend > -4 else "stormy"

def pressure_panel(data, trend):
    out = label(69, 25, "FCST", WHITE) + label(95, 25, "PRESSURE", WHITE)
    out.extend(forecast_icon(forecast(trend, reading(data, "tempf"))))

    # Change scale: one tick per hPa, rising above and falling below the middle.
    for i in range(7):
        out.append(rect(97 if i in (0, 3, 6) else 98, 34 + 2 * i, 3 if i in (0, 3, 6) else 2, 1, DIM))
    if trend != None:
        y = 40 - int(math.round(2 * max(-3, min(3, trend))))
        out.append(rect(101, y, 2, 1, WHITE))
    out.append(at(112, 33, render.Text("inHg", font = "tom-thumb", color = DIM)))
    out.extend(number(126, 40, fixed(reading(data, "baromrelin"), 2), 4, 7, 1, WHITE))
    return out

def uv_level(uv):
    for limit, name in [(3, "LOW"), (6, "MOD"), (8, "HI"), (11, "VHI")]:
        if uv < limit:
            return name
    return "EXT"

def sun_panel(data):
    uv = reading(data, "uv")
    out = label(69, 49, "UVI", WHITE) + label(93, 49, "LIGHT", WHITE)
    out.extend(number(78, 57, fixed(uv, 0), 4, 7, 1, WHITE))
    if uv != None:
        out.append(text(80, 58, uv_level(uv), DIM))
    out.extend(bitmap(115, 51, WATTS, {"#": DIM}))
    out.extend(number(126, 57, fixed(reading(data, "solarradiation"), 0), 5, 7, 1, WHITE))
    return out

def dividers():
    return [
        rect(37, 0, 1, 64, LINE),
        rect(67, 0, 1, 64, LINE),
        rect(0, 39, 68, 1, LINE),
        rect(67, 15, 61, 1, LINE),
        rect(67, 24, 61, 1, LINE),
        rect(67, 48, 61, 1, LINE),
        rect(91, 48, 1, 16, LINE),
    ]

DROP = [".#.", ".#.", "###", "###", ".#."]

# Changes of less than 0.7 hPa (0.02 inHg) in three hours count as steady.
STEADY = 0.7
TREND_ICONS = {
    "rising": (["...#...", "..###..", ".#.#.#.", "...#...", "...#...", "...#...", "...#..."], "#3d5"),
    "falling": (["...#...", "...#...", "...#...", "...#...", ".#.#.#.", "..###..", "...#..."], RED),
    "steady": ([".......", "....#..", ".....#.", "#######", ".....#.", "....#..", "......."], DIM),
}

def trend_name(trend):
    if trend == None:
        return None  # still learning
    if abs(trend) < STEADY:
        return "steady"
    return "rising" if trend > 0 else "falling"

def small_console(data, trend):
    """The 64x32 layout: wind, rain, pressure and outdoor readings only."""
    out = [
        rect(22, 0, 1, 32, LINE),
        rect(0, 22, 22, 1, LINE),
        rect(22, 8, 42, 1, LINE),
    ]

    # Wind: whole numbers from 10 mph, to leave room for the arrowhead
    cx, cy, r = 10, 10, 10
    out.extend(ring(cx, cy, r))
    speed = fit(reading(data, "windspeedmph"), 1, 2)
    out.extend(number(cx + number_width(speed, 3, 1) // 2, cy - 2, speed, 3, 5, 1, YELLOW))
    direction = reading(data, "winddir")
    if direction != None:
        out.extend(wind_arrow(cx, cy, r, 4, direction))

    # Rain today
    out.extend(bitmap(0, 25, DROP, {"#": BLUE}))
    out.extend(number(20, 24, fit(reading(data, "dailyrainin"), 2, 3), 4, 7, 1, BLUE))

    # Pressure, and whether it is rising, falling or steady
    out.extend(number(48, 0, fixed(reading(data, "baromrelin"), 2), 4, 7, 1, YELLOW))
    name = trend_name(trend)
    if name:
        rows, color = TREND_ICONS[name]
        out.extend(bitmap(53, 0, rows, {"#": color}))

    # Outdoor temperature and humidity
    out.extend(big_temperature(57, 10, reading(data, "tempf"), WHITE))
    out.extend(number(48, 24, fixed(reading(data, "humidity"), 0), 5, 7, 1, WHITE))
    out.extend(bitmap(51, 25, PERCENT, {"#": WHITE}))
    return render.Root(child = render.Stack(children = out))

def console(station, now):
    data = station["data"]
    updated = reading(data, "dateutc")
    fresh = updated != None and now.unix - updated / 1000 < MAX_AGE
    if not fresh:
        data = {}
    trend = pressure_trend(station["id"], reading(data, "baromrelin"), now.unix)
    if not is_large():
        return small_console(data, trend)
    children = dividers()
    children.extend(wind_panel(data))
    children.extend(outdoor_panel(data))
    children.extend(rain_panel(data))
    children.extend(indoor_panel(data) if station["indoor"] else feels_panel(data))
    children.extend(clock_panel(now, fresh))
    children.extend(moon_panel(now.unix, station["southern"]))
    children.extend(pressure_panel(data, trend))
    children.extend(sun_panel(data))
    return render.Root(child = render.Stack(children = children))

def is_large():
    return canvas.width() >= 128 and canvas.height() >= 64

def message(content):
    font = "tb-8" if is_large() else "tom-thumb"
    return render.Root(
        child = render.Box(
            child = render.WrappedText(content = content, font = font, color = YELLOW, align = "center"),
        ),
    )

# ---------------------------------------------------------------- data

def pressure_trend(station_id, pressure, now):
    """Returns the change in hPa per three hours, or None until an hour is known.

    The API has no pressure history without extra requests, so the app keeps its
    own samples in the cache, about 15 minutes apart.
    """
    key = "pressure:" + station_id
    samples = json.decode(cache.get(key) or "[]")
    samples = [s for s in samples if now - s[0] <= 3 * 3600 and now >= s[0]]
    if pressure == None:
        return None
    if not samples or now - samples[-1][0] >= 900:
        samples.append([now, pressure])
        cache.set(key, json.encode(samples), ttl_seconds = 3 * 3600)
    age = now - samples[0][0]
    if age < 3600:
        return None
    return (pressure - samples[0][1]) * 33.8639 * 3 * 3600 / age

def normalize(name):
    return " ".join(name.lower().split())

def info_of(device):
    return device.get("info") or {}

def name_of(device):
    return normalize(info_of(device).get("name") or "")

def coords_of(device):
    outer = info_of(device).get("coords") or {}
    return outer.get("coords") or {}

def match(devices, name, distance = lambda device: 0):
    """Finds a device by name: an exact match first, then a partial one."""
    wanted = normalize(name)
    for test in (lambda n: n == wanted, lambda n: wanted in n):
        found = [d for d in devices if test(name_of(d))]
        if found:
            return sorted(found, key = distance)[0]
    return None

def slug_in(value):
    """Returns the ID from a shared dashboard link (or the bare ID), or None."""
    last = value.strip().split("?")[0].split("#")[0].rstrip("/").split("/")[-1].lower()
    if len(last) == 32 and not last.strip("0123456789abcdef"):
        return last
    return None

def station_from(device, indoor):
    lat = coords_of(device).get("lat")
    return {
        "id": device.get("macAddress") or "unknown",
        "data": device.get("lastData") or {},
        "indoor": indoor,
        "southern": type(lat) in ("int", "float") and lat < 0,
        "tz": (device.get("lastData") or {}).get("tz") or (device.get("tz") or {}).get("name"),
    }

def fetch_account(url, name, api_key, app_key):
    """Returns (station, error) from the documented API."""
    rep = http.get(url, params = {"apiKey": api_key, "applicationKey": app_key}, ttl_seconds = DATA_TTL)
    if rep.status_code in (401, 403):
        return None, "API key or application key not accepted"
    if rep.status_code != 200:
        return None, "Ambient Weather error %d" % rep.status_code
    devices = rep.json() or []
    device = match(devices, name) if name else (devices[0] if devices else None)
    if not device:
        return None, "Station not found on this account"
    return station_from(device, True), None

def find_slug(url, name, location):
    """Returns (slug, error) for a public station name near a location."""

    # Two decimals (about 1 km) is close enough, and keeps the address private.
    lat = math.round(float(location["lat"]) * 100) / 100
    lng = math.round(float(location["lng"]) * 100) / 100
    key = "slug:%s:%s:%s" % (lat, lng, normalize(name))
    slug = cache.get(key)
    if slug:
        return slug, None

    def distance(device):
        c = coords_of(device)
        dx = (c.get("lon", 999) - lng) * math.cos(math.radians(lat))
        dy = c.get("lat", 999) - lat
        return dx * dx + dy * dy

    for radius in SEARCH_RADII:
        rep = http.get(url, params = {
            "$publicBox[0][0]": str(lng - radius),
            "$publicBox[0][1]": str(lat - radius),
            "$publicBox[1][0]": str(lng + radius),
            "$publicBox[1][1]": str(lat + radius),
            "$limit": "300",
        }, ttl_seconds = SEARCH_TTL)
        if rep.status_code != 200:
            return None, "Ambient Weather error %d" % rep.status_code
        devices = [d for d in rep.json().get("data") or [] if info_of(d).get("slug")]
        device = match(devices, name, distance)
        if device:
            slug = info_of(device)["slug"]
            cache.set(key, slug, ttl_seconds = SLUG_TTL)
            return slug, None
    return None, "No public station with that name near the location"

def fetch_public(url, name, location):
    """Returns (station, error) from the public website."""
    slug = slug_in(name)
    if not slug:
        if not location:
            return None, "Set a location to find the station by name"
        slug, error = find_slug(url, name, location)
        if error:
            return None, error
    rep = http.get(url, params = {"public.slug": slug}, ttl_seconds = DATA_TTL)
    if rep.status_code != 200:
        return None, "Ambient Weather error %d" % rep.status_code
    devices = rep.json().get("data") or []
    if not devices:
        return None, "Station is not public"
    return station_from(devices[0], False), None

def main(config):
    name = (config.get("station") or "").strip()
    api_key = (config.get("api_key") or "").strip()
    app_key = (config.get("app_key") or "").strip()
    location = json.decode(config.get("location") or "{}")

    # Not in the schema: these let the tests use canned data.
    public_url = config.get("public_url") or PUBLIC_URL
    account_url = config.get("account_url") or ACCOUNT_URL

    if api_key or app_key:
        if not (api_key and app_key):
            return message("Enter both the API key and the application key")
        if slug_in(name):
            return message("With API keys, enter the station name, not a link")
        station, error = fetch_account(account_url, name, api_key, app_key)
    elif name:
        station, error = fetch_public(public_url, name, location)
    else:
        return message("Enter a station name")
    if error:
        return message(error)

    now = time.from_timestamp(int(config.get("now"))) if config.get("now") else time.now()
    tz = station["tz"] or location.get("timezone") or "America/New_York"
    return console(station, now.in_location(tz))

def get_schema():
    return schema.Schema(
        version = "1",
        fields = [
            schema.Text(
                id = "station",
                name = "Station name",
                desc = "Name of the station on ambientweather.net, or its shared dashboard link.",
                icon = "towerBroadcast",
            ),
            schema.Location(
                id = "location",
                name = "Station location",
                desc = "Roughly where the station is. Needed to find a public station by name; not used with API keys or a link.",
                icon = "locationDot",
            ),
            schema.Text(
                id = "api_key",
                name = "API key (optional)",
                desc = "With an application key, also shows indoor temperature and humidity on 128x64 displays. Create both on your ambientweather.net account page.",
                icon = "key",
                secret = True,
            ),
            schema.Text(
                id = "app_key",
                name = "Application key (optional)",
                desc = "Needed together with the API key.",
                icon = "key",
                secret = True,
            ),
        ],
    )
