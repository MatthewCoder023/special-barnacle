// Read-only Model 3 pilot, Philippines (Tesla's NA / Asia-Pacific region).
// This module uses only Web APIs so the same code runs in offline Node tests.
const fleet = "https://fleet-api.prd.na.vn.cloud.tesla.com";
const tokenUrl = "https://fleet-auth.prd.vn.cloud.tesla.com/oauth2/v3/token";
const maxAge = 5 * 60_000;
const encoder = new TextEncoder();

export type Pilot = {
  account: string;
  vin: string;
  client: string;
  secret: string;
  callback: string;
  key: CryptoKey;
};
type Tokens = { access: string; refresh: string; expires: number };
export class AuthorizationLost extends Error {}

export function consentUrl(pilot: Pilot, state: string) {
  const url = new URL("https://auth.tesla.com/oauth2/v3/authorize");
  url.search = new URLSearchParams({
    client_id: pilot.client,
    redirect_uri: pilot.callback,
    response_type: "code",
    scope: "openid offline_access vehicle_device_data",
    state,
  }).toString();
  return url.href;
}

// Do not forward failure bodies (which can include identifying information).
async function tesla(url: string, init: RequestInit) {
  const result = await fetch(url, {
    ...init, redirect: "error", signal: AbortSignal.timeout(6000),
  });
  if (result.status === 401 || result.status === 403) throw new AuthorizationLost();
  if (!result.ok) throw new Error("Tesla unavailable");
  return (await result.json()).response;
}

async function exchange(pilot: Pilot, grant: { code: string } | { refresh: string }): Promise<Tokens> {
  const body = new URLSearchParams({ client_id: pilot.client });
  if ("code" in grant) {
    body.set("grant_type", "authorization_code");
    body.set("code", grant.code);
    body.set("client_secret", pilot.secret);
    body.set("redirect_uri", pilot.callback);
    body.set("audience", fleet);
  } else {
    body.set("grant_type", "refresh_token");
    body.set("refresh_token", grant.refresh);
  }
  const result = await fetch(tokenUrl, {
    method: "POST", body, redirect: "error", signal: AbortSignal.timeout(6000),
  });
  if (result.status === 401) throw new AuthorizationLost();
  if (result.status === 400) {
    const error = await result.json().catch(() => null);
    if (error?.error === "invalid_grant" || error?.error === "login_required") {
      throw new AuthorizationLost();
    }
  }
  if (!result.ok) throw new Error("Token service unavailable");
  const { access_token, refresh_token, expires_in } = await result.json();
  if (typeof access_token !== "string" || !access_token ||
      typeof refresh_token !== "string" || !refresh_token ||
      !Number.isSafeInteger(expires_in) || expires_in <= 0) {
    throw new AuthorizationLost();
  }
  return { access: access_token, refresh: refresh_token, expires: Date.now() + expires_in * 1000 };
}

// Bind the encrypted credentials to this user, car and individual consent.
// The key is an independent 32-byte Edge Function secret.
function context(pilot: Pilot, revision: string) {
  return encoder.encode(JSON.stringify([pilot.account, pilot.vin, pilot.client, revision]));
}

async function seal(pilot: Pilot, revision: string, tokens: Tokens) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const bytes = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv, additionalData: context(pilot, revision) },
    pilot.key, encoder.encode(JSON.stringify(tokens)),
  );
  return btoa(String.fromCharCode(...iv, ...new Uint8Array(bytes)));
}

export async function authorize(pilot: Pilot, revision: string, code: string) {
  const tokens = await exchange(pilot, { code });
  // Never pick the first vehicle on an account or trust an app-supplied VIN.
  const vehicle = await tesla(fleet + "/api/1/vehicles/" + pilot.vin, {
    headers: { Authorization: "Bearer " + tokens.access },
  });
  if (vehicle?.vin !== pilot.vin) throw new AuthorizationLost();
  return seal(pilot, revision, tokens);
}

function charging(value: unknown) {
  switch (value) {
    case "Disconnected": return "disconnected";
    case "Starting": return "pluggedIn";
    case "Charging": return "charging";
    case "Stopped": return "paused";
    case "Complete": return "completed";
    case "NoPower": return "interrupted";
    default: return "unknown";
  }
}

export function observation(block: Record<string, unknown> | undefined, now: number) {
  const at = block?.timestamp;
  if (typeof at !== "number" || !Number.isSafeInteger(at) || at <= 0 ||
      at > now || now - at >= maxAge) return null;
  const percent = block?.battery_level;
  const state = block?.charging_state;
  if (percent != null &&
      (typeof percent !== "number" || !Number.isFinite(percent) || percent < 0 || percent > 100)) {
    return null;
  }
  if (percent == null && typeof state !== "string") return null;
  // Missing fields must not erase an independently timed value. Do not
  // infer completion from charge limit, SOC or charger power.
  return {
    observedAt: at,
    ...(percent == null ? {} : { percent }),
    ...(typeof state === "string" ? { charging: charging(state) } : {}),
  };
}

export async function cachedBattery(
  pilot: Pilot, revision: string, sealed: string, save: (next: string) => Promise<boolean>,
) {
  const bytes = Uint8Array.from(atob(sealed), (c) => c.charCodeAt(0));
  const decoded = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: bytes.slice(0, 12), additionalData: context(pilot, revision) },
    pilot.key, bytes.slice(12),
  );
  let tokens: Tokens = JSON.parse(new TextDecoder().decode(decoded));
  if (tokens.expires <= Date.now() + 60_000) {
    tokens = await exchange(pilot, { refresh: tokens.refresh });
    // Persist the replacement before using it. Disconnect wins any race.
    if (!await save(await seal(pilot, revision, tokens))) return null;
  }
  const data = await tesla(fleet + "/api/1/vehicles/" + pilot.vin + "/vehicle_data_cached", {
    headers: { Authorization: "Bearer " + tokens.access },
  });
  if (data?.vin != null && data.vin !== pilot.vin) throw new AuthorizationLost();
  return observation(data?.charge_state, Date.now());
}
