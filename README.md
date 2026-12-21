# EVYAHE

A community-centered information system for electric vehicle owner communities in the Philippines. Flutter app for iOS and Android.

Requirements come from the approved EVyahe proposal: six modules (M1 to M6) and features F1 to F32. A read-only copy for developers is kept outside this repository in `~/Desktop/EVyahe Thesis/Proposal Reference/EVyahe-Proposal.md`. The app runs on a Supabase backend, or on bundled sample data when started without backend settings. Maps, place search and road routing use Mapbox, limited to Luzon (setup: `docs/mapbox-setup.md`).

Developer docs are in `docs/`: `system-documentation.md` (how the whole system works, as reviewed on 5 December 2026, with review findings), `mapbox-setup.md` (Mapbox tokens, limits and pricing), `codebase-assessment.md` (feature status against F1 to F32 and the prioritized roadmap) and `ui-rules.md` (motion and interaction rules). Design references (screenshots and icon sources) are in `../design-references/`.

## Run

```bash
flutter pub get
flutter run
```

```bash
flutter test
```

The sign-in screen offers one sample account per role: member, community leader, guest, service provider and platform administrator.

### Building on a Mac with iCloud Desktop sync

If the project sits in a folder that iCloud syncs (Desktop or Documents), the iOS build fails with `Uncategorized (Xcode): Exited with status code 255`. The verbose log shows `Failed to codesign ... Flutter.framework` and `resource fork, Finder information, or similar detritus not allowed`: iCloud tags the built framework folder with metadata that code signing rejects.

On this machine `build` is a symlink to `~/Library/Caches/evyahe-build`, which iCloud does not sync, and the build works. `flutter clean` deletes that symlink, so recreate it afterwards:

```bash
mkdir -p ~/Library/Caches/evyahe-build && rm -rf build && ln -s ~/Library/Caches/evyahe-build build
```

Moving the whole project to a folder outside iCloud (for example `~/Developer/evyahe`) removes the problem for good and needs no symlink.

## Navigation

Five tabs, icons only, with Home in the middle and shown first. Home is larger than the others, in a round button with a thin cyan ring that fills with the teal-to-cyan brand gradient while active. The other active tabs get a soft cyan disc and a small navy dot. Each tab keeps its name for screen readers and a long-press tooltip.

| Role | Tabs |
|---|---|
| Member, leader, guest | Community, Route, **Home**, Services, Profile |
| Service provider | Listings, Route, **Home**, Services, Profile |
| Platform administrator | Admin, Community, **Home**, Route, Profile |

- **Home** is the EV news feed under the EVyahe logo, with search and notifications. It has no module shortcuts; the tab bar reaches every module.
- **Community** holds groups, discovery and events. Events have no tab of their own; each community and tribe also has its own Events tab.
- **Route** is the map: stations, route planning and the navigation view.
- **Services** is the service and parts directory plus the cost comparison.
- **Profile** is the account: photo, name and username, My EV and charging preferences, communities and activity, notification and privacy preferences, password, sign out.

Inside a module, functions are switched with text tabs (bold label, short teal line under the active one), not pills or outlined buttons. `PillRow` and `SegmentedTabs` in `lib/core/widgets/basics.dart` are the only two tab styles. `ChoicePill` is kept for form choices such as a category or tags, not for navigation.

## Modules

The six modules of the approved proposal, and where each lives. Code comments still use the earlier five-module numbering in places; the table below is the reference.

| Module | Features | Where | What it covers |
|---|---|---|---|
| M1 EV Charging and Routes | F1–F4 | `lib/features/route`, `lib/features/charging/station_detail_screen.dart`, `tools_screens.dart` (range and trip checks) | Ranked compatible stations, status reports and queue check-ins, round-trip range check, trip planning with up to two charging stops and a safety reserve, "Route here" from stations, providers and trip checks into the Route tab |
| M2 EV After Sales Market | F5–F9 | `lib/features/charging/services_screen.dart`, `provider_detail_screen.dart`, `lib/features/provider` | Cross-brand directory of verified providers and sellers, search and filters, provider listings, tribe recommendations |
| M3 EV Community | F10–F14 | `lib/features/engagement/discussion_screens.dart`, reviews in `lib/features/shared` | Tagged discussions and Q&A, replies, station and provider reviews, helpfulness votes, verified-owner labels, content reports |
| M4 Community Engagement Hub | F15–F20 | `lib/features/community`, `lib/features/events`, `lib/features/engagement/proposal_screens.dart`, `voice_screens.dart` | Communities and tribes with roles, join requests, announcements, events with each attendee's vehicle and a route check, proposals and polls, concern board and concern summaries |
| M5 Analytics | F21–F27 | `tools_screens.dart` (cost comparison), `lib/features/admin/insights_screen.dart` | Home, public charging and fuel cost comparison; coverage and station reliability on the leader dashboard. Vehicle records and the platform dashboard are not built yet |
| M6 Admin | F28–F32 | `lib/features/admin` | Roles, approvals of communities and listings, owner verification, moderation queue, reference data, audit log |

See `docs/codebase-assessment.md` for which features are done, partial or missing.

## Structure

```
lib/
  core/       theme (colors, motion), reusable widgets, formatting
  data/       models and sample data
  domain/     rules as plain functions: charging, event route check, voting, costs
  state/      AppState: records, role rules (RBAC) and every action
  features/   one folder per module, plus auth, shell, home, profile, shared
```

The rules in `lib/domain` have no Flutter or backend dependencies, so they can move into Supabase Edge Functions unchanged. Each public method on `AppState` maps to one backend operation.

## EV news

Home shows EV news, Philippine coverage first. It is an addition outside modules M1 to M6.

- The Edge Function `supabase/functions/fetch-ev-news` reads the RSS feeds listed in the `news_sources` table and stores each item in `news_articles`. A database schedule runs it every day at 6:00 AM Philippine time (`supabase/schedule_news.sql`).
- Sources today: Google News (Philippine EV search), CarGuide.PH, Top Gear Philippines and Electrek (world). General motoring feeds are filtered to stories that mention EV terms. To add or drop a source, edit `news_sources`.
- Only what the feed publishes is stored: headline, a summary of up to 300 characters, the image link and the link to the original. The article page shows that, then opens the full story on the publisher's site in an in-app browser. Article bodies are never copied.
- Without a backend the feed shows placeholder items marked "Sample".

## Route planning: what is real and what is simulated

| Part | Status |
|---|---|
| Stations, connector compatibility, status reports, queue | Real data and rules |
| Battery, range, safety reserve, charging stops, battery on arrival | Real rules (`lib/domain/route_planner.dart`, `charging_rules.dart`) |
| Live queue on the map | Check-ins and status reports reload every 60 s while the Route tab is open |
| The map | Mapbox Standard style with a Mapbox token; otherwise a schematic grid (`lib/features/route/ev_map.dart`) |
| Device location | GPS in Luzon; otherwise a fixed point in Makati, explained on screen |
| Distances, travel times, route lines, turn instructions | Mapbox Directions when signed in (Edge Function `mapbox-directions`); otherwise **estimated** from straight-line distance and labelled |
| Movement in the navigation view | Follows the device on a road route; otherwise **simulated** and labelled |
| Destination search | Stations, providers and preset places, plus Mapbox Search Box results with a token |

See `docs/mapbox-setup.md` for tokens, secrets, limits and pricing.

### How trips with charging stops are planned

The user picks a start (current location by default) and a destination, and sets the battery level, a safety reserve (default 10%) and the level to charge to at each stop (default 80%). The planner then:

1. Checks whether the vehicle reaches the destination with the reserve still in hand. If so, Direct is offered first, plus up to two top-up options on the way.
2. Otherwise it picks a compatible station within 2 km of the remaining route that the vehicle can reach above the reserve and that brings it closer, charges there, and repeats, up to two stops. A charger near the start is allowed (charge before leaving); a charger at the destination is not a stop.
3. It builds up to three options this way: fewest stops, fastest chargers, and most reliable by recent status reports. Stations reported not working in the last 24 hours go last. Each option shows driving and charging time, extra distance against driving direct, the battery level on reaching each stop and on arrival.

With road routing available (`MapboxRouteService` in `lib/domain/mapbox_routes.dart`), the stop choices above stay the same, and each option is then sent to Mapbox Directions (`driving-traffic`) through the Edge Function. Battery at each stop, charging time, feasibility, detour and total time are recomputed from the road legs, so an option that only worked on straight-line distance is marked not feasible. The Mapbox token stays on the server, and each user is limited to 60 Directions requests an hour.

The approved proposal allows up to two charging stops for trips (`EstimatedRouteService.maxStops`) and one planned stop for event route checks. The navigation view shows the next Mapbox turn instruction and follows the device location. Navigation stays inside the app; there is no hand-off to another maps app.

## Google and Apple sign-in

The sign-in screen shows a "Continue with Google" or "Continue with Apple" button only when that provider is switched on in Supabase, so there are no dead buttons. To switch one on:

1. Supabase dashboard, Authentication > Sign In / Providers: enable Google (needs an OAuth client from Google Cloud Console) or Apple (needs the paid Apple Developer Program, a Services ID and a key).
2. Authentication > URL Configuration: add `ph.evyahe.evyahe://login-callback` to the redirect URLs. The iOS and Android projects already register that scheme.

This path is written but has not been run, because no provider is enabled yet.

## Supabase backend

The app runs in one of two modes, chosen at build time:

- **Sample data** (default): no backend, a sample account picker, data resets on restart.
- **Supabase**: email sign-in and registration, records loaded from the database, every action saved to it.

The project `evyahe` (Singapore region) already has the nine migrations, the seed data, the news function and its daily schedule applied, and `supabase.json` on this machine points at it. A teammate setting up from scratch does this:

1. Create a project at supabase.com, or get access to the existing one.
2. In the SQL editor, run these files in order (skip if using the existing project):
   - `supabase/migrations/20261116000001_schema.sql` (tables, PostGIS)
   - `supabase/migrations/20261116000002_policies.sql` (role rules as row-level security, triggers)
   - `supabase/migrations/20261116000003_function_privileges.sql` (limits who can call the helper functions)
   - `supabase/migrations/20261117000004_news.sql` (news tables and sources), then deploy `supabase/functions/fetch-ev-news` and run `supabase/schedule_news.sql`
   - `supabase/migrations/20261117000005_profile_settings.sql` (username, photo, charging, notification and privacy preferences; the `avatars` storage bucket and its policies)
   - `supabase/migrations/20261120000006_privacy_rules.sql` (private membership lists, secret ballots and private RSVPs; see below)
   - `supabase/migrations/20261130000007_server_notifications_and_guards.sql` (notifications created by database triggers, ballot validation, RSVP and vote guards, event capacity)
   - `supabase/migrations/20261130000008_api_usage.sql` (usage log for the per-user routing limit), then deploy `supabase/functions/mapbox-directions` and set its `MAPBOX_SERVER_TOKEN` secret (see `docs/mapbox-setup.md`)
   - `supabase/migrations/20261205000009_report_status_on_insert.sql` (new content reports start as open, or escalated for reviews)
   - `supabase/seed.sql` (sample vehicles, stations, providers and reference data)
3. Copy `supabase.example.json` to `supabase.json` and fill in the project URL and publishable key from Project Settings > API. `supabase.json` is ignored by git.
4. Run the app with the settings:

   ```bash
   flutter run --dart-define-from-file=supabase.json
   ```

5. Register an account in the app. To make it the platform administrator, run in the SQL editor, with the user's id from Authentication > Users:

   ```sql
   update public.profiles set role = 'admin' where id = '<user id>';
   ```

Supabase asks new users to confirm their email by default. For development you can turn that off under Authentication > Sign In / Providers > Email.

Passwords: the app asks for at least 8 characters with letters and digits for new passwords (`isStrongPassword`). Set the same rule on the server under Authentication > Sign In / Providers > Email > Password requirements (minimum length 8, "Letters and digits"), so it holds for any client. Leaked-password protection (HaveIBeenPwned) needs the Supabase Pro plan; the project is on the Free plan.

How it fits together:

- `lib/data/remote/remote_store.dart` is the interface the app depends on; `supabase_store.dart` implements it.
- `lib/data/remote/row_mapping.dart` converts database rows to models and back.
- `AppState` applies a change in memory first, then sends it. If the server rejects it, the user sees the message and the records reload. Pull down on any tab to reload.
- The role rules are checked twice: in `AppState` so the screens hide what a role cannot do, and in the row-level security policies so the server refuses it regardless.

Privacy rules, from Section 3.11 of the proposal:

- **Membership lists** are readable only by a community's own members and by administrators. Everyone else gets a member count from `member_counts()`.
- **Votes** are secret: each member can read only their own vote. Poll results are counted from `poll_ballots()`, which returns the other ballots without voters, sorted by content so the order gives nothing away.
- **RSVPs**, which hold the attendee's vehicle and starting battery level, are readable only by the attendee and the event's organizers (its creator and the community's leaders and officers). Everyone else gets a head count from `event_attendance()`.

The app loads these three functions with the tables (`remoteFunctions` in `row_mapping.dart`) and shows counts with `Community.memberCount`, `CommunityEvent.attendeeCount` and `Proposal.ballots`. The rules were checked on the live database as an outsider, a member and a leader.

Known limits of this first version:

- Notifications are created by database triggers from the action that causes them; users cannot write notifications for each other. The app adds them locally only in sample-data mode.
- Ballots are validated against their poll, RSVPs and votes cannot be moved to another event or poll, and event capacity is enforced in the database.
- All visible records load at sign-in, each table fetched in pages of 1,000 rows in key order so none is cut off at the API's row limit (`SupabaseStore._rows`). Status reports load for the last 90 days only; notifications (newest 200), the audit log (newest 500) and news (newest 300) load only their newest rows. The 60-second station refresh fetches only check-ins and reports newer than the last one seen. Loading everything is fine at test scale; move to on-demand loading before communities grow large.
- Privacy preferences (hide my vehicle, hide my name on station reports) are applied by the app. Profiles stay readable to every signed-in user at the database level, so a determined user could still read them.
- Profile photos go to the public `avatars` bucket (2 MB, images only). Each user can write only inside a folder named after their own id; anyone with the link can view a photo.
- Changing the password asks for the current one and signs in with it first, then sets the new one.
- Charging-stop choice still uses straight-line distance to pick candidates; only the chosen routes are checked on real roads. `stations_near_line` in the schema could later pick candidates along the road line itself.
- The navigation view shows turn instructions as text; there is no voice guidance or automatic re-routing when the driver leaves the route.

## Not connected yet

- **Supabase Storage** for concern photos and ownership proof. Storage is used for profile photos only.
- **Photo and document upload** for concern evidence and ownership proof. Profile photos can be uploaded, changed and removed (`image_picker`, gallery only).

Station, provider, vehicle and rate records in `lib/data/seed_data.dart` are illustrative placeholders, not collected data.

## Design

Brand: the EVyahe identity guide. Palette: Electric Teal `#00E699`, Energy Cyan `#00B4D8`, Midnight Navy `#0B1120`, Pure White `#FFFFFF`, with derived tints (`lib/core/theme/app_colors.dart`). Teal and cyan are bright, so text on white uses navy or the darker `cyanDeep` and `tealDeep`; primary buttons use the teal-to-cyan gradient with navy text.

Logo and assets are SVGs in `assets/brand/` (the thunderbolt and the "Map Navy" destination pin), drawn by `BrandBolt` and `BrandLogo` in `lib/core/widgets/brand.dart`. The app icon and launch image are rendered from `tool/brand/*.svg`; after changing them, run `flutter test tool/brand/render_icons_test.dart && sh tool/brand/make_icons.sh`. Motion follows `docs/ui-rules.md` (`lib/core/theme/app_motion.dart`) and respects the device's reduce-motion setting.
