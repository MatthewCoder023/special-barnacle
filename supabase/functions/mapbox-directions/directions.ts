export type Coord = [number, number]; // [lng, lat]

type Step = { text: string; type: string; modifier: string | null; at_km: number };
type Route = {
  km: number;
  minutes: number;
  legs: { km: number; minutes: number }[];
  geometry: string; // polyline, precision 6
  summary?: string;
  steps: Step[];
};

type Result = {
  route: (Route & { alternatives?: Route[] }) | { error: string };
  counted: boolean;
};

// `counted` is false only when Mapbox never handled the request (network
// failure or a Mapbox server error), so outages do not use up a user's
// hourly limit while every request Mapbox processed still counts.
export async function directions(
  coords: Coord[],
  token: string,
  alternatives: boolean,
): Promise<Result> {
  const path = coords.map(([lng, lat]) => `${lng.toFixed(6)},${lat.toFixed(6)}`).join(";");
  const params = new URLSearchParams({
    geometries: "polyline6",
    overview: "full",
    steps: "true",
    language: "en",
    access_token: token,
  });
  // The EV planner supplies fixed waypoints for trips with charging stops.
  const compare = alternatives && coords.length === 2;
  if (compare) params.set("alternatives", "true");
  let res: Response;
  try {
    res = await fetch(
      `https://api.mapbox.com/directions/v5/mapbox/driving-traffic/${path}?${params}`,
    );
  } catch {
    return { route: { error: "Could not reach the routing service." }, counted: false };
  }
  if (!res.ok) {
    // Do not echo Mapbox's reply: it can contain the request URL.
    return {
      route: {
        error: res.status === 422
          ? "No road route between these points."
          : `Routing failed (${res.status}).`,
      },
      counted: res.status < 500,
    };
  }
  // A bad response for one candidate must not discard the other candidates.
  try {
    const data = await res.json();
    if (data.code === "Ok" && Array.isArray(data.routes)) {
      const routes: Route[] = [];
      for (const raw of data.routes.slice(0, compare ? 3 : 1)) {
        const route = readRoute(raw, coords.length - 1);
        if (route && !routes.some((r) => r.geometry === route.geometry)) {
          routes.push(route);
        }
      }
      const [primary, ...others] = routes;
      if (primary) {
        return {
          counted: true,
          route: others.length ? { ...primary, alternatives: others } : primary,
        };
      }
    }
  } catch {
    // Mapbox handled the request even if its JSON could not be read.
  }
  return { route: { error: "No road route between these points." }, counted: true };
}

type Road = {
  distance: number;
  duration: number;
  geometry: string;
  legs: {
    distance: number;
    duration: number;
    summary?: string;
    steps?: {
      distance: number;
      maneuver?: { instruction?: string; type?: string; modifier?: string };
    }[];
  }[];
};

function valid(value: number) {
  return Number.isFinite(value) && value >= 0;
}

function readRoute(route: Road, legCount: number): Route | null {
  if (!route || typeof route.geometry !== "string" || !route.geometry ||
    !valid(route.distance) || !valid(route.duration) ||
    !Array.isArray(route.legs) || route.legs.length !== legCount) return null;

  const steps: Step[] = [];
  const legs = [];
  let meters = 0;
  for (const leg of route.legs) {
    if (!leg || !valid(leg.distance) || !valid(leg.duration) ||
      !Array.isArray(leg.steps ?? [])) return null;
    legs.push({ km: leg.distance / 1000, minutes: leg.duration / 60 });
    // A leg can lack steps, or its rounded step lengths can differ from the
    // road distance. Anchor every charging waypoint to the leg boundary.
    const legEnd = meters + leg.distance;
    for (const s of leg.steps ?? []) {
      if (!s || !valid(s.distance)) return null;
      steps.push({
        text: s.maneuver?.instruction ?? "",
        type: s.maneuver?.type ?? "",
        modifier: s.maneuver?.modifier ?? null,
        at_km: (s.maneuver?.type === "arrive" ? legEnd : Math.min(meters, legEnd)) / 1000,
      });
      meters += s.distance;
    }
    meters = legEnd;
  }
  const summary = legCount === 1 ? route.legs[0].summary : undefined;
  return {
    ...(typeof summary === "string" && summary.trim() ? { summary: summary.trim() } : {}),
    km: route.distance / 1000,
    minutes: route.duration / 60,
    legs,
    geometry: route.geometry,
    steps,
  };
}
