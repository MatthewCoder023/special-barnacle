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

The sample sign-in screen and account switcher offer member, community leader, guest and service provider accounts. The Admin console requires an authenticated Supabase account with the platform administrator role.

### Building on a Mac with iCloud Desktop sync

If the project sits in a folder that iCloud syncs (Desktop or Documents), the iOS build fails with `Uncategorized (Xcode): Exited with status code 255`. The verbose log shows `Failed to codesign ... Flutter.framework` and `resource fork, Finder information, or similar detritus not allowed`: iCloud tags the built framework folder with metadata that code signing rejects.

On this machine `build` is a symlink to `~/Library/Caches/evyahe-build`, which iCloud does not sync, and the build works. `flutter clean` deletes that symlink, so recreate it afterwards:

```bash
mkdir -p ~/Library/Caches/evyahe-build && rm -rf build && ln -s ~/Library/Caches/evyahe-build build
```

Moving the whole project to a folder outside iCloud (for example `~/Developer/evyahe`) removes the problem for good and needs no symlink.

## Getting started

Swipe through the three interactive examples or tap **Skip** to register. **Sign in** opens the existing account form. Demo actions never join groups, RSVP or change a saved battery reading.

New accounts get an optional guide after their first successful sign-in, including accounts that confirm email first. **Edit profile** and **My EV** open the real account settings where available. **Skip** and **Open Community** both dismiss the guide for that account. Existing accounts keep their usual start screen. Use **Profile → Getting started → Try the demos** to replay the examples anytime.

## Navigation

All accounts open on **Community**. Location access still waits until Route opens. A single teal-to-cyan circle with a white border follows the selected tab. It moves instantly when reduced motion is enabled. Each icon has a screen reader label and a long-press tooltip.

| Role | Tabs |
|---|---|
| Member, Leader, Co-Leader | Route, Marketplace, **Community**, Analytics |
| Guest | Route, Marketplace, **Community**, Analytics |
| Service provider | Listings, Route, **Community**, Services, Profile |
| Platform administrator | Home, **Community**, Route, Profile |

- Members, guests and providers open **News** from the document icon in Community. Administrators use Home. Members and guests open **Profile** from the header avatar. Providers and administrators use the Profile tab.
- **Profile → Admin tools** opens approvals, verification, moderation, reference data and the audit log for platform administrators. Losing that role closes the console and any open review. Group Leaders and Co-Leaders retain their group tools inside the groups they manage.
- **Community** holds groups, discovery, Forums, Petitions and events. Each community and Tribe also has its own Events tab.
- **Community → Chats** lists eligible members’ group and Tribe conversations with recent messages, unread counts and mute settings. Open the same conversation from its group header. The info menu links back to group details and members.
- **Route** is the map: stations, route planning and the navigation view.
- **Marketplace** retains the existing service and parts directory, provider details and reviews. The search button also finds stations, groups and events. Providers still see the directory under **Services**.
- **Analytics** includes the same cost comparison as Marketplace, the latest station conditions from the last 24 hours, the share of working reports over 90 days, and coverage by city. **My connector** filters for the selected vehicle. Open a city to inspect stations or plan a route. Leaders and Co-Leaders can open insights for groups they manage. All summaries use existing records and permissions.
- **Profile** shows the photo, name and signed-in email when available. **Edit profile → Account** shows the role and any verified ownership. The menu keeps My EV, charging preferences, communities and activity, notifications, privacy, password and sign out together.

Inside a module, functions are switched with text tabs (bold label, short teal line under the active one), not pills or outlined buttons. `PillRow` and `SegmentedTabs` in `lib/core/widgets/basics.dart` are the only two tab styles. `ChoicePill` is kept for form choices such as a category or tags, not for navigation.

## Modules

The six modules of the approved proposal, and where each lives. Code comments still use the earlier five-module numbering in places; the table below is the reference.

| Module | Features | Where | What it covers |
|---|---|---|---|
| M1 EV Charging and Routes | F1–F4 | `lib/features/route`, `lib/features/charging/station_detail_screen.dart`, `tools_screens.dart` (range and trip checks) | Ranked compatible stations, status reports and queue check-ins, round-trip range check, trip planning with up to two charging stops and a safety reserve, shared trip review and map selection, "Route here" from stations and providers |
| M2 EV After Sales Market | F5–F9 | `lib/features/charging/services_screen.dart`, `provider_detail_screen.dart`, `lib/features/provider` | Cross-brand directory of verified providers and sellers, search and filters, provider listings, tribe recommendations |
| M3 EV Community | F10–F14 | `lib/features/forums`, `lib/features/engagement/discussion_screens.dart`, reviews in `lib/features/shared` | Verified public Forums, group discussions and Q&A, replies, station and provider reviews, helpfulness votes, verified-owner labels, content reports |
| M4 Community Engagement Hub | F15–F20 | `lib/features/community`, `lib/features/events`, `lib/features/engagement/proposal_screens.dart`, `voice_screens.dart` | Communities and tribes with roles, join requests, announcements, events with each attendee's vehicle and a route check, proposals and polls, concern board and concern summaries |
| M5 Analytics | F21–F27 | `lib/features/analytics`, `lib/domain/station_coverage.dart`, `tools_screens.dart`, `lib/features/admin/insights_screen.dart` | Home, public charging and fuel cost estimates, station reports, connector matches, city coverage and authorized group insights |
| M6 Profile → Admin tools | F28–F32 | `lib/features/admin` | Roles, approvals of communities and listings, owner verification, moderation queue, reference data, audit log |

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

The News screen shows Philippine coverage first. Providers access it through Community and administrators through Home.

- The Edge Function `supabase/functions/fetch-ev-news` reads the RSS feeds listed in the `news_sources` table and stores each item in `news_articles`. A database schedule runs it every day at 6:00 AM Philippine time (`supabase/schedule_news.sql`).
- Before deploying the protected function, store the same randomly generated value of at least 32 characters in the project's existing Supabase Vault as `news_cron_secret` and in Edge Function secrets as `NEWS_CRON_SECRET`. Keep it out of the app, SQL files and logs. Run `supabase/schedule_news.sql` with the project placeholders filled in locally, then deploy `fetch-ev-news`. The legacy anon token still passes the gateway. The function separately checks the job credential or a signed-in administrator's current profile for manual POST requests.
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
| Movement in the navigation view | **Start Navigation** follows GPS on a road route. Only **Map options → Simulate drive** runs a labelled simulation. |
| Destination search | Stations, providers, recent destinations, preset places and map pins. With a token, Mapbox Search Box handles landmarks and Geocoding v6 handles explicit street addresses. |

See `docs/mapbox-setup.md` for tokens, secrets, limits and pricing.

### Reviewing a trip on Route

**Where to?** opens quick search and all recent destinations. **Plan trip** lets you set either endpoint first using the same search or a confirmed map pin. **Trip details** and **Trip check (list view)** open the same preview. Select an option to review its driving and charging time, estimated arrival if leaving now, and itinerary.

Open **Map options** at the top left to browse stations or find the nearest service provider. With a vehicle selected, you can also choose **Charge now**, filter stations by connector or check round-trip range. Members can report station status here. The station list shows the total and how many match your connector.

Tap the battery percentage to see its timestamp and adjust it to match the vehicle. EVyahe saves the latest manual reading on this device for each account and vehicle model. Switching back restores that model's reading. Without a reading, planning uses the 62% default. Estimates, simulations and check-ins leave the saved reading unchanged.

The optional [Tesla Model 3 pilot](docs/tesla-pilot.md) is disabled by default. In a configured pilot build, the approved driver can connect under **Profile → My EV** to use recent cached battery and charging observations. Manual entry remains available.

**View on map** keeps the selection without requesting directions again. A custom start is for simulation. Choose **Use current location** with GPS available to recalculate from the device before starting live guidance. Plans stay in memory. Closing a plan with only a starting point discards that draft.

### Comparing routes

The map and trip review share up to three options. Choose a card or tap a different route line in the preview. The selected road supplies the guidance steps. When the same trip refreshes, a manual choice stays selected if its road geometry and stops still match and it remains eligible.

The app excludes trips below the reserve and trips with a charger recently reported down from recommendations. Road data takes priority over offline estimates. Within each group, the app favors options that leave enough battery to return or reach a listed compatible charger while keeping the reserve. It then compares total driving and charging time, fewer stops, shorter distance and higher arrival charge. A feasible one-way trip remains selectable. With no eligible option, the preview shows no recommendation.

**Trip details** estimates the return by driving the selected route's distance again from the projected arrival level, without another charge. If that would use the reserve, the review shows the minimum battery needed to leave the destination or advises a charging stop for longer returns. It checks nearby chargers using estimated road distance. For plug-in hybrids these checks cover electric driving only. The app makes no extra Directions requests for these estimates. Actual return roads, charger access and availability may differ.

A direct Directions request can return up to two additional roads. When available, the shortlist keeps a viable charging itinerary alongside direct roads. Offline planning keeps the existing charging choices and does not invent alternative roads. See [Mapbox setup](docs/mapbox-setup.md) for the Edge Function rollout.

### Active navigation

**Start Navigation** follows the selected road using device location. Until a drive is ready, the main button shows the next step, such as enabling location, waiting for GPS, switching a custom start to your location or retrying road routing. If you have moved more than 100 m, refresh the route first. The battery reserve check still applies.

For testing, open **Map options → Simulate drive** on an eligible preview. The **Simulated** label stays visible even when GPS becomes available. End the simulation and start live navigation separately.

During live guidance, the map faces the direction of travel and leaves more road visible ahead at speed. It zooms closer near turns, charging stops and arrival. The arrow uses GPS course or direction inferred from reliable movement. It holds its direction at a stop. Before a direction is available the map stays north-up and the driver appears as a dot.

Pan or pinch to explore and tap **Resume following** to return to the latest position. Reduced motion makes camera and marker updates immediate. Previews and simulations stay north-up. The banner shows the next turn on the current leg or the next planned charging stop. Starting another route requires confirmation.

**Road matching** uses recent movement and direction of travel to distinguish nearby parts of the selected route. The phone and CarPlay align the marker with a close match and show the GPS position when the match is uncertain. A small drift at a stop or a reading just beyond a missed corner can leave the current turn visible until movement confirms it. Rerouting uses the measured position. Parallel streets and stacked roads can remain ambiguous with GPS alone.

In landscape, the trip panel moves beside the map when there is enough width. Rotating keeps the selected route and current drive. Scroll inside the panel to review longer route options or larger text. The main trip controls stay at the bottom. Tap a location warning to retry or hold it to read the full message.

Live guidance requests position updates every 5 m of movement. Browsing and simulation keep the 25 m setting. If the GPS stream goes quiet, EVyahe checks for a fresh position so a stop at a traffic light can keep guidance active. An unreliable fix, a failed check or a position more than 60 m off the route pauses guidance. The app keeps the last progress and resumes when a reliable fix returns to the route. Arrival requires both proximity to the road endpoint and progress through the last turn.

**Voice guidance** starts automatically on live drives on iOS and Android. Tap the maneuver banner to repeat the current instruction. The speaker control mutes guidance or turns it back on and reads the latest cue. Mute stays in effect across trips until you unmute, sign out or restart the app. If speech is unavailable, tap the crossed-out speech icon to retry. Visual instructions remain available.

The app uses English speech for turns, planned charging stops, location loss and recovery, rerouting and arrival. It stays silent during previews and simulations. Mute also applies while the phone is locked.

**Audio interruptions** can pause a spoken turn while the map and route continue. When the system allows speech again, EVyahe checks the next valid GPS update and reads the current instruction. Missed turns do not play back in a queue. Disconnecting an audio device stops the current prompt. Tap the banner to hear the latest instruction again.

**Background navigation** begins when you start live guidance with the app visible. You can switch apps or lock the phone. EVyahe uses the same GPS fixes for spoken turns, traffic checks, rerouting and charging stops. It stops background guidance on arrival, End route, sign-out or loss of location permission. Previewing a trip or simulating a drive never starts it.

- On Android, allow notifications to see the next instruction, distance and ETA. Declining the notification prompt leaves spoken guidance available.
- On iPhone, a Live Activity shows the same guidance on iOS 16.2 and later when enabled. Earlier supported versions can still give spoken instructions.
- A lost fix replaces the turn with a status message. Return to the app to resolve permission problems or review a charging stop. The phone's privacy settings can hide lock-screen details.

**Automatic rerouting** runs only during live guidance. Three off-route fixes with movement of at least 5 m between counted fixes and 10 m from the first confirm a departure. Moving more than 100 m back along the route also counts as a deviation. The app keeps the original route visible while it checks roads from the latest position to the same destination. It uses estimated remaining charge, including travel off the route, and prefers the remaining charging stops when they still work. A different feasible itinerary can replace them.

Returning to the route resumes guidance immediately and discards any pending reroute. After a temporary failure the app can try once more as you continue driving. **Retry** remains available to recalculate from the latest position. The app never switches a live drive to simulation. **End route** returns to the original preview.

**Arrival time** includes the remaining driving time and planned charging time. During live guidance, the app checks traffic on the selected roads about every five minutes, or sooner if progress slows. If the check fails or returns a different route, guidance continues with the previous timing. Trip previews and simulations assume charging to the planned targets. During a live drive, a fresh lower reading from the linked vehicle adjusts the estimate for the current leg. Confirm any charge gained at a stop with **Continue trip**.

**Live range checks** use the original vehicle and reserve. If a lower reading or a confirmed detour puts a battery-electric vehicle below reserve at the next stop or destination, the app checks new roads and charging stops from the current GPS position. It also checks alternatives if you keep driving toward a planned charger that becomes unavailable. Turn guidance continues during the check. If no suitable road is found, the existing route stays visible with a warning and **Retry**. Plug-in hybrids retain their electric-range warning without an automatic diversion for low charge alone.

Trip details estimate driving energy in kWh from the selected vehicle's rated consumption. For plug-in hybrids this is the energy needed to drive the route on electricity. During guidance, the estimated battery also highlights a projected shortfall against your reserve at the next charger or destination. Confirmed detours count toward consumption and the time needed to charge at the next stop. These estimates leave your saved battery reading and its timestamp unchanged.

### Continuing a live trip after a charging stop

- **Stop details** opens the next charging stop. **Station details and queue** opens its reports and check-in controls. Use **Back to trip** to return to the stop sheet. A queue check-in never changes the battery.
- At the stop, choose **Continue trip**, set the level shown on the vehicle and confirm it. EVyahe saves the reading for the vehicle that started the trip. Closing the sheet discards unconfirmed edits. Check out of the station queue separately.
- To skip a stop, choose **Skip stop** and confirm. For a charger reported unavailable, choose **Review stop** and **Find another route**. Passing the stop by more than 50 m also triggers a range check without adding charge.
- The app uses the latest GPS position, destination, vehicle, reserve and charge target to plan the remaining trip. Completed and skipped stations are excluded for this drive. Guidance resumes on a feasible road route. If the check fails, use **Retry**. Before passing a working charger, **Keep original stop** can undo an unsuccessful skip. At a stop you can enter a revised reading after charging further.

### How trips with charging stops are planned

The planner uses the selected starting charge, safety reserve (default 10%) and charge target (default 80%). Trip details show both total electric range and the distance available before reaching the reserve.

**Charge now** and the recommended station list apply the same reserve to a round trip. If none qualifies, the nearest compatible station reachable one way with the reserve can still appear. The list uses matching plug power and skips stations with a recent outage or no usable power rating. All stations remains available for browsing.

1. A direct trip within range can include optional top-ups. When charging is needed, the planner checks reachable chargers in travel order and looks for a complete one- or two-stop itinerary. Every leg must finish at or above the reserve. It skips stops that would add no energy.
2. A candidate must be within 2 km of the search line, have a compatible plug with known positive power and have no recent outage report. A charger near departure is allowed for a required stop. The destination itself is excluded. Progress, reported status, queue and compatible charging power help distinguish options.
3. Offline estimates use a straight corridor and the existing road-distance factor. When charging is needed, Mapbox routing first checks the direct road and looks for chargers along its geometry. The planner sends proposed waypoints back to Directions for actual leg distances. Optional top-ups on in-range trips can be checked in the first batch. The total stays within three Directions requests per plan and the existing hourly limit.
4. Trip details show the minimum whole percentage for the next leg, including the reserve. Charging times assume 80% of the highest compatible plug rating. Vehicle-specific charging curves, queue time and weather are excluded. Reports and queues can change before arrival.

The approved proposal allows up to two charging stops for trips (`EstimatedRouteService.maxStops`) and one planned stop for event route checks. The navigation view shows the next Mapbox turn instruction and follows the device location. Navigation stays inside the app; there is no hand-off to another maps app.

## Google and Apple sign-in

The sign-in screen shows a "Continue with Google" or "Continue with Apple" button only when that provider is switched on in Supabase, so there are no dead buttons. To switch one on:

1. Supabase dashboard, Authentication > Sign In / Providers: enable Google (needs an OAuth client from Google Cloud Console) or Apple (needs the paid Apple Developer Program, a Services ID and a key).
2. Authentication > URL Configuration: add `ph.evyahe.evyahe://login-callback` to the redirect URLs. The iOS and Android projects already register that scheme.

This path is written but has not been run, because no provider is enabled yet.

## Supabase backend

The app runs in one of two modes, chosen at build time:

- **Sample data** (default) uses a sample account picker without a backend. Sample records reset on restart. Locally saved battery readings stay separate from backend accounts.
- **Supabase**: email sign-in and registration, records loaded from the database, every action saved to it.

The project `evyahe` (Singapore region) already has the nine base migrations, the seed data, the news function and its daily schedule applied, and `supabase.json` on this machine points at it. The optional Tesla migration and functions are documented separately in the [pilot setup](docs/tesla-pilot.md). A teammate setting up from scratch does this:

1. Create a project at supabase.com, or get access to the existing one.
2. In the SQL editor, run these files in order (skip if using the existing project):
   - `supabase/migrations/20261116000001_schema.sql` (tables, PostGIS)
   - `supabase/migrations/20261116000002_policies.sql` (role rules as row-level security, triggers)
   - `supabase/migrations/20261116000003_function_privileges.sql` (limits who can call the helper functions)
   - `supabase/migrations/20261117000004_news.sql` (news tables and sources), then follow the [news schedule and deployment instructions](#ev-news)
   - `supabase/migrations/20261117000005_profile_settings.sql` (username, photo, charging, notification and privacy preferences; the `avatars` storage bucket and its policies)
   - `supabase/migrations/20261120000006_privacy_rules.sql` (private membership lists, secret ballots and private RSVPs; see below)
   - `supabase/migrations/20261130000007_server_notifications_and_guards.sql` (notifications created by database triggers, ballot validation, RSVP and vote guards, event capacity)
   - `supabase/migrations/20261130000008_api_usage.sql` (usage log for the per-user routing limit), then deploy `supabase/functions/mapbox-directions` and set its `MAPBOX_SERVER_TOKEN` secret (see `docs/mapbox-setup.md`)
   - `supabase/migrations/20261205000009_report_status_on_insert.sql` (new content reports start as open, or escalated for reviews)
   - `supabase/migrations/20261228000011_admin_access.sql` (protects escalated reports and prevents changing the report target during community review)
   - `supabase/migrations/20261229000012_community_membership.sql` (membership approvals, Tribe access and group permissions)
   - `supabase/migrations/20261229000013_group_role_notifications.sql` (Co-Leader wording for new role notifications)
   - `supabase/migrations/20261229000014_group_chat_foundation.sql` (private group messages, access rules and per-member read and mute preferences)
   - `supabase/migrations/20261229000015_group_chat_realtime.sql` (chat activity and access signals in the existing `supabase_realtime` publication)
   - `supabase/migrations/20261229115349_group_chat_images.sql` (private chat photos, Storage policies and image message function)
   - `supabase/migrations/20261229165721_group_chat_moderation_notifications.sql` (private message reports, group review and in-app unread alerts)
   - `supabase/migrations/20261229170917_public_forums.sql` (public forum posts and replies, verified publishing and paged reads)
   - `supabase/migrations/20261229172333_forum_feedback.sql` (private ratings, forum reports and audited moderation)
   - `supabase/migrations/20261229173921_group_petitions.sql` (private group petitions, review discussions and voting)
   - `supabase/migrations/20261229180223_public_petitions.sql` (publication, personal support, group endorsements and final outcomes)
   - `supabase/migrations/20261230041527_getting_started.sql` (offer the optional account guide to new profiles only)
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
- `AppState` waits for confirmation before granting group membership or roles. Most other edits appear immediately. If the server rejects a change, the user sees the message and the records reload. Pull down on any tab to reload.
- Apply the community membership and role notification migrations before deploying this client. The database consumes a join request when it admits the applicant and revokes Tribe access when the parent membership ends. Leaders manage rules and Co-Leaders from the group's settings and Members tab. Co-Leaders can review requests, remove ordinary members, and moderate content in their own group. The stored role remains `officer`. A Tribe leader needs a leadership handoff before leaving the parent group. Run `supabase/tests/community_membership.sql` in a disposable database after migrations. The test rolls back its fixtures.
- The shell, console and administrative actions check the active account against its loaded profile. Database row-level security checks the caller independently. Community leaders and officers can review open reports in their groups. Only administrators can finalize escalations. Test with `supabase/tests/admin_access.sql` in a disposable Supabase database after applying the migrations. It rolls back its fixtures.

#### Group petitions

- Open a community or Tribe and choose **Voice → Group petitions**. Participating members can draft when the group allows member proposals. Leaders and Co-Leaders can always draft in their groups. Starting from a concern copies its title and background without changing its supporters or the original concern.
- The author and group managers can see the draft. Submitting opens a group discussion. Returning to draft starts a new revision, so earlier comments cannot unlock voting on changed text.
- After a comment on the current revision, a Leader or Co-Leader sets the minimum turnout and opens a seven-day vote. This locks the petition text and discussion. Members can change their own vote until the deadline. While voting is open, only turnout and the viewer's own choice are shown.
- At the deadline, the server requires both the minimum turnout and more than half of votes in favor. Ties and insufficient turnout are rejected. Votes cast while eligible remain counted after a member leaves. A rejected petition can be revised as a new draft. Approval stays within the group until its Leader publishes the petition.
- The app loads private pages on demand through `group_petitions` and sends changes through `change_petition`. The private tables stay outside the shared snapshot and Realtime publication. Existing polls, concerns and position summaries retain their own workflows.
- Run `flutter test test/group_petitions_test.dart` and run `supabase/tests/group_petitions.sql` only in a disposable database. The SQL suite rolls back its fixtures.

#### Public petitions

- The originating Leader selects **Publish petition** in Voice. The server checks the current revision, Leader role and completed vote. Members' discussion, ballots and identities stay private. A published petition has a separate public number.
- Signed-in accounts can browse **Community → Petitions**, search by group, title, objective or `#number`, and read the outcome of a closed petition. The feed loads on demand. The existing module bar stays unchanged.
- Members can support or withdraw once per account. A Leader can confirm or withdraw one endorsement for each other group they lead. Endorsement counts the group once and leaves each member's personal choice untouched. Co-Leaders retain their internal review permissions.
- Use **Share petition** to copy a summary or send a reference to an accessible group chat. **View petition** opens the current public record. The originating Leader can close the petition with an outcome. Closing freezes both totals.
- `community_petitions` returns the public fields and `change_public_petition` authorizes writes. Direct table access is disabled. Run `flutter test test/public_petitions_test.dart test/navigation_motion_test.dart` and run `supabase/tests/public_petitions.sql` only in a disposable database.

#### Public Forums

- Community → Forums lets signed-in users, including guests, read and search titles and post text across groups. Filter by topic or select Unanswered for questions that have no replies. Public here means visible to signed-in accounts within EVyahe.
- Only members with verified ownership can publish and reply. The app uses the existing ownership verification flow. Database policies check the current profile on every insert. PostgreSQL assigns IDs, authors and timestamps. The app waits for confirmation and retains the draft on rejection.
- `AppState.forums` requests 20 posts or replies at a time, newest first, plus one record to detect another page. The cursor uses creation time and ID. `forum_feed` and `forum_thread` run with the caller's permissions. Neither public table is part of the global snapshot. Existing group discussions, replies and their membership rules are unchanged.
- Verified members can mark another reader's post or reply Helpful and Credible independently. Tap a selected rating to withdraw it. Only currently verified members count toward totals. Credibility represents reader opinion. There are no percentages or global reputation scores.
- The app calls `forum_feed_with_feedback` and `forum_thread_with_feedback` to load totals and the current user's choices with each existing page. Keep `forum_private` out of the exposed API schemas. Its ratings table has RLS enabled and no direct client grants or policies by design.
- Any signed-in reader can report someone else's contribution once. Profile → Admin tools → Moderation shows the report and loads the original post or reply on request. Dismissal leaves the contribution visible. Removing a post also removes its replies. Removing a reply keeps its parent post intact. The decision, related report closures and audit entry commit together.
- Run `flutter test test/public_forums_test.dart test/forum_feedback_test.dart`. Run `supabase/tests/public_forums.sql` and `supabase/tests/forum_feedback.sql` only in a disposable database. Both suites roll back their test data.

#### Group chats

Each approved community or Tribe uses its group ID as the conversation ID. Chat is enabled by default. A group Leader can disable it without deleting messages. Only signed-in platform members with current group membership can participate. Tribe membership also requires active parent membership. Public group visibility, an outstanding request or an administrator account alone grants no chat access.

- `AppState.groupChats` loads inbox previews and 40-message history pages on demand. Use the last message ID as the exclusive cursor for older pages. The global app refresh does not fetch chat data.
- Members see messages from the start of their current membership. Leaving clears personal read and mute preferences. Leaders and Co-Leaders can redact messages within their own groups. Redaction clears the text and keeps the message ID for pagination.
- Apply the membership and role migrations before migrations 14 and 15. Supabase Realtime publishes small change signals from `group_chat_activity` and `group_chat_access_changes`. Keep the message and preference tables out of the publication. The foreground inbox or conversation re-reads authorized rows after changes and reconnects. The open conversation checks its membership timestamp again before restoring history.
- Only viewing the latest end of a conversation advances its read position. The Community and News bells check counts when visible or resumed. Notifications shows up to 50 unmuted conversations and listens for activity while open. It receives group IDs, admission times and counts only. Opening an alert goes directly to its chat.
- Profile → Notifications → Community controls chat alerts alongside other community updates. Mute a conversation from Chats or Group details → Chat notifications. Muted conversations retain their unread counts in Chats. Device push delivery is outside this release.
- Use a received message’s menu to report text or a photo once. Leaders and Co-Leaders can open Group details → Reported messages and refresh the queue, dismiss individual reports or remove a message for everyone. They cannot review reports about their own messages. If no other moderator is eligible, the report stays pending. Removal closes all associated reports.
- `chat_private.message_reports` has no direct client grants or RLS policies. Keep this default-deny boundary. Authenticated functions check the current group, role and membership timestamp. The queue returns 30 reports per page without reporter identities. It reads the original message and private photo without copying them to public moderation, notifications or Realtime.
- Members can preview, remove or send one gallery photo with an optional caption. The app re-encodes pixels as a PNG up to 700 px on its longest side. The private `group-chat-images` bucket accepts PNGs up to 2 MiB. Downloads require a visible, unredacted message. Keep `chat_private` outside the exposed API schemas.
- The client attempts Storage cleanup after failed sends and redactions. Interrupted uploads or failed cleanup may leave inaccessible objects. Check for unlinked objects before removing any via the Storage API.
- Run `flutter test test/group_chat_test.dart test/group_chat_screen_test.dart test/group_chat_image_test.dart test/group_chat_moderation_test.dart test/community_refinement_test.dart`. Run `supabase/tests/group_chat.sql`, `supabase/tests/group_chat_images.sql` and `supabase/tests/group_chat_moderation_notifications.sql` only in a disposable database. The image suite simulates the Storage API with metadata fixtures. These suites roll back their fixtures.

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
- Charging-stop searches run locally against loaded stations. The two-stop limit and the Directions request budget can exclude other viable itineraries. A projected stop is only a candidate until Directions verifies its legs.
- Spoken guidance requires an available English system voice. A drive runs in memory. Force-quitting or system termination ends it. Battery restrictions, audio interruptions and system settings can affect delivery.

## Not connected yet

- **Supabase Storage** for concern photos and ownership proof. Storage is used for profile photos only.
- **Photo and document upload** for concern evidence and ownership proof. Profile photos can be uploaded, changed and removed (`image_picker`, gallery only).

Station, provider, vehicle and rate records in `lib/data/seed_data.dart` are illustrative placeholders, not collected data.

## Design

Brand: the EVyahe identity guide. Palette: Electric Teal `#00E699`, Energy Cyan `#00B4D8`, Midnight Navy `#0B1120`, Pure White `#FFFFFF`, with derived tints (`lib/core/theme/app_colors.dart`). Teal and cyan are bright, so text on white uses navy or the darker `cyanDeep` and `tealDeep`; primary buttons use the teal-to-cyan gradient with navy text.

Logo and assets are SVGs in `assets/brand/` (the thunderbolt and the "Map Navy" destination pin), drawn by `BrandBolt` and `BrandLogo` in `lib/core/widgets/brand.dart`. The app icon and launch image are rendered from `tool/brand/*.svg`; after changing them, run `flutter test tool/brand/render_icons_test.dart && sh tool/brand/make_icons.sh`. Motion follows `docs/ui-rules.md` (`lib/core/theme/app_motion.dart`) and respects the device's reduce-motion setting.
