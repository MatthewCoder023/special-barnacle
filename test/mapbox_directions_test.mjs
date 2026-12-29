// Run locally with node --test test/mapbox_directions_test.mjs.
// Only the pure routing adapter is imported. No credentials or network.
import assert from "node:assert/strict";
import { test } from "node:test";
import { directions } from "../supabase/functions/mapbox-directions/directions.ts";

const direct = [[121, 14], [121, 15]];
function road(geometry, distance, count = 1) {
  return {
    geometry, distance, duration: 600,
    legs: Array.from({ length: count }, () => ({
      distance: distance / count, duration: 600 / count, summary: geometry + " road",
      steps: [
        { distance: distance / count, maneuver: { instruction: geometry } },
        { distance: 0, maneuver: { type: "arrive" } },
      ],
    })),
  };
}

test("direct alternatives share one billed request and each has its own steps", async (t) => {
  const fetch = t.mock.method(globalThis, "fetch", async () =>
    Response.json({ code: "Ok", routes: [road("first", 3000), road("second", 2700), road("third", 3300)] })
  );
  const { route, counted } = await directions(direct, "", true);
  assert.equal(counted, true);
  assert.equal(fetch.mock.callCount(), 1);
  const url = new URL(fetch.mock.calls[0].arguments[0]);
  assert.equal(url.searchParams.get("alternatives"), "true");
  assert.equal(url.searchParams.get("geometries"), "polyline6");
  assert.equal(route.steps[1].at_km, 3);
  assert.equal(route.alternatives.length, 2);
  assert.equal(route.alternatives[0].summary, "second road");
  assert.equal(route.alternatives[0].steps[0].text, "second");
  assert.equal(route.alternatives[0].steps[1].at_km, 2.7);
  assert.equal(route.alternatives[1].legs[0].minutes, 10);
});

test("legacy requests and fixed charging stops keep one result per itinerary", async (t) => {
  const fetch = t.mock.method(globalThis, "fetch", async (url) => {
    const legs = new URL(url).pathname.split(";").length - 1;
    return Response.json({ code: "Ok", routes: [road("a", 5000, legs), road("b", 5100, legs)] });
  });
  const legacy = await directions(direct, "", false);
  const charging = await directions([...direct, [122, 16]], "", true);
  for (const call of fetch.mock.calls) {
    assert.equal(new URL(call.arguments[0]).searchParams.has("alternatives"), false);
  }
  assert.equal(legacy.route.alternatives, undefined);
  assert.equal(charging.route.alternatives, undefined);
  assert.equal(charging.route.legs.length, 2);
  assert.equal(charging.route.steps[2].at_km, 2.5);
});

test("missing and rounded steps cannot shift later charging legs", async (t) => {
  const body = road("with stops", 3000, 3);
  delete body.legs[0].steps;
  body.legs[1].steps = [
    { distance: 299.8, maneuver: { type: "depart" } },
    { distance: 699.9, maneuver: { type: "turn", instruction: "Turn left" } },
    { distance: 0, maneuver: { type: "arrive" } },
  ];
  body.legs[2].steps = [
    { distance: 12, maneuver: { type: "depart" } },
    { distance: 988.3, maneuver: { type: "turn", instruction: "Turn right" } },
    { distance: 0, maneuver: { type: "arrive" } },
  ];
  t.mock.method(globalThis, "fetch", async () =>
    Response.json({ code: "Ok", routes: [body] })
  );
  const { route } = await directions([...direct, [121, 16], [121, 17]], "", false);
  assert.deepEqual(route.steps.map((s) => Number(s.at_km.toFixed(4))),
    [1, 1.2998, 2, 2, 2.012, 3]);
});

test("duplicate and malformed alternatives do not lose a valid primary", async (t) => {
  t.mock.method(globalThis, "fetch", async () => Response.json({
    code: "Ok", routes: [road("a", 3000), road("a", 3000), road("b", -1)],
  }));
  const result = await directions(direct, "", true);
  assert.equal(result.route.km, 3);
  assert.equal(result.route.alternatives, undefined);
});

test("routing failure isolation keeps existing usage accounting", async (t) => {
  const fetch = t.mock.method(globalThis, "fetch", async () => new Response("invalid"));
  const badJson = await directions(direct, "", true);
  assert.equal(badJson.counted, true);
  assert.ok(badJson.route.error);
  fetch.mock.mockImplementation(async () => new Response(null, { status: 503 }));
  assert.equal((await directions(direct, "", true)).counted, false);
  fetch.mock.mockImplementation(async () => { throw new Error("offline"); });
  assert.equal((await directions(direct, "", true)).counted, false);
});
