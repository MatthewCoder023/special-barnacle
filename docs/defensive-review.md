# EVyahe defensive controls and reliability review

## Scope and evidence

The review covered the local `dev` working tree based on `2936b69`, including the fourteen edits already present at the start. Tests used generated records, the app's sample mode, delayed and rejecting test stores, and the installed Supabase client with a mock HTTP transport. No production service, real account, production record or credential was used in these checks.

This is a defensive code and regression review. There was no penetration test, exploit search, live database audit, dependency advisory scan or production traffic test. It does not establish that the deployed application is free of vulnerabilities. SQL injection, XSS, CSRF, live authorization boundaries and deployment configuration have no pass or fail verdict here.

Severity describes the observed local impact. **Critical** means catastrophic or widespread loss. **High** means a major loss of integrity or essential functionality with little recourse. **Medium** means an incorrect state, failed workflow or bounded error requiring recovery. **Low** means avoidable overhead or a limited diagnostic concern. No Critical or High finding was established in this scope. The ratings below are not CVSS scores.

## Architecture and control coverage

| Area | Existing design and local evidence | What still needs independent validation |
| --- | --- | --- |
| Authentication and session lifecycle | `lib/main.dart` selects sample or Supabase mode. Provider supplies `AppState`. The session revision resets the widget tree on account changes. The authentication and onboarding suites cover input validation, registration, email confirmation, sign-out, account changes and abandoned edits. | Real identity provider redirects, token renewal, logout on a physical device and production provider configuration. |
| Roles and administration | The shell selects tabs by session role. The console is reached from Profile and checks the admin role again before rendering. Existing admin and account-isolation tests cover role changes and late responses. The new tests check provider ownership and writes queued across sign-out and sign-in. | Deployed grants, database policies and actual token/session settings. Flutter role checks alone cannot establish server enforcement. |
| Charging and routes | Charging rules consume station reports, queues and vehicle data. The existing suites exercise route planning, GPS state, directions, guidance, animation, battery persistence and recovery. Changes here are confined to station data synchronization. Route UI, timers, routing, shell, native integrations and navigation logic are unchanged. | Physical driving, location behavior in the background, live Mapbox service and frame timings on phones. |
| Marketplace, providers and analytics | Tests exercise listings, directory rendering, filtering, costs and report aggregation. Provider saves now use the same confirmation pattern as account edits. | Live moderation and listing approval across independent accounts. |
| Community and engagement | Tests cover memberships, role delegation, group discussions, forums, feedback, petitions, voting, events, private chats, photos, reporting and reconnection. Group-specific actions use the existing membership model. | Simultaneous users on independent devices, deployed Realtime channel permissions and private Storage policies. |
| Remote data | `SupabaseStore` uses the Dart SDK for Auth, PostgREST, RPCs, Storage, Realtime and Edge Functions. Row mapping constructs the app's snapshot. Database migrations define row policies and vote and attendance checks. Chat history, forums and petitions have their own paged reads. | All eleven SQL suites passed in isolated PostgreSQL. Hosted configuration, API behavior and multi-device delivery still need independent validation. |
| Integrations | Local Node tests cover Mapbox request handling, news refresh authorization and Tesla consent, disconnection and cached results. Flutter tests also cover news, station reports and the vehicle pilot. | Production schedules, configuration, external API availability and credentials were deliberately left untouched. |

## Reproduced observations and fixes

The cases below are safe local reproductions using the fixtures in [reliable_actions_test.dart](../test/reliable_actions_test.dart). They require no real accounts. Reproductions describe the original behavior. The regression tests assert the corrected outcomes.

### 1. Community ballot integrity · Medium · Fixed

- **Location** — `AppState.castVote` and `ProposalDetailScreen`.
- **Reproduce** — Save one ballot, reject the next write and simulate a failed reload. Separately, hold a write open and submit the same selection twice or edit the source list. Test empty, repeated, invalid and multiple single-choice indexes.
- **Impact** — An unconfirmed selection could change the local count. After a rejected change and failed reload, the earlier confirmed choice could be lost locally. Multiple saves could enter the queue.
- **Change and retest** — Reuse ballot rules, copy the selection, check the active poll and membership, serialize and deduplicate in-flight submissions, and apply to the current poll only after acknowledgment. A late result cannot cross sessions. A failed submission leaves the previous ballot intact. Tested a snapshot replacement during a delayed vote as well.

### 2. Event RSVP confirmation and validation · Medium · Fixed

- **Location** — `AppState.rsvp`, `cancelRsvp` and the RSVP sheet in `event_detail_screen.dart`.
- **Reproduce** — Delay an RSVP, reject it and retry. Reject a cancellation. Supply an out-of-range or nonfinite battery value, or cancel an event while the form is open.
- **Impact** — The original client could display attendance or cancellation while the server had not accepted it. Invalid values could reach the write queue.
- **Change and retest** — Validate the latest event, eligibility, time, capacity and finite 0–100% value. Wait for confirmation, retain input on failure and require a single affected row for cancellation. A full event still permits an existing attendee to update their battery. Tests exercise rejection, retry, expiry, capacity and cancellation.

### 3. Low battery RSVP editor · Medium · Fixed

- **Location** — `_RsvpFormState` and the battery range in the existing `rsvps` schema.
- **Reproduce** — Open an existing drive RSVP with a stored charge of 0% and choose **Edit battery**.
- **Impact** — The saved value was below the slider minimum. The widget asserted during construction on both mobile platform variants, blocking the edit.
- **Change and retest** — Keep the usual 5% starting point for new RSVPs. Allow the editor to include zero when loading a below-5% value. Both platform variants reopened and submitted 0% without changing it.

### 4. Marketplace listing confirmation · Medium · Fixed

- **Location** — `AppState.saveListing`, `_ListingFormState` and `SupabaseStore._mutate`.
- **Reproduce** — Enter a listing on a synthetic provider account, hold the save open and reject it. Retry and then reject an edit. Return an HTTP success response with zero affected rows in the mock.
- **Impact** — The form could close and report success too early. Drafts or edits could be lost or appear to be stored. The old adapter did not check the affected row count for this edit.
- **Change and retest** — Require valid fields and the current provider's listing. Match both owner and listing ID. Wait for acknowledgment, retain the draft on rejection and accept only a single changed row for edits. Verified duplicate taps, approval-state preservation, one-row success and zero-row rejection.

### 5. Station queue consistency · Medium · Fixed

- **Location** — `AppState.refreshStationActivity`, `checkIn`, `checkOut` and `applyStationActivity`.
- **Reproduce** — Delay a queue poll, install a newer full snapshot or check in, then release the old response. Return two copies of a status report. In another batch, include an invalid check-in timestamp.
- **Impact** — The older poll could erase a fresher queue and repeated reports could distort station or analytics counts. Invalid batches could leave partial state.
- **Change and retest** — Invalidate superseded responses, decode the entire batch before applying it, retain the last valid batch on parse errors, and deduplicate reports by ID and check-ins by station and member. Verified delayed, duplicate and malformed input with local fixtures.

### 6. Redundant station requests · Low · Fixed

- **Location** — `AppState.refreshStationActivity`.
- **Reproduce** — Hold a station request open and request the same refresh again.
- **Impact** — Two overlapping callers produced two backend activity loads in the controlled baseline.
- **Change and retest** — The same callers now share one in-flight load. A later request still loads fresh data. An unrelated pending vote does not block the read. These are mock call counts, not measured production latency.

### 7. Database error presentation · Low · Defensive change verified

- **Location** — `SupabaseStore._guard`.
- **Reproduce** — Use a mock database response containing a synthetic diagnostic and inspect the public exception returned to the UI layer.
- **Impact** — The earlier mapping passed an arbitrary database message into a displayable exception. No actual disclosure of user data was observed or tested.
- **Change and retest** — Pass through only fixed application messages. Map other database errors to safe categories and a generic fallback. Verified unknown, permission, duplicate and custom responses and retained the user-facing full-event message. This change covers PostgREST messages. It does not certify the contents of third-party Auth or Edge Function errors.

## Isolated SQL validation

**Final result — 11 of 11 passed in each of two fresh databases.** The first run before the correction passed ten suites. Only the chat-image fixture needed a change.

| Suite in `supabase/tests/` | Initial | Final, alphabetical | Final, reverse |
| --- | --- | --- | --- |
| `account_isolation.sql` | Pass | Pass | Pass |
| `admin_access.sql` | Pass | Pass | Pass |
| `community_membership.sql` | Pass | Pass | Pass |
| `forum_feedback.sql` | Pass | Pass | Pass |
| `getting_started.sql` | Pass | Pass | Pass |
| `group_chat.sql` | Pass | Pass | Pass |
| `group_chat_images.sql` | Storage fixture error | Pass | Pass |
| `group_chat_moderation_notifications.sql` | Pass | Pass | Pass |
| `group_petitions.sql` | Pass | Pass | Pass |
| `public_forums.sql` | Pass | Pass | Pass |
| `public_petitions.sql` | Pass | Pass | Pass |

**Fixture correction · Low severity.** The [chat-image test](../supabase/tests/group_chat_images.sql) stopped at the first simulated delete with SQLSTATE `42501`. Storage's statement guard rejected the raw SQL before the row policies could decide which records the caller could delete. The fixture now matches the [Storage API transaction context](https://github.com/supabase/storage/blob/d43d1b224c945df04f0d3647c895ec4aaeebb542/src/internal/database/postgres/scope.ts) for each simulated delete and checks that row security is active under the authenticated role. Both deletes are scoped to the test bucket and file. The sender cannot remove a visible photo. A moderator can clean up a redacted photo. No application policy, grant or migration changed.

**Environment and limits.** Hosted branch creation was declined. The SQL ran in disposable, in-memory PostgreSQL 17.5 using PGlite 0.4.6 with PostGIS 3.6.2. The harness used the relevant Auth user table, primary key and identity helper from the [Supabase PostgreSQL 17 schema](https://github.com/supabase/postgres/blob/develop/migrations/schema-17.sql), all 83 [Storage tenant migrations](https://github.com/supabase/storage/tree/d43d1b224c945df04f0d3647c895ec4aaeebb542/migrations/tenant), local schema grants and a Realtime publication. It processed the 22 EVyahe migrations in order. Only the `pg_cron` extension declaration and cleanup job registration in the API usage migration were omitted in memory. No suite exercises that scheduler. The test database did not run hosted Auth, Storage HTTP, Realtime delivery or external integrations.

**Isolation checks.** SQL assertions and row security were enabled. The anonymous and authenticated roles had no superuser or RLS bypass privileges. Each suite ran with synthetic users inside its own transaction. After every rollback, the harness checked the baseline row counts of all 57 tables in scope, an empty Auth user table, restored session identity and cleared Storage request settings. The final suite content digest, computed over the concatenated files in filename order, began with `c1723b3c4eff8ce8` (SHA-256).

## Remaining work and recommended order

1. **Release validation** — Check hosted service behavior and scheduler integration on a separate non-production instance. Verify grants together with row policies as described in [Supabase API security](https://supabase.com/docs/guides/api/securing-your-api) and [Row Level Security](https://supabase.com/docs/guides/database/postgres/row-level-security). The isolated results make no claim about deployed settings.
2. **Reliability follow-up** — In-flight deduplication applies within the open client session. A successful create whose acknowledgment is lost may still be ambiguous after a restart. Verify listing reconciliation in a disposable environment before any change to persistent retry behavior. Other workflows that use the existing optimistic write queue still rely on refresh for reconciliation.
3. **Performance follow-up** — A full `SupabaseStore.load` requests 26 table sources and three aggregate RPCs, with extra pages and an administrator log when applicable. This is a code count. The review did not establish slow production queries. Measure representative cold starts, transfer sizes and row counts on staging before changing pagination or indexing.
4. **Device follow-up** — Check real-device screen readers, slow connections, app suspension, large lists and frame timings on both mobile platforms. Platform widget variants and successful builds give no direct measurement of these behaviors.

## Test record

| Local check | Outcome |
| --- | --- |
| Original baseline | 774 Flutter tests and 16 Node tests passed |
| Added regression coverage | 19 cases passed, including iOS and Android widget variants |
| Final full run | 793 Flutter tests and 16 Node tests passed, 809 total |
| Static analysis and change checks | `flutter analyze --no-pub` reported no issues. `git diff --check` passed. |
| Client builds | Android debug APK and iOS debug Simulator build passed in an isolated copy using the existing lockfile. Android emitted Java 8 target warnings and a deprecation note from the installed geolocation plugin. |
| Database fixtures | 11 SQL suites passed in both final runs. No production SQL or migration changes. |

To repeat the local checks in a working copy with the installed dependencies, run the following from the Flutter project root.

```sh
flutter analyze --no-pub
flutter test --no-pub --reporter failures-only test/reliable_actions_test.dart
flutter test --no-pub --reporter failures-only
node --test test/*.mjs
git diff --check
```

The targeted run is a subset of the full test total. Mobile builds used `flutter build apk --debug --no-pub` and `flutter build ios --simulator --debug --no-pub`. Neither build was deployed. Temporary database tooling stayed outside the project. Application dependencies, production data, API contracts, roles, accounts and permissions were unchanged.

## Files in this review

- [App state and write confirmation](../lib/state/app_state.dart)
- [Station row mapping](../lib/data/remote/row_mapping.dart)
- [Supabase adapter and display errors](../lib/data/remote/supabase_store.dart)
- [Vote feedback](../lib/features/engagement/proposal_screens.dart)
- [Event attendance](../lib/features/events/event_detail_screen.dart)
- [Provider listing form](../lib/features/provider/provider_home_screen.dart)
- [New regression suite](../test/reliable_actions_test.dart) and this report
- [Chat-image SQL fixture](../supabase/tests/group_chat_images.sql) in the follow-up validation

The Supabase adapter already contained a local chat-photo change. That change was preserved alongside the new work.
