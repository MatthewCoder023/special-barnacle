// Road routes for the Route tab, from the Mapbox Directions API.
//
// The app sends up to three candidate routes (start, charging stops,
// destination) chosen by its EV rules; this function returns real road
// distance, traffic-aware time, the road geometry and turn instructions for
// each. It runs on the server so the routing token never ships in the app,
// only signed-in users can call it, and each user has an hourly limit that
// keeps the account inside the Directions free tier. Requests that never
// reached Mapbox, or failed on Mapbox's side, are not counted.
//
// Secret: MAPBOX_SERVER_TOKEN (a Mapbox token used only here).
import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import { type Coord, directions } from "./directions.ts";

// Service area: Luzon and nearby islands (west, south, east, north).
const LUZON = { west: 116.9, south: 12.3, east: 124.6, north: 18.7 };
const MAX_ROUTES = 3;
const MAX_POINTS = 25; // Directions limit for driving-traffic
const HOURLY_LIMIT = 60; // Directions requests per user per hour

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
};

function reply(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

function isCoord(c: unknown): c is Coord {
  if (!Array.isArray(c) || c.length !== 2) return false;
  const [lng, lat] = c;
  return typeof lng === "number" && typeof lat === "number" &&
    lng >= LUZON.west && lng <= LUZON.east &&
    lat >= LUZON.south && lat <= LUZON.north;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ error: "Use POST." }, 405);

  const token = Deno.env.get("MAPBOX_SERVER_TOKEN");
  if (!token) return reply({ error: "Road routing is not set up yet." }, 503);

  const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    { auth: { persistSession: false } },
  );
  const jwt = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: auth } = await admin.auth.getUser(jwt);
  const user = auth?.user;
  if (!user) return reply({ error: "Sign in to plan road routes." }, 401);

  let routes: unknown;
  let alternatives = false;
  try {
    const body = await req.json();
    routes = body?.routes;
    alternatives = body?.alternatives === true;
  } catch {
    return reply({ error: "Send JSON." }, 400);
  }
  if (
    !Array.isArray(routes) || routes.length < 1 || routes.length > MAX_ROUTES ||
    !routes.every((r) =>
      Array.isArray(r) && r.length >= 2 && r.length <= MAX_POINTS && r.every(isCoord)
    )
  ) {
    return reply({ error: "Routes must start and end inside Luzon." }, 400);
  }

  // Hourly limit per user, counted in Directions requests.
  const since = new Date(Date.now() - 60 * 60 * 1000).toISOString();
  const { count, error } = await admin
    .from("api_usage")
    .select("user_id", { count: "exact", head: true })
    .eq("user_id", user.id)
    .eq("kind", "directions")
    .gte("created_at", since);
  if (error) return reply({ error: "Could not check your route limit." }, 500);
  if ((count ?? 0) + routes.length > HOURLY_LIMIT) {
    return reply({ error: "Route limit reached. Try again later." }, 429);
  }

  const results = await Promise.all(
    (routes as Coord[][]).map((r) => directions(r, token, alternatives)),
  );

  // Requests Mapbox handled count toward the limit; network failures and
  // Mapbox server errors do not.
  const counted = results.filter((r) => r.counted).length;
  if (counted > 0) {
    await admin.from("api_usage").insert(
      Array.from({ length: counted }, () => ({ user_id: user.id, kind: "directions" })),
    );
  }
  return reply({ routes: results.map((r) => r.route) });
});
