# Mapbox setup

EVYAHE uses Mapbox for the Route tab map, place search and road routing in
Luzon. This guide covers the one-time setup. Steps marked **[You]** need your
Mapbox or Supabase account and cannot be done from the code. Everything else
is already in the repository.

## What uses Mapbox, and what it costs

| Feature | Mapbox product | Where it runs | Free each month |
|---|---|---|---|
| Map, station clusters, queue badges, route lines | Maps SDK for iOS/Android (Standard style) | App, public token | 25,000 monthly active users |
| Places and landmarks in Luzon | Search Box API `/forward` | App, public token | See current Search Box pricing |
| Explicit street addresses | Geocoding v6 `/forward` | App, public token | See current temporary Geocoding pricing |
| Road distance, traffic-aware time, route line, turn instructions | Directions API (`driving-traffic`) | Edge Function `mapbox-directions`, server token | 100,000 requests |

Not used, on purpose: the Navigation SDK (native only, billed per trip), the
Matrix API, offline downloads and Mapbox Studio styles. None are needed for the
approved scope.

What keeps usage inside the free tiers:

- Search waits 450 ms after typing stops and needs at least 3 characters.
  Each lookup uses one endpoint. Queries ending with a street suffix, or with
  a suffix before a comma, use temporary Geocoding. Other queries use Search
  Box. The six most recent destinations stay in memory only.
- Mapbox's [Search Box coverage](https://docs.mapbox.com/api/search/search-box/#supported-geographies)
  does not list the Philippines. Test local coverage periodically. The
  [Geocoding API](https://docs.mapbox.com/api/search/geocoding/) omits POIs.
  Local records and manual pin placement remain available during outages.
- A plan makes at most three Directions requests, one per distinct sequence
  of waypoints. The [Directions API](https://docs.mapbox.com/api/navigation/directions/)
  can return up to two additional roads within the direct request. The
  function keeps requests with charging stops on their fixed waypoints.
- Automatic rerouting uses the same planning budget and endpoint. Live
  guidance starts one automatic plan per confirmed departure, with at least
  30 seconds between automatic starts within a drive. After 20 seconds
  without a result, the app offers **Retry**. Manual retries also count
  toward usage. Ignoring a late response does not refund a request.
- Each signed-in user may make at most 60 Directions requests an hour
  (`HOURLY_LIMIT` in `supabase/functions/mapbox-directions/index.ts`), logged
  in the `api_usage` table, which is cleared daily.
- Stations are one GeoJSON source with clustering, so the map draws hundreds
  of stations without per-marker overhead.

Without a token the app still works. It draws the schematic map, searches
local records and allows map pins. Road routing through Supabase is configured
separately. The web preview uses the schematic map.

## 1. Create the app's public token **[You]**

1. Sign in at <https://console.mapbox.com> and open **Tokens**.
2. Click **Create a token**. Name it `evyahe-app`.
3. Leave only the default **public scopes** ticked (`styles:tiles`,
   `styles:read`, `fonts:read`, `datasets:read`, `vision:read`). Do not tick
   any secret scope.
4. Leave **URL restrictions** empty. They apply only to web pages, and a URL
   restriction would block the iOS and Android SDKs.
5. Create it and copy the token. It starts with `pk.`.

This token is built into the app, which is normal for Mapbox public tokens.
If it ever leaks or is abused, rotate it in the console and update
`mapbox.json`.

## 2. Put the token in `mapbox.json` **[You]**

In `~/Desktop/EVyahe/evyahe`:

```bash
cp mapbox.example.json mapbox.json
```

Edit `mapbox.json` and replace `pk.your-public-token` with your token.
`mapbox.json` is in `.gitignore`, so it is never committed.

Run or build with both settings files:

```bash
flutter run --dart-define-from-file=supabase.json --dart-define-from-file=mapbox.json
```

```bash
flutter build ios --simulator --debug --dart-define-from-file=supabase.json --dart-define-from-file=mapbox.json
```

No secret download token is needed. The iOS SDK comes from Swift Package
Manager and the Android SDK from Mapbox's public release repository.

## 3. Create the server token for routing **[You]**

1. In **Tokens**, create another token named `evyahe-server`, again with only
   the default public scopes and no URL restrictions.
2. Copy it.

It is a separate token so you can rotate either one without affecting the
other, and so routing usage is easy to spot in the statistics.

## 4. Give the token to the Edge Function **[You]**

1. Open the Supabase dashboard for the `evyahe` project, then **Edge
   Functions → Secrets** (or **Project Settings → Edge Functions**).
2. Add a secret named `MAPBOX_SERVER_TOKEN` with the server token as its
   value, then save.

The function uses the existing `api_usage` table
(`20261130000008_api_usage.sql`). If the secret is missing, the app falls
back to estimates.

To enable direct road alternatives, deploy the updated `mapbox-directions`
folder, including `index.ts` and `directions.ts`, to the intended project
with `supabase functions deploy mapbox-directions`. No migration or new
secret is needed for this update. The app sends `alternatives: true` and
reads optional alternatives nested under each direct route. Older clients
and older function deployments still work with one result per candidate.

The routing adapter can be tested with
`node --test test/mapbox_directions_test.mjs` on a Node version with native
TypeScript support. These tests mock Mapbox and do not use live credentials.

## 5. Set usage alerts **[You, recommended]**

1. In the Mapbox console, open **Billing** and check the free tier usage for
   Maps SDK MAUs, Search Box and Directions.
2. If your account has a payment method on file, charges start only above
   the free amounts. Turn on the usage email alerts so nothing is billed
   unnoticed.
3. Every few weeks, check **Statistics** for each token.

## 6. Check that it works

1. Build with both settings files (step 2) and sign in.
2. The Route tab shows the Mapbox map of your area, with the label "Mapbox" or
   "Your location · Mapbox" at the lower right. Station dots are colored by
   reported condition, and a navy badge shows how many drivers are waiting
   (zoom in to see it).
3. Try "SM North EDSA" for a landmark and "Ayala Avenue, Makati" for a street.
   Check the location and address of each result. If online lookup fails, try
   **Retry** or **Choose on map**. Long-pressing the map before planning also
   drops a pin. The driver confirms it before the app requests a route.
4. Pick a destination. The route follows the roads, and the "straight-line
   estimates" note does not appear.
5. Tap **Start Navigation** on a phone in Luzon. The banner shows the next turn, and
   your position moves with you. On the simulator, set **Features → Location →
   Custom Location** to a point in Metro Manila (for example 14.5547,
   121.0244). The default Apple location is outside Luzon, so the app uses the
   Makati point for preview. For a timed test, explicitly choose **Map options →
   Simulate drive** on an eligible preview. Live guidance always requires a GPS
   position and a road route from the device.

## How the pieces fit

- `lib/core/config/mapbox_config.dart` holds the token switch and the Luzon
  bounds used by the camera, search and routing.
- `lib/features/route/ev_map.dart` (`EvMapView`) picks the Mapbox map
  (`mapbox_ev_map.dart`) or the schematic fallback. A style load failure, such
  as a revoked token, switches to the fallback.
- `lib/data/place_search.dart` handles Search Box and Geocoding lookups.
- `lib/features/route/destination_search.dart` merges online results with
  recent places, stations, providers and preset destinations.
- `lib/domain/mapbox_routes.dart` checks the direct road first when the
  estimate requires charging. `lib/domain/route_corridor.dart` projects
  compatible stations onto returned road lines. Up to two additional
  waypoint itineraries can be checked in one follow-up batch. In-range trips
  can request optional top-ups with the direct route. Each waypoint result
  is checked against the reserve using the returned leg distances. Offline
  estimates remain labelled and support simulation only.
- `lib/core/location/device_location.dart` reads the GPS with `geolocator`.
  Outside Luzon, or without permission, the Makati point is used and the
  screen says why.
- Live queues: the Route tab reloads check-ins and status reports every 60
  seconds while it is open (`AppState.refreshStationActivity`).

## Apple CarPlay navigation

The iPhone starts and owns the drive. `lib/state/carplay_navigation.dart`
sends the selected live road route and guidance to `ios/Runner/CarPlayScene.swift`
while the vehicle display is connected. The native scene uses the existing
Mapbox SDK with Apple's [map template](https://developer.apple.com/documentation/carplay/cpmaptemplate).
It makes no additional Directions requests. Estimates, simulated trips and
phone module tabs stay on the phone.

The project declares the scene but leaves the signing entitlement disabled.
Before testing on CarPlay, obtain [Apple's navigation approval](https://developer.apple.com/documentation/carplay/preparing-your-ios-app-for-carplay-development),
enable `com.apple.developer.carplay-maps` for the app ID and Runner target,
and sign with the matching provisioning profile. Use a connected iPhone
and [CarPlay Simulator](https://developer.apple.com/documentation/carplay/testing-your-app-in-carplay-simulator)
or a compatible vehicle.

Check connection during a drive, safe areas, light and dark appearance,
guidance interruptions, mute, route overview, cancellation and reconnection.
Disconnecting should leave the phone trip running. The integration uses
the phone's existing location and speech lifecycle. Verify locked-phone
behavior separately before relying on it for driving.
