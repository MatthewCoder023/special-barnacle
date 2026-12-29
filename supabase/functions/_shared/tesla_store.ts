import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import type { Pilot } from "./tesla.ts";
import type { PilotStore } from "./tesla_pilot.ts";

function required(key: string) {
  const value = Deno.env.get(key)?.trim();
  if (!value) throw new Error("Pilot unavailable");
  return value;
}

export async function servePilot(
  request: Request,
  handler: (request: Request, pilot: Pilot, store: PilotStore) => Promise<Response>,
) {
  try {
    const url = required("SUPABASE_URL");
    const account = required("TESLA_PILOT_USER_ID");
    const vin = required("TESLA_PILOT_VIN");
    const key = Uint8Array.from(atob(required("TESLA_TOKEN_KEY")), (ch) => ch.charCodeAt(0));
    if (!/^[A-HJ-NPR-Z0-9]{17}$/.test(vin) || key.length !== 32 || !url.startsWith("https://")) {
      throw new Error("Invalid configuration");
    }
    const pilot: Pilot = {
      account, vin, callback: url + "/functions/v1/tesla-callback",
      client: required("TESLA_CLIENT_ID"), secret: required("TESLA_CLIENT_SECRET"),
      key: await crypto.subtle.importKey("raw", key, "AES-GCM", false, ["encrypt", "decrypt"]),
    };
    const admin = createClient(url, required("SUPABASE_SERVICE_ROLE_KEY"), {
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const links = () => admin.from("tesla_pilot_links");
    const update = (values: Record<string, unknown>) => links().update(values).eq("user_id", account);
    const after = (ms: number) => new Date(Date.now() + ms).toISOString();
    const db: PilotStore = {
      async authenticate(jwt) {
        const { data, error } = await admin.auth.getUser(jwt);
        if (!error) return data.user?.id;
      },
      async model() {
        const { data } = await admin.from("profiles")
          .select("vehicle_id, vehicles!inner(brand, model, type)")
          .eq("id", account).eq("vehicles.brand", "Tesla")
          .eq("vehicles.model", "Model 3").eq("vehicles.type", "bev")
          .maybeSingle().throwOnError();
        return data?.vehicle_id ?? null;
      },
      async link(model) {
        const { data } = await links().select("revision,sealed_tokens,pending_until")
          .eq("user_id", account).eq("vehicle_id", model).maybeSingle().throwOnError();
        return data;
      },
      async start(model, state) {
        const pending = { revision: state, vehicle_id: model, pending_until: after(10 * 60_000) };
        const { data } = await update(pending).is("sealed_tokens", null)
          .select("revision").maybeSingle().throwOnError();
        if (data) return true;
        const { error } = await links().insert({ user_id: account, ...pending });
        return !error;
      },
      async consume(model, state, revision) {
        const { data } = await update({ revision, pending_until: null })
          .eq("vehicle_id", model).eq("revision", state).gt("pending_until", after(0))
          .select("revision").maybeSingle().throwOnError();
        return !!data;
      },
      async save(revision, sealed) {
        const { data } = await update({ sealed_tokens: sealed }).eq("revision", revision)
          .select("revision").maybeSingle().throwOnError();
        return !!data;
      },
      async reserve(revision) {
        const { data } = await update({ next_read_at: after(120_000) })
          .eq("revision", revision).lte("next_read_at", after(0))
          .select("revision").maybeSingle().throwOnError();
        return !!data;
      },
      async remove(revision) {
        const query = links().delete().eq("user_id", account);
        await (revision ? query.eq("revision", revision) : query).throwOnError();
      },
    };
    return await handler(request, pilot, db);
  } catch {
    return new Response("Pilot unavailable", { status: 503 });
  }
}
