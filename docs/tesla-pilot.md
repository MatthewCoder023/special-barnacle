# Tesla Model 3 battery pilot

This optional pilot links one consenting EVyahe account to one preselected Model 3 in the Philippines. It is off by default. Sample mode, other models and normal builds make no Tesla requests. Enabling the build flag alone grants no access.

## Driver experience

The eligible driver chooses **Profile → My EV → Connect Tesla** under Charging preferences. Complete Tesla's authorization in the system browser, wait for the confirmation, then return to EVyahe. If authorization was cancelled, the driver can retry from My EV. The app never asks for a Tesla password.

Opening My EV or resuming it checks the connection. In the foreground, Route checks on entry, resume and the existing station refresh tick. The client normally waits two minutes between checks. The server limits the linked car to one cached read every two minutes across devices. Network activity can incur Tesla charges. There is no background task, remote command, vehicle wake request, location request or automatic stop confirmation.

The battery sheet shows the original measurement time. A reading must be less than five minutes old when received. The app retains an accepted percentage with its time during the session, even if later calls fail. Charging status expires five minutes after observation. Check the car and use the existing slider if the reading is old. A manual correction wins until a newer measurement arrives. The trip planner uses the selected reading. During live guidance, a fresh lower reading observed after departure reduces the trip estimate. If the next leg would use the reserve, EVyahe checks for an alternative route. Higher readings never confirm charging automatically. The driver still confirms the level at a stop.

**Disconnect Tesla** removes the server link and restores the saved manual level or the 62% planning default. Changing the profile vehicle also removes the link. Signing out clears the local measurements but keeps the server authorization. To revoke the grant at Tesla as well, remove the app's access in the Tesla account.

## Activation for an approved pilot

1. Complete [Tesla's Fleet API onboarding](https://developer.tesla.com/docs/fleet-api/getting-started/what-is-fleet-api), including app approval, public-key hosting and regional registration. Check the [regional Fleet API host](https://developer.tesla.com/docs/fleet-api/getting-started/regions-countries) and billing limits. This implementation uses Tesla's North America / Asia-Pacific host.
2. Allow the exact HTTPS redirect `https://<project-ref>.supabase.co/functions/v1/tesla-callback` on the Tesla application. The server builds this from `SUPABASE_URL`. The [authorization code flow](https://developer.tesla.com/docs/fleet-api/authentication/third-party-tokens) requests only `openid offline_access vehicle_device_data`. Use a dedicated read-only app. Review [Tesla's scope definitions](https://developer.tesla.com/docs/fleet-api/authentication/overview) with the driver.
3. Verify the consenting driver's Supabase Auth UUID, their catalog selection (`Tesla`, `Model 3`, `bev`) and the physical car's VIN together. The catalog ID alone cannot identify a physical car. Verify that the vehicle supports [cached vehicle data](https://developer.tesla.com/docs/fleet-api/endpoints/vehicle-endpoints).
4. Apply `supabase/migrations/20261228000010_tesla_pilot.sql` after the base migrations in a test project. The service role alone can read or change the link table. No credentials or telemetry are added to the public profile, mobile snapshot or preferences.
5. Configure the following [Supabase Edge Function secrets](https://supabase.com/docs/guides/functions/secrets) in that project. Keep all five values out of the repository, Flutter defines, logs and chat.

| Secret | Value |
|---|---|
| `TESLA_PILOT_USER_ID` | Approved driver's Supabase Auth UUID |
| `TESLA_PILOT_VIN` | Approved Model 3 VIN, uppercase |
| `TESLA_CLIENT_ID` | Registered Tesla client ID |
| `TESLA_CLIENT_SECRET` | Registered confidential client secret |
| `TESLA_TOKEN_KEY` | Base64 encoding of 32 independent random bytes from a secure secret generator |

6. Deploy both functions with their shared modules. Keep [JWT verification](https://supabase.com/docs/guides/functions/auth) enabled for `tesla-battery`. Only the browser callback is public. The callback requires a matching, unexpired, single-use state and verifies the approved VIN through Tesla before saving credentials.

```sh
supabase functions deploy tesla-battery
supabase functions deploy tesla-callback --no-verify-jwt
```

7. In the pilot build, add `--dart-define=TESLA_PILOT=true` to the existing Supabase Flutter command. Keep the existing Mapbox settings. Leave this flag out of normal builds.

## Verification and shutdown

- Run `flutter test --no-pub test/tesla_pilot_test.dart` and `node --test test/tesla_pilot_test.mjs` locally. These use simulated responses.
- In staging, confirm that anonymous and signed-in clients cannot access the link table, another user cannot connect and an expired or reused callback fails. Confirm that no logs capture OAuth parameters, credentials, VIN or Tesla response bodies.
- With a consenting driver and a parked car, compare percentage, charging state and observation time to Tesla. Test a sleeping car, an unsupported cache, manual corrections, a charging interruption and consent revocation. A missing or old cache must leave manual operation available. A linked account alone does not confirm a recent reading.
- Disconnect before changing the pilot user, VIN, application or encryption key. Tokens are encrypted for that specific account, VIN, client and consent. To shut down the pilot, remove the test link and Tesla grant, disable the functions, remove the pilot secrets and omit the build flag.
