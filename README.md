# tronbyt-ambientweather

A [Tronbyt](https://github.com/tronbyt/server) app that shows an [ambientweather.net](https://ambientweather.net) station in the style of the Ambient Weather WS-2902D console.

![The 128x64 display with sample data](preview.png)

64x32 displays get a shorter version:

![The 64x32 display with sample data](preview_64x32.png)

This is an unofficial project, not affiliated with or endorsed by Ambient Weather.

## Setup

Download the zip from the [latest release](https://github.com/mstemm/tronbyt-ambientweather/releases/latest) and upload it, or its `ambient_weather.star` and `manifest.yaml`, to your Tronbyt server, then configure the app in one of these ways:

| | Station name | Station location | API key and application key |
| --- | --- | --- | --- |
| **Your own station**, with indoor data on 128x64 | Its name, or empty for the first station on the account | Not used | Create both on your ambientweather.net account page |
| **Any public station**, by name | All or part of its name | Roughly where it is | Leave empty |
| **Any public station**, by link | Its shared dashboard link | Not used | Leave empty |

- The API needs *both* keys: an API key and an application key.
- Ambient Weather has no search by name alone, so a public station needs a location. The app searches up to about 0.3 degrees (20 miles) around it, and picks the nearest if several stations share the name. In dense areas the search returns only some of the stations: set the location close to the station, or use the link.
- Public lookups send the location, rounded to about 1 km, to Ambient Weather.

## Reading the display

### 128x64

| Panel | Shows |
| --- | --- |
| Wind | Current speed; the arrowhead sits where the wind comes from |
| Outdoor | Temperature and humidity |
| Rain | Rain today |
| Indoor | Temperature and humidity. Without API keys: feels-like temperature and dew point (DP) |
| Top right | Time and date at the station; the Wi-Fi icon turns red when data stops arriving |
| Strip | Moon phase, from new (left) through full (middle) |
| Forecast, pressure | Relative pressure, with a scale showing its change over three hours, one tick per hPa |
| UVI, light | UV index with its level, and solar radiation |

### 64x32

| Position | Shows |
| --- | --- |
| Top left | Wind speed in mph; the arrowhead sits where the wind comes from |
| Bottom left | Rain today, in inches |
| Top right | Relative pressure in inHg, with a green up arrow when rising, a red down arrow when falling, or a gray sideways arrow when steady |
| Bottom right | Outdoor temperature and humidity |

The arrow compares pressure over the last three hours; a change of less than 0.02 inHg counts as steady. It appears once the app has collected an hour of readings.

### Both

Readings more than 30 minutes old, or that the station does not report, are shown as dashes.

On 128x64, as on the console, the forecast icon follows the change in pressure and is not a real forecast. It shows partly cloudy until the app has collected an hour of readings. The exact thresholds are this app's own, since Ambient Weather does not publish theirs.

Units are °F, mph, inches, inHg and W/m².

## Data sources

With keys, the app uses the documented [Ambient Weather API](https://ambientweather.docs.apiary.io/). Without them it uses the API behind the public ambientweather.net map, which is undocumented and could change.

## Development

```bash
pixlet serve .        # preview in a browser
make test             # needs pixlet for the render tests
make lint             # pixlet's own checks
make dist             # build the release zip
```

## Releases

`make dist` builds `dist/ambient-weather-<version>.zip` with the app, manifest, README, license and preview images at the top level. The version comes from `git describe --tags`.

Pushing a version tag (for example `git tag v1.0.0 && git push origin v1.0.0`) runs the tests, then publishes a GitHub release with that zip attached. The tests also run on every pull request.
