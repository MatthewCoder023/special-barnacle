# EVyahe Codebase Assessment

> Update 2026-12-01: the map, search and routing use Mapbox, not Google Maps Platform, and the Google Maps hand-off was removed (navigation stays in the Route tab). See `docs/mapbox-setup.md`. The rest of this assessment is as written on 2026-11-30.

Date: 30 November 2026
Scope: the Flutter app in `evyahe/` (about 21,000 lines of Dart in 47 files), the Supabase backend in `evyahe/supabase/` (6 migrations, seed data, 1 Edge Function) and the live Supabase project `evyahe`.
Measured against: the approved proposal (six modules, features F1 to F32, Capstone 1 and 2 split in Section 3.12).

No code was changed during this assessment.

## 1. How it was checked

| Check | Result |
|---|---|
| `flutter analyze` | No issues |
| `flutter test` | 41 of 41 tests pass (route planning, charging rules, profile, backend mapping and role rules) |
| iOS simulator build against the live backend | Builds and launches; the saved admin session loads and the Route screen works |
| Live database | 7 migrations applied; 1 user, 0 communities, 0 events, 13 stations, 7 vehicles, 3 providers, 272 news articles |
| News pipeline | Edge Function `fetch-ev-news` is active; the daily cron job ran successfully (last fetch about 13 hours before the check; no failures in 7 days) |
| Supabase security advisor | 12 warnings that are intended (role helper functions), plus leaked-password protection switched off |
| Supabase performance advisor | 43 policies re-evaluate `auth.uid()` per row; 26 foreign keys without an index |
| Code reading | Every model, the app state, backend client, domain rules, all migrations and policies, and the feature screens relevant to F1 to F32 |

## 2. Architecture (what Fable 5 built)

- **Layers.** `lib/data` (models, sample data, Supabase mapping), `lib/domain` (pure rules: charging, route planner, voting, event route check, costs), `lib/state/app_state.dart` (one `ChangeNotifier` holding all records and every action), `lib/features` (screens by area), `lib/core` (theme and widgets).
- **Two modes.** With no build settings the app runs on bundled sample data and sample accounts. With `--dart-define-from-file=supabase.json` it uses Supabase Auth and PostgREST.
- **Data flow.** After sign-in the app loads every table the user may see in one pass (`SupabaseStore.load`). Each action changes the record in memory first, then queues the write to Supabase. If the server rejects it, the app shows the error and reloads.
- **Security model.** Row-level security on every table, role helper functions (`is_admin`, `can_manage`, and others), and triggers that stop users from changing their own role, approval status or verification. Membership lists, votes and RSVPs are private, and others see counts through security-definer functions.
- **Strengths worth keeping.** Clean separation of rules from screens; the domain rules are tested and free of Flutter; the RLS model is thorough and documented; the privacy rules from Section 3.11 are enforced in the database; the backend is swappable behind `RemoteStore`; the code is consistently formatted and commented.

**Naming gap.** The code, README and comments still use the older five-module numbering from the community revision (M1 Community and Tribe Management, M2 Engagement and Governance, M3 Events, M4 Charging and Services, M5 Admin and Insights). The functions themselves map onto the approved six modules, as shown in Section 3.

## 3. Alignment with the approved proposal (F1 to F32)

Status key: **Done** works as the proposal describes; **Partial** works but something in the proposal is missing; **Missing** not built; **Stand-in** simulated.

### M1 EV Charging and Routes (Capstone 1)
| Feature | Status | Notes |
|---|---|---|
| F1 Compatible station recommendations | Done (estimates) | Ranked by status report, queue and travel time; range filter; up to five shown |
| F2 Map of stations and providers | Stand-in | `ev_map.dart` draws a schematic grid, not a real map |
| F3 Status reports and queue check-ins | Done | Two-hour check-in expiry; report age shown |
| F4 Range check, trip planning (up to two stops), navigation hand-off | Partial | Logic done and tested; road distance and time are straight-line × 1.3 at 35 km/h; place search covers only sample places; hand-off to Google Maps works |
| Device location | Stand-in | `AppState.location` is a fixed point in Poblacion, Makati |
| Station data | Partial | 13 seeded stations; the proposal cites about 800 public stations from the DOE EVCS Locator |

### M2 EV After Sales Market (Capstone 1)
| Feature | Status | Notes |
|---|---|---|
| F5 Parts, batteries, tires and accessories listings | Partial | Listings are provider profiles (category, brands, list of services); there are no individual product or service listings |
| F6 Maintenance, repair, calibration and tire services | Partial | Only as free-text service names on a provider |
| F7 Warranty information and service availability | Missing | No warranty or availability fields; only free text in the description |
| F8 Search by category, vehicle model and location | Done | Category and brand filters, search |
| F9 Approved seller profiles, ratings and contacts | Done | Admin approval, reviews, contact |

### M3 EV Community (Capstone 1)
| Feature | Status | Notes |
|---|---|---|
| F10 Tagged discussions and questions | Done | Topic and vehicle-model tags; posted inside a community |
| F11 Station, provider and seller reviews | Done | Ratings, tags, text |
| F12 Replies and helpfulness votes | Done | |
| F13 Verified-owner labels and credibility points | Partial | Labels work; credibility points are not built |
| F14 Reporting and contribution timestamps | Partial | Reporting and moderation flow work; answers reviewed by moderators with a "last checked" date (SO5) are not built |

### M4 Community Engagement Hub (Capstone 1)
| Feature | Status | Notes |
|---|---|---|
| F15 Communities and tribes with roles | Done | Join policies, approval, verification requirement, leader and officer roles |
| F16 Events with each attendee's vehicle | Partial | RSVP with vehicle and battery works; calendar hand-off (a Phase 3 deliverable) is missing |
| F17 Group-drive route and charging stop check | Done (estimates) | One planned stop; uses a fixed 80% charge rather than the user's own charge-to setting |
| F18 Proposals and time-limited polls | Done | Single and ranked choice, quorum, deadline; see bug C2 |
| F19 Concern board with supports and evidence | Partial | Evidence photo is a yes/no flag; no image is stored |
| F20 Community concern summaries | Done | Dated summaries with concern and support counts |

### M5 Analytics (F21 in Capstone 1, F22 to F27 in Capstone 2)
| Feature | Status | Notes |
|---|---|---|
| F21 Home vs. public charging cost | Done | `CostComparisonScreen` |
| F22 EV vs. gasoline running cost | Done | Same screen, including PHEV and REEV electric share |
| F23 Charging coverage and station reliability | Partial | Shown on the leader dashboard for one community, not as a general Analytics view |
| F24 Battery health and performance trends | Missing | No owner vehicle records |
| F25 Maintenance, parts and warranty records | Missing | |
| F26 Vehicle software update history | Missing | |
| F27 Platform activity dashboard | Missing | The leader dashboard exists; there is no admin-wide dashboard |

### M6 Admin (Capstone 1)
| Feature | Status | Notes |
|---|---|---|
| F28 User accounts and role management | Done | Supabase Auth, RBAC through RLS |
| F29 Owner and seller verification | Partial | Sellers: done. Owners: "Submit proof" only flips the status to pending; no document is uploaded, yet the admin screen and audit log say the document was deleted |
| F30 CRUD and reference data updates | Partial | Database allows admin edits; the Reference tab is read-only and labelled "sample placeholders" |
| F31 Content approval and moderation | Done | Leader review, escalation, admin decision |
| F32 Data source tracking and audit logs | Done | Source and date on stations and reference data; audit log |

**Also built, not in the proposal:** the EV news feed on Home (Edge Function and daily cron), onboarding slides, profile customization. The paper does not yet mention the news feed.

**Summary for the Capstone 1 target (26 features):** 14 done, 9 partial, 1 missing (F7), plus two stand-ins (F2 map, device location). M4 is the most complete; M1 needs the Google Maps connection and real station data; M2 needs real listings.

## 4. Bugs and security findings

**Update, 30 November 2026:** C1, C2 and C3 are fixed by migration `20261130000007_server_notifications_and_guards.sql` (applied to the live project) and matching app changes. They were tested on the live database inside a rolled-back transaction.

| ID | Severity | Finding | Where |
|---|---|---|---|
| C1 | Critical | Any signed-in user can insert a notification for any other user (policy `send notifications ... with check (true)`). This allows spoofed or phishing notices. The comment in the migration acknowledges it. | `20261116000002_policies.sql:603` |
| C2 | Critical | Ballots are not validated: `votes.choice` only requires at least one element. A member who calls the API with an out-of-range index (for example `[99]`) makes `VotingRules.tally` throw a `RangeError` at `first[b.first]++`, which breaks the poll for everyone in the community. Single-choice ballots can also hold several options, and ranked ballots can repeat options. | `schema.sql` (votes), `community_rules.dart:149` |
| C3 | Critical | The update policies on `rsvps` and `votes` check only `user_id`, so a user can update their row's `event_id` or `proposal_id` to move it into an event or poll they could not join (cancelled event, other community). Event capacity is checked only in the app, so the database accepts RSVPs past capacity. | `policies.sql:449-458, 543-545` |
| H1 | High | The app loads whole tables with no ordering or limit. PostgREST returns at most 1,000 rows by default, so once a table passes that (status reports, helpful votes, notifications, news) records are silently dropped in no defined order. Every refresh also re-downloads everything. | `supabase_store.dart` `load()` |
| H2 | High | Privacy preferences are enforced only in the app. Every profile (vehicle, verification status, region, notification settings, "show vehicle" flag) is readable by every signed-in user through the API, so "Show my vehicle" and "Show my name on stations" can be bypassed. | `policies.sql:284` |
| H3 | High | Leaders and officers can add any user to their community without a request (`role = 'member' and can_manage`). | `policies.sql:308-314` |
| H4 | High | Owner verification records no proof, but the admin screen and audit log state that the submitted document was deleted. This is inaccurate for the paper's privacy section and for UAT. | `admin_screen.dart:256`, `app_state.dart:1361` |
| M1 | Medium | Reviews: no limit of one per user per target, and `target_id` is not checked to exist. | `schema.sql` reviews |
| M2 | Medium | 43 RLS policies call `auth.uid()` per row, and 26 foreign keys have no index (Supabase performance advisor). Not a problem at UAT scale, but cheap to fix. | policies, schema |
| M3 | Medium | Leaked-password protection is off in Supabase Auth. | Auth settings |
| M4 | Medium | Live database has a migration (`avatar_read_policy`) that is not in the repository as its own file; its policy is folded into `profile_settings.sql`. Re-creating the database from the repo works, but the history differs. | `supabase/migrations` |
| M5 | Medium | Event route check uses a fixed 80% charge at the stop instead of the attendee's charge-to preference. | `community_rules.dart:62` |
| L1 | Low | `check_ins.created_at` and `content_reports.status` can be set by the client on insert. | policies |
| L2 | Low | Empty stray folder `evyahe/build 2`; default Flutter comments still in `pubspec.yaml`. | |
| L3 | Low | Four very large files (`route_screen.dart` 1,578 lines, `app_state.dart` 1,423, `community_detail_screen.dart` 1,171, `basics.dart` 977). They work; split only when a change needs it. | |

## 5. Prioritized development roadmap

Ordered so Capstone 1 (26 features by the April 2027 review) is met first. Each task builds on the existing code; no rewrite is proposed.

### Critical (before any user testing)
1. **C1 Notifications:** replace the open insert policy with database triggers (or one security-definer function) that create notifications for announcements, approvals, poll results, event changes and reviews. Remove `_notify` writes from the app, keep the preference checks in the trigger.
2. **C2 Ballots:** add a trigger that checks each choice is within the option count, unique, and exactly one for single-choice polls; make `VotingRules.tally` ignore invalid ballots. Add a test.
3. **C3 RSVP and vote updates:** stop `event_id` and `proposal_id` from changing on update (trigger or column-level grant); enforce event capacity in the database.
4. **Device location:** use the phone's location (with permission and a manual fallback) instead of the fixed Makati point. Every M1 result depends on it.
5. **Google Maps Platform:** real map, place search, and road distance and time through a Supabase Edge Function (the key stays on the server, as Section 1.6.2 describes). Keep the current estimates as the fallback.
6. **Station data:** import the DOE EVCS Locator list with source and date (F32), replacing the 13 sample stations.

### High (Capstone 1 features still partial)
7. **H1 Loading:** order and limit large tables (latest status reports per station, recent notifications, recent news) and load community content when a community is opened.
8. **H2 Privacy:** expose profiles to others through a view or function that respects "show vehicle", and hide notification settings and verification details from non-admins.
9. **F29 Owner verification:** private storage bucket for proof, admin view, and deletion after the decision, so the existing wording becomes true (H4).
10. **F5 to F7 After Sales Market:** listings as items under a provider (category, compatible models, price range, warranty, availability), reusing the existing approval flow and directory screens.
11. **F13 and F14:** credibility points from helpful votes and accepted answers; moderator "reviewed on" date for answers.
12. **F30 Admin CRUD:** add, edit and retire stations, vehicles and rates from the Reference tab (the policies already allow it).
13. **F19 Evidence photos:** store concern photos in a storage bucket readable by the community.
14. **F16 Calendar hand-off:** add an event to the phone's calendar.
15. **H3:** limit leader-added members to people who requested to join.

### Medium (Capstone 2 features and hygiene)
16. **F24 to F26 Vehicle records:** owner-entered charging sessions, mileage, battery health readings, maintenance, parts, warranty and software updates, with trend charts.
17. **F27 Platform activity dashboard** and **F23 as an Analytics view** (coverage and reliability for everyone, not only leaders).
18. **Module naming:** rename code comments, README and labels to the approved M1 to M6 so the paper and code match.
19. **M1 to M5 fixes:** one review per user per target; performance advisor fixes; enable leaked-password protection; commit the `avatar_read_policy` migration file; use the attendee's charge-to setting in the event check.

### Low
20. **L1 to L3:** server-set timestamps and statuses; remove `build 2` and template comments; split large files when they are next edited.
21. Optional: live updates (Supabase Realtime) and push notifications. Neither is required by the proposal.

## 6. Verified working today (keep as is)

Sign-up, email confirmation and sign-in; profiles, photos and preferences; communities, tribes, join requests and roles; announcements, discussions, replies and helpful votes; reviews; polls with single and ranked choice; concern board and summaries; reports and moderation; events, RSVPs and the event route check; station recommendations, range check, two-stop trip planning, status reports and queue check-ins (on estimated distances); provider directory with approvals and tribe recommendations; cost comparison; leader dashboard; admin approvals and audit log; EV news feed with daily refresh; the sample-data mode used for demos.
