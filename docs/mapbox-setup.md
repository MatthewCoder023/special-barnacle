# Mapbox setup

EVYAHE uses Mapbox for the Route tab map, place search and road routing in
Luzon. This guide covers the one-time setup. Steps marked **[You]** need your
Mapbox or Supabase account and cannot be done from the code. Everything else
is already in the repository.

## What uses Mapbox, and what it costs

| Feature | Mapbox product | Where it runs | Free each month |
|---|---|---|---|
| Map, station clusters, queue badges, route lines | Maps SDK for iOS/Android (Standard style) | App, public token | 25,000 monthly active users |
| Destination search (places, addresses, landmarks in Luzon) | Search Box API `/forward` | App, public token | Per-request free tier (see the pricing page) |
| Road distance, traffic-aware time, route line, turn instructions | Directions API (`driving-traffic`) | Edge Function `mapbox-directions`, server token | 100,000 requests |

Not used, on purpose: the Navigation SDK (native only, billed per trip), the
Matrix API, offline downloads and Mapbox Studio styles. None are needed for the
approved scope.

What keeps usage inside the free tiers:

- Search waits for typing to pause and needs at least 3 characters, so a search
  is one request, not one per key.
- A route plan makes at most 3 Directions requests (one per option).
- Each signed-in user may make at most 60 Directions requests an hour
  (`HOURLY_LIMIT` in `supabase/functions/mapbox-directions/index.ts`), logged
  in the `api_usage` table, which is cleared daily.
- Stations are one GeoJSON source with clustering, so the map draws hundreds
  of stations without per-marker overhead.

Without a token the app still works. It draws the schematic map, searches
only stations, providers and sample places, and labels distances as estimates.
Tests and the web preview always run this way.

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

Run this command from the project root.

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

That is all. The function `mapbox-directions` and the `api_usage` table are
already deployed (migration `20261130000008_api_usage.sql`). Until the secret
exists the function replies "Road routing is not set up yet." and the app falls
back to estimates.

To redeploy the function after editing it, use the Supabase CLI
(`supabase functions deploy mapbox-directions`) or ask Claude to deploy it
through the Supabase connector.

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
3. Search "SM North EDSA". Results from Mapbox appear under the local ones.
4. Pick a destination. The route follows the roads, and the "straight-line
   estimates" note does not appear.
5. Start the route on a phone in Luzon. The banner shows the next turn, and
   your position moves with you. On the simulator, set **Features → Location →
   Custom Location** to a point in Metro Manila (for example 14.5547,
   121.0244). The default Apple location is outside Luzon, so the app uses the
   Makati point and simulates the drive.

## How the pieces fit

- `lib/core/config/mapbox_config.dart` holds the token switch and the Luzon
  bounds used by the camera, search and routing.
- `lib/features/route/ev_map.dart` (`EvMapView`) picks the Mapbox map
  (`mapbox_ev_map.dart`) or the schematic fallback. A style load failure, such
  as a revoked token, switches to the fallback.
- `lib/data/place_search.dart` is the Search Box client.
- `lib/domain/mapbox_routes.dart` (`MapboxRouteService`) keeps the EV
  stop-choice rules from `EstimatedRouteService`: compatible connector,
  reachable above the safety reserve, near the route, working and short queue
  first. It then asks the Edge Function for the road route through those stops
  and recomputes battery on arrival, charging time and feasibility from the
  road legs.
- `lib/core/location/device_location.dart` reads the GPS with `geolocator`.
  Outside Luzon, or without permission, the Makati point is used and the
  screen says why.
- Live queues: the Route tab reloads check-ins and status reports every 60
  seconds while it is open (`AppState.refreshStationActivity`).
