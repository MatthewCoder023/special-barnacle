# EVyahe system documentation

Reviewed on 5 December 2026 against commit `b1907ba` and the live Supabase project `evyahe` (ref `fzoijaqflbxwauvmyyxz`), then updated the same day after findings 1 to 7 were fixed (section 11). Every figure below was read from the code, the database or a test run on that date. Where the code and this document disagree, the code is right and this document needs updating.

Related documents: `README.md` (how to run, module table), `docs/mapbox-setup.md` (Mapbox accounts, tokens, pricing), `docs/ui-rules.md` (motion rules), `docs/codebase-assessment.md` (feature status against F1–F32 as of 30 November 2026; its Google Maps plan is superseded by Mapbox).

---

## 1. What the system is

EVyahe is a mobile app for electric-vehicle owner communities in the Philippines. It has three parts:

| Part | Technology | Where |
|---|---|---|
| Mobile app | Flutter 3.50 (Dart 3.14), iOS 15+ and Android | `lib/`, `ios/`, `android/` |
| Backend | Supabase: Postgres 17 with PostGIS, Auth, PostgREST, Storage, Edge Functions (Deno), pg_cron | `supabase/` and the live project |
| External services | Mapbox (map, place search, road routing), four RSS feeds (news) | called from the app and from Edge Functions |

The app's scope follows the approved proposal's six modules (M1 Charging and Routes, M2 After Sales Market, M3 EV Community, M4 Community Engagement Hub, M5 Analytics, M6 Admin). Code comments still use an older five-module numbering in places; `README.md` has the mapping.

```
 ┌─────────────────────────── Flutter app ───────────────────────────┐
 │ screens (lib/features) ──► AppState (lib/state) ──► RemoteStore   │
 │        │                       │  domain rules (lib/domain)  │    │
 │        ▼                       ▼                             ▼    │
 │ Mapbox Maps SDK          geolocator (GPS)            SupabaseStore│
 │ Search Box API (pk token)                                         │
 └──────────┬────────────────────────────────────────────────┬──────┘
            │ HTTPS                                           │ HTTPS (JWT)
            ▼                                                 ▼
     api.mapbox.com            ┌──────────── Supabase project ───────────────┐
     (tiles, search)           │ Auth ─ PostgREST ─ Storage (avatars)         │
            ▲                  │   │        │ row-level security, triggers  │
            │ server token     │   ▼        ▼                               │
            └──────────────────┤ Edge Functions: mapbox-directions,         │
                               │                 fetch-ev-news ◄─ pg_cron   │
                               └──────────────────────────────▲─────────────┘
                                                              │ RSS
                                              Google News, CarGuide.PH,
                                              Top Gear Philippines, Electrek
```

## 2. Runtime modes

The two base settings are passed with `--dart-define-from-file`, and both files are git-ignored. The optional [Tesla pilot](tesla-pilot.md) also needs `--dart-define=TESLA_PILOT=true` and server authorization.

| Switch | File and keys | When set | When not set |
|---|---|---|---|
| Backend | `supabase.json`: `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY` (`SupabaseConfig`, `lib/data/remote/supabase_store.dart:17`) | `AppState.remote`: email sign-up and sign-in, data from Supabase | `AppState()`: bundled sample data (`lib/data/seed_data.dart`), five sample accounts, nothing leaves the device except map and search calls |
| Maps | `mapbox.json`: `MAPBOX_ACCESS_TOKEN`, must start with `pk.` (`MapboxConfig`, `lib/core/config/mapbox_config.dart`) | Mapbox map on iOS and Android, Mapbox place search | Schematic map (`ev_map.dart`), search covers stations, providers and preset places only. Always the case on web and in tests |

Road routing needs both: a signed-in backend session (the Edge Function needs a user) and the server secret `MAPBOX_SERVER_TOKEN` on Supabase. Without either, routes are straight-line estimates and labelled as such.

Sample sign-in offers Mika Santos (member), Rafael Cruz (community leader), Paolo Garcia (guest) and Ana Mendoza (service provider). The sample administrator stays in the data for attribution and cannot sign in. The console requires an authenticated administrator profile.

## 3. Repository layout

The backend has nine base migrations and two base Edge Functions. The optional Tesla pilot adds one migration and two functions.

```
lib/
  main.dart                 startup: Mapbox token, backend or sample mode, root switcher
  core/
    config/mapbox_config.dart   token check, Luzon bounds
    location/device_location.dart  GPS through geolocator
    theme/                  app_colors (palette), app_theme (Material theme), app_motion (durations, curves)
    widgets/                basics (buttons, cards, tags, icons), overlays (sheets, menus, toasts),
                            glass, app_tab_bar, brand (logo)
    utils/format.dart       date, time and distance formatting
  data/
    models.dart             all model classes and enums
    seed_data.dart          sample data for sample mode
    place_search.dart       Mapbox Search Box client
    battery_readings.dart   manual readings, estimates and vehicle observations
    tesla_pilot.dart        optional Model 3 connection and foreground refresh
    remote/                 remote_store (interface), supabase_store (implementation), row_mapping
  domain/                   rules with no Flutter or network dependency
    charging_rules.dart     range, compatibility, station ranking, range and one-stop trip checks
    route_planner.dart      route options with up to two charging stops (estimates)
    mapbox_routes.dart      same options recomputed on Mapbox road legs; polyline decoder
    community_rules.dart    event route check, vote counting, cost comparison
  state/app_state.dart      every record in memory and every user action
  features/                 screens, one folder per area
supabase/
  migrations/               base schema and optional Tesla link storage
  functions/                fetch-ev-news, mapbox-directions, tesla-battery, tesla-callback
  seed.sql                  sample reference data for the live project
  schedule_news.sql         pg_cron job for the news function
assets/icons/ (46 SVG icons), assets/images/, assets/brand/ (bolt.svg, map_pin.svg)
tool/brand/                 SVG sources and scripts for the app icon and launch image
test/                       backend_test, mapbox_test, profile_test, route_test, widget_test
```

## 4. The app

### 4.1 Startup and session

`main()` (`lib/main.dart`):

1. Sets the Mapbox token when `MapboxConfig.isConfigured`.
2. With backend settings, calls `SupabaseStore.connect()` (which restores a saved session), builds `AppState.remote` and calls `restoreSession()`. Otherwise builds `AppState()` on sample data.
3. `_Root` shows the onboarding (`WelcomeScreen`) when signed out, a loading screen while a saved session reloads, and `AppShell` when signed in, with a crossfade between them.

Sign-up (`AuthScreen`) asks for email, password (at least 8 characters with letters and digits, `isStrongPassword`), name and a role (member, guest or provider). Changing the password applies the same rule. The database trigger `handle_new_user` creates the profile and refuses any other role. City, vehicle and ownership verification are collected later. Google and Apple buttons appear only when the provider is switched on in Supabase (`oauthProviders()` reads `/auth/v1/settings`); neither is switched on today. Admins are made by hand in SQL (`seed.sql`, last lines).

### 4.2 State and data flow

`AppState` (`lib/state/app_state.dart`, 1,536 lines) is one `ChangeNotifier`, provided at the root. Screens read it with `context.watch` and `context.select`.

- **Loading.** `refresh()` calls `RemoteStore.load()`, which reads the shared `remoteTables` in parallel. It then calls `member_counts`, `poll_ballots` and `event_attendance` in parallel. Only a matching signed-in administrator profile also requests `audit_log`. Supabase row-level security still governs the request. Each table is fetched in pages of 1,000 rows, ordered by its primary key (`tableKeys` in `row_mapping.dart`), so no table is cut off at the API's row limit. Exceptions (`latestRows`): `notifications` loads the newest 200, `audit_log` the newest 500, `news_articles` the newest 300 by publication date. `status_reports` loads the last 90 days (`statusReportWindow`). `buildSnapshot` (`row_mapping.dart`) folds child rows into parent models: members, join requests and replies into their parents, votes into proposals, RSVPs into events, status reports and check-ins into stations. Concurrent refresh calls share one load.
- **Writing.** Every action changes the in-memory records first, notifies the screens, then queues the write with `_push`. Writes run one at a time in order. If the server refuses one, `syncError` is set, the shell shows it as a toast, and everything reloads so the screen shows what is stored.
- **Ids.** New records get a UUID v4 generated on the device (`_newId`), so the record has the same id locally and in the database.
- **Live station data.** While the Route tab is visible, a 60-second timer (`route_screen.dart:90`) calls `refreshStationActivity()`. It reloads all `check_ins` (one per user per station, so the table stays small) and only the `status_reports` filed since the newest one already loaded, minus 5 minutes of overlap. Reports are merged by id, so the overlap adds nothing twice; new reports get their id on the device so the app's own report is recognised too.
- **Role checks.** Each action checks the role in the app first (for example `canParticipate`, `canManage`, `isAdmin`) so screens hide what a role cannot do. The database checks again with row-level security, so a modified app gains nothing.
- **Notifications.** With a backend the app never writes notifications; database triggers create them (section 6.4). In sample mode `_notify` adds them locally and applies the recipient's preferences the same way.
- **Battery readings.** `BatteryReadings` uses the local preferences adapter in `supabase_flutter`. Each key identifies the project or sample environment, account and vehicle catalog ID. Sample vehicles use brand, model and type. The latest manual percentage and UTC timestamp stay on the device across sign-out and restart. The battery sheet shows the local date and time. Missing, invalid or future-dated readings fall back to 62% without a timestamp. A delayed read cannot replace a newer edit.
- **Battery data during a trip.** `AppState.batteryFor` distinguishes manual readings, the planning default, vehicle measurements and trip estimates. Active guidance keeps its planned vehicle and reserve. A fresh observation for that vehicle after departure can lower the distance-based estimate once. Only a confirmed charging stop can raise it. `acceptVehicleUpdate` accepts time-limited observations for the signed-in account and selected model. A manual correction takes priority until a newer measurement arrives. Observations stay in memory and clear on sign-out or account change. The optional Model 3 pilot reads the timestamp of Tesla's cached charge information and rejects data five minutes old or older.
- **Charging state.** The percentage and charging status have separate timestamps. Plugged in, charging, paused, completed, interrupted and disconnected are distinct states. When status expires it becomes unknown and the last percentage keeps its timestamp. A driver's charging check-in can animate the artwork when there is no newer vehicle status. It never confirms a charge, changes the percentage or completes a stop.

`RemoteStore` (`lib/data/remote/remote_store.dart`) is the only boundary to the backend. Its methods: sign-in, sign-up, sign-out, OAuth, avatar upload and removal, password change, `load`, `loadStationActivity`, `callFunction` (Edge Functions), and generic `insert`, `upsert`, `update`, `delete`. `SupabaseStore._guard` turns every backend error into a `RemoteException` with a readable message (code `42501` becomes "You do not have permission to do that"; Edge Function errors show their `error` field). Tests replace the store with a fake.

### 4.3 Navigation

`AppShell` (`lib/features/shell/app_shell.dart`) shows five tabs, icons only, with Home always in the middle and shown first. Hidden tabs stay mounted with their tickers switched off. A role refresh preserves the selected module if it is still available. Losing Admin access while viewing the console removes it immediately and returns the user to Home.

| Role | Tabs, left to right |
|---|---|
| Member, guest | Community, Route, **Home**, Services, Profile |
| Service provider | Listings, Route, **Home**, Services, Profile |
| Platform administrator | Admin, Community, **Home**, Route, Profile |

The Home button is larger (54 pt circle with a cyan ring, filled with the brand gradient while active). Other screens open with `pushScreen` on the root navigator. `AppShell.goTo` switches tabs from inside the shell. From pushed screens, "Route here" calls `AppState.requestRoute(place)`: the shell switches to Route and the Route tab plans the trip from the driver's position (`routeInApp`, `station_detail_screen.dart`).

### 4.4 Screens by module

| Module | Screens and what they do |
|---|---|
| Home | `HomeScreen`: EVyahe logo, search, notifications, EV news (Philippines and World tabs when world items exist, featured story, list). `ArticleScreen` shows the feed's headline, image and summary and opens the publisher's page in an in-app browser. `SearchScreen` searches communities, events, stations and providers by name. `NotificationsScreen` |
| M1 Charging and Routes | `RouteScreen` keeps destination search, Plan trip, recenter and battery/range on the map. Map options groups Charge now, Station list, connector filtering, member reports, Nearest service and the round-trip range check. The battery sheet includes reserve and charge-to settings. Preview shows editable endpoints and up to three routes, with Show entire route and Trip check in the menu. Guidance shows the next turn, arrival time, remaining distance, estimated battery, stop controls and End route. `StationsList` opens `StationDetailScreen` for connectors, fees, hours, parking, source, status, queue, check-in, reviews and Route here. `RangeCheckScreen` checks a return drive. `TripCheckScreen` shares the map's route selection and itinerary. |
| M2 After Sales Market | `ServicesScreen` (directory by category, cost comparison entry), `ProviderDetailScreen` (details, tribe recommendations, reviews, Route here), `ProviderHomeScreen` for providers (own listings, pending status, feedback) |
| M3 EV Community | Discussions and Q&A with topics (`DiscussionCard`, `DiscussionDetailScreen`), replies, helpfulness votes, station and provider reviews (`ReviewSection`), verified-owner labels, content reports |
| M4 Engagement Hub | `CommunitiesScreen` (My groups, Discover by type, Events calendar). `CommunityDetailScreen` with tabs Feed, Tribes (communities only), Polls, Voice, Events, Members, About; approval-based groups show only About to non-members. `CreateCommunityScreen`, `CreateEventScreen`, `EventDetailScreen` (RSVP with vehicle and battery, route check for convoys and drives, planned charging stop), `ProposalDetailScreen` (single or ranked choice), `ConcernCard`, `CompileSummaryScreen`, `SummaryScreen` |
| M5 Analytics | `CostComparisonScreen` (home, public and fuel cost per month), `InsightsScreen` for leaders (membership, attendance, poll participation, concerns by category and location, station reliability) |
| M6 Admin | `AdminScreen` with tabs Approvals (communities, provider listings), Verification (owners), Moderation (escalated reports), Reference data, Audit log |
| Profile | `ProfileScreen` shows the photo, name and email from a matching authenticated session. `EditProfileScreen` edits name, username and city and shows the role and verified ownership as read-only account details. The menu also includes `VehicleScreen` (vehicle, charging preferences, ownership verification), `MyActivityScreen` (memberships, activity), `NotificationSettingsScreen`, `PrivacyScreen`, `ChangePasswordScreen` and sign out. |

### 4.5 Design system

Source: the EVyahe brand guide (`../GUIDE FOR THE UI:UX.png`). Tokens are in `lib/core/theme/app_colors.dart`.

| Token | Value | Use |
|---|---|---|
| `teal` Electric Teal | `#00E699` | accent: active lines, dots, solid chips |
| `cyan` Energy Cyan | `#00B4D8` | primary: route line, rings, focus, sliders |
| `navy` / `ink` Midnight Navy | `#0B1120` | text, dark surfaces, map clusters and badges |
| `white` | `#FFFFFF` | background |
| `cyanDeep`, `tealDeep` | `#00758C`, `#007A55` | text and icons on white (5.35:1 and 5.36:1) |
| `cyanLight`, `cyanSoft`, `cyanMist`, `tealSoft` | tints | cards and washes |
| `brandGradient` | teal to cyan | primary buttons (navy text), Home button, logo "EV" |

Teal and cyan fail contrast with white text (1.64:1 and 2.46:1), so anything drawn on them uses navy. Type is Poppins (`google_fonts`). Motion follows `docs/ui-rules.md` and turns off with the system's reduce-motion setting. Brand assets: `assets/brand/bolt.svg` (the logo bolt), `assets/brand/map_pin.svg` (the destination pin), `BrandLogo` and `BrandBolt` in `lib/core/widgets/brand.dart`. App icons and launch images are rendered from `tool/brand/*.svg` with `flutter test tool/brand/render_icons_test.dart && sh tool/brand/make_icons.sh`.

## 5. Rules (lib/domain)

All rules are plain Dart functions, covered by tests, with no Flutter or network dependency.

### 5.1 Range and stations (`charging_rules.dart`)

- Remaining range = battery % / 100 × battery kWh ÷ kWh per km. For PHEV and REEV this is electric range only.
- Driving energy = remaining route km × rated kWh per km, excluding charging losses. Each planned option retains the vehicle used to calculate it. Guidance evaluates the signed arrival percentage at the next stop or destination before clamping displayed battery to 0–100%. Confirmed off-route distance is counted only beyond the route progress covered on rejoining. On replacement, the new starting percentage includes that travel. No automatic estimate writes a manual battery reading.
- During live guidance, a confirmed detour or a lower battery reading can trigger a check of the remaining journey when a BEV is projected to miss its reserve. Forward progress toward an unavailable stop can also trigger a check. Guidance stays active while the planner checks roads, station compatibility and unresolved stops. A lower reading during the check supersedes its result. Location loss, an off-route event, a stop decision or ending the drive invalidates the pending check. Failure keeps the current route and exposes Retry.
- Estimated road distance = straight-line (haversine) × 1.3. Estimated time = road km ÷ 35 km/h.
- Compatible = the station has at least one connector type the vehicle has.
- Station condition comes from the latest status report in the last 24 hours: working, not working, or no recent report.
- Queue: check-ins expire after 2 hours; "waiting" counts active check-ins that are not charging.
- Station ranking uses condition, absence of a reported queue, travel time in whole minutes, report recency and the strongest matching plug.
- Charge now and post-arrival checks consider the six nearest sites with positive, finite compatible power and no recent outage. Charge now ranks up to five that retain the reserve after a round trip. The fallback is the closest site reachable one way with the reserve.
- The round-trip check compares the signed projected battery after twice the estimated road distance against the selected reserve. It distinguishes using the reserve from exceeding electric range. Only displayed battery percentages are clamped.
- Trips with charging stops are not planned here; Trip check and the Route tab both use `RouteService` (5.2 and 5.3).

### 5.2 Route options (`route_planner.dart`, `EstimatedRouteService`)

Used by the Route tab and by Trip check. Inputs: start, destination, vehicle, battery %, stations, charge-to % (profile, default 80, range 50–100) and safety reserve % (profile, default 10, range 0–30).

The preview and Mapbox shortlist use `RouteComparison` to assess each feasible itinerary from its own projected arrival percentage. `OnwardCheck` assumes the same distance back without another charge and estimates access to chargers from the destination when necessary. Within each routing source, a known shortfall on both the return and charger checks ranks behind an option that preserves the reserve. An empty directory or incomplete battery projections do not change the ranking. Onward advice never disables a valid outbound trip or adds waypoints to live guidance.

1. Usable distance = range at (battery − reserve).
2. If the direct trip fits, options are Direct, then up to two optional top-ups (by status, by power). Optional top-ups must be at least max(3 km, 10% of the trip) from both ends.
3. Otherwise up to three options with stops, preferring, in turn: progress toward the destination (fewest stops), highest power, best status and shortest queue. Then Direct is listed last and marked not feasible, with the reason (below reserve, beyond range, or "engine covers the rest" for PHEV and REEV).
4. Stop candidates: compatible, within 2 km of the line from the current point to the destination, reachable above the reserve, closer to the destination than the current point, and not within 1 km of the destination. Stations reported not working go last. At most 2 stops (`maxStops`) and 3 options (`maxOptions`).
5. Charging time = kWh added ÷ (80% of the station's maximum power).

### 5.3 Road routes (`mapbox_routes.dart`, `MapboxRouteService`)

Used when signed in to the backend. It takes the estimator's options, sends each option's points (start, stops, destination) to the `mapbox-directions` function in one call, and rebuilds each option from the road legs: battery on arrival at each stop (not clamped, so a shortfall is visible), charging time, feasibility (lowest level ≥ reserve), detour against the real direct route, total drive time with traffic, the decoded road line (polyline precision 6) and the turn steps. Any failure, or a reply that does not match, returns the estimates unchanged. Stop choice still uses straight-line distance; only the chosen routes are measured on roads.

### 5.4 Events, votes and costs (`community_rules.dart`)

- Event route check: each RSVP's range from its starting battery is compared with the route (origin, optional stop, venue, by estimated road distance), charging to 80% at the stop. Problems are flagged; PHEV and REEV are noted ("engine can cover the rest") rather than flagged.
- Votes: single choice, most votes wins, a tie has no winner. Ranked choice is instant runoff: eliminate the lowest, move ballots on, stop at a majority or two options. Invalid ballots are skipped (`isValidBallot`, which matches the server's `guard_vote`). Quorum is a minimum vote count.
- Cost comparison: monthly km × kWh per km × rate for home and public charging; fuel = km ÷ km per litre × price; PHEV and REEV split by an electric share. Default rates come from `reference_data`.

## 6. Backend

### 6.1 Migrations

| File | Contents |
|---|---|
| `20261116000001_schema.sql` | PostGIS; 26 of the 29 tables; `stations.location` geography column with a GiST index; `stations_near_line()` |
| `20261116000002_policies.sql` | role helper functions, 6 guard triggers, row-level security on every table, policies |
| `20261116000003_function_privileges.sql` | removes EXECUTE on trigger functions from API roles; helpers callable by `authenticated` only |
| `20261117000004_news.sql` | `news_sources`, `news_articles`, the four feeds |
| `20261117000005_profile_settings.sql` | username, avatar, charging, notification and privacy columns on `profiles`; `avatars` bucket and its 4 policies |
| `20261120000006_privacy_rules.sql` | private member lists, secret ballots, private RSVPs; `member_counts()`, `poll_ballots()`, `event_attendance()` |
| `20261130000007_server_notifications_and_guards.sql` | 12 notification triggers, `guard_vote`, `guard_rsvp`, `announcements.event_id`; clients can no longer insert notifications |
| `20261130000008_api_usage.sql` | enables pg_cron if needed; `api_usage` (no client access), `prune_api_usage()`, cron job `prune-api-usage` |
| `20261205000009_report_status_on_insert.sql` | a new content report must start as `open` (inside a community) or `escalated` (no community) |
| `20261228000010_tesla_pilot.sql` | optional service-only link storage and automatic unlink on vehicle change |

The live project's migration history has 10 entries: the avatar select policy was applied there as a separate migration `avatar_read_policy`, while the repository keeps it at the end of `20261117000005_profile_settings.sql`. The resulting database is the same. The `create extension if not exists pg_cron` line was added to migration 8 in the repository after it had been applied; it changes nothing on the live project, where pg_cron was already on.

### 6.2 Tables

The 29 base tables and the optional `tesla_pilot_links` table use row-level security. The mobile app never queries the link table.

| Area | Tables |
|---|---|
| Reference | `vehicles` (brand, model, type bev/phev/reev, connectors, battery kWh, kWh per km), `reference_data` |
| Users | `profiles` (role admin/member/guest/provider, region, vehicle, verification none/pending/verified/rejected, username, avatar, preferences) |
| Communities | `communities` (tribes have `parent_id`; type brand/model/region/interest; join policy open/approval; verification requirement; status pending/approved/rejected), `community_members` (leader/officer/member), `join_requests` |
| Charging | `stations` (connectors as JSON, fee, hours, parking, source and dates), `status_reports`, `check_ins` (one per user per station) |
| Providers | `providers` (category service/parts/tires/dealership, status), `provider_recommendations` (tribe endorsements) |
| Engagement | `announcements`, `discussions`, `replies`, `reviews` (station or provider, 1–5), `helpful_votes`, `proposals` (options, ranked, deadline, quorum, outcome), `votes`, `concerns`, `concern_supporters`, `position_summaries`, `content_reports` (open/escalated/removed/dismissed) |
| Events | `events` (meetup/convoy/drive/outreach, venue, optional origin, capacity, visibility tribe/community/public, planned stop, cancelled), `rsvps` (vehicle, starting battery) |
| Admin | `audit_log`, `notifications` |
| News | `news_sources`, `news_articles` |
| Usage | `api_usage` |

Live contents on 5 December 2026: 1 profile (an admin), 7 vehicles, 13 stations, 3 providers, 6 reference rows, 0 communities, 0 events, 0 notifications, 369 news articles from 4 enabled sources (last fetch 4 December 22:00 UTC), and 1 `api_usage` row from the verification route after the fixes.

### 6.3 Access rules

Helper functions (all `SECURITY DEFINER`, callable by signed-in users only): `is_admin`, `is_participant` (role member), `is_member(cid)`, `can_manage(cid)` (leader or officer), `is_leader(cid)`, `can_view(cid)` (approved and open, or member, or admin), `can_join_directly(cid)`, `can_request_to_join(cid)`, `can_see_event(cid, visibility)`.

| Who | Can |
|---|---|
| Signed out | nothing; every policy is `to authenticated` |
| Guest | read; join open groups; report content (new reports start `open`, or `escalated` for reviews); no posting, reviewing, voting, RSVPs, status reports or check-ins |
| Member | everything a guest can, plus post discussions and replies in their groups, review, vote helpful, vote in polls while open, file and support concerns, RSVP, report status, check in, create communities (pending approval) |
| Leader, officer | Manage members, announcements, events, polls, summaries, open reports and tribes in their own group. Only leaders assign officers. Escalated reports go to platform administrators. |
| Provider | add and edit their own listings (always pending until approved) |
| Admin | approve communities and listings, verify owners, final moderation, maintain reference data, audit log |

Guard triggers enforce what policies cannot express: users cannot change their own role, can only move verification to pending, and changing the vehicle resets verification (`guard_profile_update`); only the admin changes a community's status, parent or creator (`guard_community_update`); new communities start pending, tribes start approved, and the creator becomes leader (`prepare_community`, `add_community_leader`); listings start pending and owners cannot approve them (`guard_provider`); ballots must match the poll, and votes and RSVPs cannot be moved to another poll, event or user (`guard_vote`, `guard_rsvp`); a new RSVP is refused when the event is full, with the event row locked so two people cannot take the last place (`guard_rsvp`).

Privacy (proposal Section 3.11): member lists are readable only by members and admins; each user reads only their own vote, and others' ballots come from `poll_ballots()` without voters, sorted by content; RSVPs (vehicle and battery) are readable only by the attendee, the event's creator and the group's managers. Everyone else gets counts.

### 6.4 Triggers

20 triggers in total. Six guards from migration 2 (`on_auth_user_created`, `guard_profile_update`, `prepare_community`, `add_community_leader`, `guard_community_update`, `guard_provider`), two from migration 7 (`guard_vote`, `guard_rsvp`), and twelve notification triggers:

| Trigger | Sends | To | Preference |
|---|---|---|---|
| `notify_member_added` | Request approved | the new member | community |
| `notify_request_declined` | Request declined | the requester, when the request is deleted without a membership | community |
| `notify_role_changed` | Role updated | the member | community |
| `notify_announcement` | New announcement (skipped when `event_id` is set) | group members except the author | community |
| `notify_new_event` | New event | group members except the creator | events |
| `notify_event_cancelled` | Event cancelled | attendees | events |
| `notify_poll_closed` | Poll result published | group members | polls |
| `notify_summary` | Position summary published | group members except the author | community |
| `notify_provider_review` | New review | the listing owner | always |
| `notify_community_decision` | Community approved / not approved | group members | community |
| `notify_listing_decision` | Listing approved / not approved | the owner | always |
| `notify_verification_decision` | Ownership verified / Verification declined | the user | always |

Because of `notify_request_declined`, approving a join request must insert the membership before deleting the request; `AppState.decideRequest` does it in that order.

### 6.5 Edge Functions

The base functions were deployed with JWT verification enabled. The optional `tesla-battery` function authenticates the caller and verifies the selected model before reading or updating a link. The browser-only `tesla-callback` exchanges a single-use state and authorization code for an encrypted link. See [pilot setup and validation](tesla-pilot.md).

**`mapbox-directions`** (`supabase/functions/mapbox-directions/index.ts`)
- Request: `POST {"routes": [[[lng, lat], ...], ...]}`, 1–3 routes of 2–25 points, every point inside Luzon (west 116.9, south 12.3, east 124.6, north 18.7).
- Checks the caller's JWT with the service role, then the hourly limit: 60 Directions requests per user per rolling hour, counted in `api_usage`. After calling Mapbox, one row is logged per route Mapbox handled (including "no route" replies); requests that failed to reach Mapbox or got a Mapbox server error (5xx) are not counted.
- Calls Mapbox Directions `driving-traffic` with `polyline6`, full overview, steps, English.
- Reply: `{"routes": [{"km", "minutes", "legs": [{"km", "minutes"}], "geometry", "steps": [{"text", "type", "modifier", "at_km"}]} | {"error"}]}`.
- Errors: 405 (not POST), 503 (secret not set), 401 (not signed in), 400 (bad body or outside Luzon), 429 (limit), 500 (limit check failed). Mapbox's own error text is not echoed.

**`fetch-ev-news`** (`supabase/functions/fetch-ev-news/index.ts`)
- Reads enabled `news_sources`, fetches each feed (15 s timeout), keeps items up to 30 days old, at most 15 per source, and for general motoring feeds only items matching EV terms. Stores headline, summary (up to 300 characters), image link, source and date; upserts on URL; deletes articles older than 45 days.
- Checks a dedicated scheduled-job secret or a verified user token and the matching administrator profile before accessing the feed. Skips duplicate runs within 30 minutes. See the [deployment order](../README.md#ev-news).

### 6.6 Scheduled jobs and extensions

| Job | Schedule (UTC) | Does |
|---|---|---|
| `fetch-ev-news-daily` | `0 22 * * *` (6:00 AM Manila) | `net.http_post` to `fetch-ev-news` (from `schedule_news.sql`, not a migration) |
| `prune-api-usage` | `15 3 * * *` | deletes `api_usage` rows older than a day |

Extensions: postgis, pg_cron, pg_net, pgcrypto, uuid-ossp, pg_stat_statements, supabase_vault, plpgsql.

### 6.7 Storage

One public bucket, `avatars`: 2 MB limit, JPEG, PNG, WebP and HEIC. Each user writes, replaces, removes and lists only `<their user id>/avatar`. Photos are readable by anyone with the link; the app adds `?v=<time>` so a new photo is not hidden by a cached copy.

## 7. Maps, search and location

- **Map** (`mapbox_ev_map.dart`) uses Mapbox Standard with the day preset, faded theme, no 3D objects or transit labels, and a camera limited to Luzon. Gesture rotation and pitch are disabled. The five GeoJSON sources are `evy-stations` (clustered, radius 44, until zoom 11), `evy-routes`, `evy-traveled`, `evy-pins`, `evy-me`. The layers draw alternative routes (cyan, 40%), selected route (cyan on a white casing), travelled part (navy, 55%), clusters (navy), station rings (white with a ring in the condition color; dimmed when incompatible), queue badge (navy, from zoom 10), the navy destination pin (rendered from `map_pin.svg` at load), start and stop dots, labels, and the driver's position outside live guidance or while waiting for the first native camera event. GeoJSON updates are coalesced to one every 66 ms and unchanged sources are not resent. The fit to a route is computed in Dart because the plugin's camera helpers fail on iOS. If the style fails to load, `EvMapView` switches to the schematic map for the rest of the session.
- **Live camera** uses `FollowFrame` to face the direction of travel, widen with speed and tighten within 250 m of a maneuver, charging stop or destination. `DriverFix` carries the validated position, timestamp and optional movement data. GPS course takes priority when moving. The fallback uses displacement beyond both accuracy radii, with an 8 m minimum. The marker interpolates between display positions over 250 ms, using the current map bearing and camera center. Reduced motion, signal recovery and long gaps skip interpolation. Pan or pinch suspends following until **Resume following**. Previews and simulations use north-up framing.
- **Road matching** runs locally in `RouteCorridor.matchDrive` against the selected route. It considers segments within 60 m, recent progress, a fresh direction of travel and the distance possible between timed GPS fixes. A course held at a stop cannot select a return lane. Phone and CarPlay share `NavigationSession.driverPosition`. Alignment is limited to 8–18 m depending on reported accuracy and requires a course difference within 60° when moving direction is known. The session retains the raw fix for deviation, charging and new route requests. Charging station searches use a separate nearest-point projection.
- **Turn distances** use the current leg. The `mapbox-directions` adapter starts each leg at the cumulative distance of the preceding legs so missing steps and rounding errors cannot shift subsequent legs. The Flutter client prioritizes pending maneuvers over rounded arrival cues. The app uses the existing Directions response shape and makes no extra requests for matching.
- **Search** (`place_search.dart`): Mapbox Search Box `/forward` with the public token, `country=PH`, the Luzon box, proximity to the driver, up to 8 results, after 3 characters and a 450 ms pause. Results outside Luzon are dropped. Failures return no results, so local matches still show.
- **Location** uses the existing permission flow on the first visit to Route. The movement filter is 5 m for guidance and 25 m for browsing and simulation. Outside Luzon or without permission, the map uses Poblacion, Makati (14.5650, 121.0300) as a preview point.
- **GPS accuracy** checks coordinates and requires reported horizontal accuracy above zero and at most 60 m. `DeviceLocation` ignores duplicate and older timestamps across stream restarts, samples over 2 seconds in the future, and samples older than 30 seconds when browsing or 10 seconds during guidance. Within a 30-second window, guidance also rejects jumps beyond 70 m/s plus both reported accuracy radii. These are filtering thresholds to validate on physical devices.
- **Signal recovery** requests a single high-accuracy position after 12 seconds of silence in guidance or 20 seconds for a preview or missing first fix. A fresh stationary measurement keeps guidance active. The check times out after 8 seconds. A failure freezes guidance at the last good location. If a stream closes during preview or guidance, the app retries after 2, 5 and 15 seconds without requesting permission again. While hidden, only a live drive with native background support keeps these checks. Simulation and sign-out cancel them. A later result cannot supersede a newer stream update. The regression tests in `test/gps_reliability_test.dart` use a controlled clock and synthetic GPS fixes.
- **Start Navigation** follows the device on an eligible road route and shows the next Mapbox instruction. When blocked, the primary control shows readiness or a recovery action. **Map options → Simulate drive** explicitly starts a labelled preview independent of GPS. Confirmed deviations during live guidance trigger a road calculation from the latest GPS position. The app keeps the old route until a feasible replacement matches the driver's location. Rejoining, losing GPS or ending the drive invalidates pending results. Visual guidance remains available if speech fails.
- **Background navigation** uses `ph.evyahe/background_navigation` and one existing geolocator stream. Only a signed-in live drive with location access can start it in the foreground. The native hosts receive the turn, distance and trip summary from Flutter. They do not receive the route geometry or account details. Changed turns and pauses publish immediately. Other changes are limited to four-second intervals or one second within 150 m. Native displays use a 30-second expiry to suppress outdated guidance. Ending the trip, arrival, permission loss, sign-out and disposal release background resources. Route previews and simulations never start a service.
- **Android** promotes `NavigationService` to a [location foreground service](https://developer.android.com/develop/background-work/services/fgs/service-types#location) during the drive. Its single navigation notification respects lock-screen privacy. The app requests [notification permission](https://developer.android.com/develop/ui/views/notifications/notification-permission) on Android 13+ on the first eligible drive. A refusal leaves GPS and voice available. No always-on location grant is requested.
- **iOS** enables [background location updates](https://developer.apple.com/documentation/corelocation/cllocationmanager/allowsbackgroundlocationupdates) and the location indicator only for guidance. The Runner background modes cover location and spoken audio. The [Live Activity](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities) uses the embedded `DriveActivity` extension on iOS 16.2+. Sign the extension bundle `ph.evyahe.evyahe.DriveActivity` with the same team as Runner for device builds. On earlier systems or with Live Activities disabled, spoken guidance works independently.
- **Reroute recovery** ignores fixes with a measured speed below 1 m/s when confirming a deviation. A transient failure permits one automatic retry per deviation after the 30-second request cooldown and at least 50 m of further movement from the failure position. Manual retry remains available.
- **Traffic updates** use the existing Mapbox Directions function on accepted live GPS updates more than 100 m from the next stop or destination. The interval is five minutes, shortened to three when progress falls at least 90 seconds behind. Only matching remaining geometry and leg distances can update driving times. The app accounts for travel during the request, keeps planned charging time and ignores stale replies. A timeout after 12 seconds leaves the existing estimates in use.
- **Charging stops during navigation** use the active route's leg distances. A live stop becomes actionable up to 15 m before the waypoint after the preceding turn. The arrival window extends 50 m past the waypoint to tolerate drift. An off-road fix within 45 m of the station can also match after an approach within 150 m along the route. The stop sheet shares the battery artwork and links to the existing queue. Only explicit confirmation saves the reading for the active trip's vehicle. Skipping or passing a stop never grants planned energy. The remaining trip uses the same road planner, route validation, timeout and late-response protection as rerouting. It excludes resolved stations for the rest of the drive.
- **Voice guidance** uses the shared navigation session. `RouteAnnouncement` selects the next turn, charging stop or destination from the same progress used by the banner. New maneuvers are spoken once, with reminders at 500 m and 80 m when the previous cue was sufficiently far away. A GPS jump triggers only the current prompt. A suspect off-route fix stops the old instruction immediately. Confirmed reroutes, loss of location and recovery have separate announcements.
- **Speech playback** uses the Flutter method channel `ph.evyahe/navigation_voice`. The native handlers in `ios/Runner/NavigationVoice.swift` and `android/app/src/main/kotlin/ph/evyahe/evyahe/NavigationVoice.kt` replace pending instructions using AVSpeechSynthesizer and Android TextToSpeech. Speech is enabled by default during live drives, including while locked. Tap the banner to repeat a cue or the speaker to toggle mute. Mute is session-local. Simulations and trip reviews stay silent.
- **Audio interruptions** use [Android audio focus](https://developer.android.com/media/optimize/audio-focus) and the [iOS voice prompt audio session](https://developer.apple.com/documentation/avfaudio/avaudiosession/mode-swift.struct/voiceprompt). A prompt can temporarily lower other audio. On transient loss the native host stops playback and keeps only the latest pending reply. A system recommendation to resume returns `refresh`. If focus is unavailable or the wait reaches 30 seconds, `busy` allows a retry after eight seconds. Both require a new position for the same live drive. A new turn, approach reminder or manual repeat can take priority. An explicit stop, permanent loss or unplug event cancels the pending prompt. The existing retry control handles speech engine failures.
- **Voice checks** cover focus recovery, missed turns, GPS loss, lock and unlock, mute, manual repeat and trip cleanup in `test/gps_reliability_test.dart` and `test/route_motion_test.dart`. Native iOS tests cover device removal, audio reset and resumption decisions. For physical validation, interrupt an instruction with a call, pass the turn and reconnect audio with the phone locked. Verify the current cue, other audio levels, the speaker control and that ending a drive prevents speech from resuming.

## 8. Configuration and secrets

| Item | Where | Committed |
|---|---|---|
| Supabase URL and publishable key | `supabase.json` (template `supabase.example.json`) | no |
| Mapbox public token `pk.…` | `mapbox.json` (template `mapbox.example.json`); built into the app | no |
| `MAPBOX_SERVER_TOKEN` | Supabase Edge Function secrets | no |
| `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` | provided to Edge Functions by Supabase | no |
| Legacy anon key in the news schedule | `cron.job` command on the live database | no (placeholder in `schedule_news.sql`) |
| Dedicated news job credential | Vault `news_cron_secret` and Edge Function secret `NEWS_CRON_SECRET` | no |
| OAuth redirect | `ph.evyahe.evyahe://login-callback` (iOS URL scheme and Android intent filter) | yes |
| Bundle id | `ph.evyahe.evyahe` on iOS and Android | yes |
| Permissions | iOS location when in use and photo library. Android internet, fine and coarse location, location foreground service and notifications | yes |

## 9. Build, test and verify

```bash
flutter pub get
flutter analyze
flutter test
flutter run --dart-define-from-file=supabase.json --dart-define-from-file=mapbox.json
```

On this Mac, `build/` is a symlink to `~/Library/Caches/evyahe-build` because iCloud Desktop sync breaks iOS code signing; `flutter clean` removes it and it must be recreated (`README.md`). Android builds are not set up here (Android SDK command-line tools missing).

Test suite (61 tests, all passing on 5 December 2026; `flutter analyze` reports no issues):

| File | Tests | Covers |
|---|---|---|
| `test/backend_test.dart` | 20 | `AppState` against a fake store: sign-in, writes to the right tables, rejected writes, role checks before sending, row folding and private counts, server-side notifications and request order, live queue refresh (time window, merge without duplicates, new reports added), status reports sent with their device id, routing through the Edge Function |
| `test/mapbox_test.dart` | 11 | polyline decoding, road recomputation of battery and feasibility, fallback to estimates, device location inside and outside Luzon, Route here hand-off |
| `test/route_test.dart` | 10 | route options: direct and with stops, reserve, start point, limits, progress helpers, estimate flag |
| `test/profile_test.dart` | 10 | profile edits, usernames, charging and notification preferences, station name privacy, photos, password in sample mode, the new-password rule |
| `test/widget_test.dart` | 10 | charging rules (range, recommendation, fallback), a trip beyond range through the shared planner, vote counting (single, tie, ranked, invalid ballots), event route check, cost comparison |

Database rules were checked by hand on the live project by acting as different users inside rolled-back transactions; there are no automated SQL tests.

## 10. External services and limits

| Service | Used for | Free allowance (Mapbox pricing page) | Guard in EVyahe |
|---|---|---|---|
| Mapbox Maps SDK | map | 25,000 monthly active users | none needed |
| Mapbox Search Box | destination search | per-request free tier | 3-character minimum, 450 ms debounce |
| Mapbox Directions | road routes | 100,000 requests a month | server-side, 60 handled requests per user per hour, 3 per plan |
| RSS feeds | news | n/a | once a day, 30-minute minimum gap |
| Supabase | everything else | Free plan | row-level security; PostgREST returns at most 1,000 rows per request by default, so the app pages its reads |

## 11. Review findings

Found in this review and verified against the code and the live project. Findings 1 to 7 were fixed on 5 December 2026; 8 to 13 are open.

| # | Finding | Status | What changed |
|---|---|---|---|
| 1 | Unbounded tables (`status_reports`, `notifications`, `reviews`, `helpful_votes`, `replies`, `audit_log`) were loaded with one unordered `select()`; past 1,000 rows the API returns only 1,000, so station status could be wrong and notifications could go missing. The 60-second refresh re-downloaded every status report | Fixed | Reads are paged in key order (`SupabaseStore._rows`, `tableKeys`); notifications, audit log and news load their newest rows (`latestRows`); status reports load 90 days (`statusReportWindow`); the refresh asks only for reports newer than the last one seen and merges by id (`StatusReport.id`, `applyStationActivity`). 3 new tests |
| 2 | Trip check used a separate one-stop, straight-line planner (`ChargingRules.planTrip`) that could disagree with the Route tab | Fixed | `TripCheckScreen` uses `AppState.routeService`, the Route tab's planner, with the profile's reserve and charge-to level, and shows the option the Route tab recommends. `planTrip`, `TripPlan` and `TripResult` were removed; the test now checks the shared planner. Verified in the web preview: both screens give the same option |
| 3 | The audit entry said "and deleted the submitted document", and the verification screens promised deletion, though no document is uploaded | Fixed | Audit text is now "Verified/Declined owner <name>"; the admin and profile screens say upload is not connected and the admin may contact the owner (`app_state.dart`, `admin_screen.dart`, `profile_settings_screens.dart`, sample audit entry) |
| 4 | A reporter could create a content report with any status | Fixed | Migration `20261205000009_report_status_on_insert.sql`, applied to the live project: new reports must be `open` with a community or `escalated` without one. Checked live as a signed-in user in a rolled-back transaction: the two valid cases were allowed, the four invalid ones refused |
| 5 | Leaked-password protection is off | Partly fixed | It needs the Supabase Pro plan and the project is on Free. New passwords now need 8 characters with letters and digits in the app (`isStrongPassword`, sign-up and password change, 1 new test). Still to do by the project owner: set Authentication > Sign In / Providers > Email > Password requirements to minimum 8 and "Letters and digits" so the server enforces it too |
| 6 | Every route request counted toward the hourly limit, even when Mapbox failed | Fixed | `mapbox-directions` version 3 logs usage after calling Mapbox and counts only requests Mapbox handled; network failures and Mapbox 5xx errors are not counted. "No route" replies still count, so unroutable requests cannot bypass the limit. Verified live: one road route planned, one `api_usage` row |
| 7 | Migration 8 scheduled a cron job without enabling pg_cron, so a fresh migrations-only setup failed there | Fixed | Migration 8 now starts with `create extension if not exists pg_cron with schema pg_catalog;` |
| 8 | The live migration history (now 10 entries) differs from the repository (9 files) by the separate `avatar_read_policy` entry | Open | Database matches; repair the history with the Supabase CLI if a tool reports drift |
| 9 | New provider listings take the provider's device location as the business location | Open | `app_state.dart` `saveListing`; geocode the address or let the provider place the pin |
| 10 | The reserve and charge-to sliders save on every step while dragging | Open | `route_screen.dart` battery sheet; save on drag end |
| 11 | Battery persistence | Resolved | Local readings are scoped to the account and selected vehicle model. |
| 12 | `stations_near_line()` is unused and its comment still mentions the Google Routes API | Open | `20261116000001_schema.sql:350`; the stale comment in `charging_rules.dart` was corrected with finding 2 |
| 13 | The 12 role and counting helpers are callable through `/rest/v1/rpc` by signed-in users (security advisor warning 0029) | By design | Each answers only about the caller or returns what the caller may see; no change |

## 12. Not built or not connected

- Photo and document upload for concerns and ownership proof (verification records a request only).
- Google and Apple sign-in providers (code present, providers off).
- Real station, vehicle and provider datasets: all current data is sample data marked "Sample data".
- Vehicle records and the platform-wide analytics dashboard (M5).
- Privacy preferences (hide vehicle, hide name on station reports) are applied by the app only; profiles remain readable to signed-in users at the database level.
- Physical-device validation of locked navigation, including audio interruptions, power saving, network loss and long drives.
