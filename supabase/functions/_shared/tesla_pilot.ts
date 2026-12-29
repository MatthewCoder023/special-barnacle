import { AuthorizationLost, authorize, cachedBattery, consentUrl, type Pilot } from "./tesla.ts";

export type Link = { revision: string; sealed_tokens: string | null; pending_until: string | null };
export type PilotStore = {
  authenticate(jwt: string): Promise<string | undefined>;
  model(): Promise<string | null>;
  link(model: string): Promise<Link | null>;
  start(model: string, state: string): Promise<boolean>;
  consume(model: string, state: string, revision: string): Promise<boolean>;
  save(revision: string, sealed: string): Promise<boolean>;
  reserve(revision: string): Promise<boolean>;
  remove(revision?: string): Promise<void>;
};

const headers = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Cache-Control": "no-store",
  "Referrer-Policy": "no-referrer",
};
function reply(body: unknown, status = 200) {
  return Response.json(body, { status, headers });
}

export async function handleRequest(req: Request, pilot: Pilot, db: PilotStore) {
  if (req.method === "OPTIONS") return new Response("ok", { headers });
  if (req.method !== "POST") return reply({}, 405);
  try {
    const jwt = /^Bearer (\S+)$/i.exec(req.headers.get("Authorization") ?? "")?.[1];
    if (!jwt || await db.authenticate(jwt) !== pilot.account) return reply({}, 403);
    const body = await req.json().catch(() => null);
    if (!body || !["read", "connect", "disconnect"].includes(body.action) ||
        Object.keys(body).some((key) => key !== "action" && key !== "vehicleId")) {
      return reply({}, 400);
    }
    const model = await db.model();
    if (!model || model !== body.vehicleId) return reply({}, 403);
    const identity = { account: pilot.account, vehicleId: model };
    const unlinked = { ...identity, linked: false };
    if (body.action === "disconnect") {
      await db.remove();
      return reply(unlinked);
    }
    const link = await db.link(model);
    if (body.action === "connect") {
      if (link?.sealed_tokens) return reply({}, 409);
      const state = crypto.randomUUID();
      if (!await db.start(model, state)) return reply({}, 409);
      return reply({ ...identity, url: consentUrl(pilot, state) });
    }
    if (!link?.sealed_tokens) return reply(unlinked);
    const connected = { ...identity, linked: true };
    // Reserve a read atomically across devices before rotating any token.
    if (!await db.reserve(link.revision)) return reply(connected);
    try {
      const reading = await cachedBattery(
        pilot, link.revision, link.sealed_tokens,
        (sealed) => db.save(link.revision, sealed),
      );
      if ((await db.link(model))?.revision !== link.revision) return reply(unlinked);
      return reply({ ...connected, reading });
    } catch (error) {
      if (error instanceof AuthorizationLost) {
        await db.remove(link.revision);
        return reply(unlinked);
      }
      // Missing cache, timeouts and throttling leave the last reading alone.
      return reply(connected);
    }
  } catch {
    return reply({}, 503);
  }
}

// Only this browser redirect is public. Claim the single-use state in the
// database before sending any code to Tesla. Never echo a code or token.
export async function handleCallback(req: Request, pilot: Pilot, db: PilotStore) {
  const failed = () => new Response("Connection unsuccessful. Return to EVyahe to try again.",
    { status: 400, headers });
  if (req.method !== "GET") return failed();
  const params = new URL(req.url).searchParams;
  const state = params.get("state");
  if (!state || !/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(state)) {
    return failed();
  }
  try {
    const model = await db.model();
    const revision = crypto.randomUUID();
    if (!model || !await db.consume(model, state, revision)) return failed();
    const code = params.get("code");
    if (!code || params.has("error")) return failed();
    const sealed = await authorize(pilot, revision, code);
    if (!await db.save(revision, sealed)) return failed();
    return new Response("Tesla connected. Return to EVyahe.", { headers });
  } catch {
    return failed();
  }
}
