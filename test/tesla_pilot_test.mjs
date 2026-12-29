// Run with node --test test/tesla_pilot_test.mjs. No real accounts or network.
import assert from "node:assert/strict";
import { test } from "node:test";
import { observation } from "../supabase/functions/_shared/tesla.ts";
import { handleCallback, handleRequest } from "../supabase/functions/_shared/tesla_pilot.ts";

const pilot = {
  account: "driver", vin: "TEST3VEH1CLE00001", client: "test-client",
  secret: "test-only", callback: "https://example.invalid/tesla-callback",
  key: await crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]),
};
const model = "catalog-id";
const base = "https://fleet-api.prd.na.vn.cloud.tesla.com/api/1/vehicles/" + pilot.vin;

function harness(t) {
  let link = null;
  let reserved = false;
  const calls = [];
  const db = {
    authenticate: async (jwt) => jwt === "session" ? pilot.account : "other",
    model: async () => model,
    link: async () => link,
    start: async (_, state) => {
      link = { revision: state, sealed_tokens: null, pending: true };
      return true;
    },
    consume: async (_, state, revision) => {
      if (!link?.pending || state !== link.revision) return false;
      link = { revision, pending: false };
      return true;
    },
    save: async (revision, sealed) => {
      if (link?.revision !== revision) return false;
      link.sealed_tokens = sealed;
      return true;
    },
    reserve: async () => {
      if (reserved) return false;
      return reserved = true;
    },
    remove: async () => { link = null; },
  };
  const fixture = {
    vin: pilot.vin, expires: 300, status: 200, renewalError: null,
    data: () => ({ vin: pilot.vin,
      charge_state: { timestamp: Date.now() - 1000, charging_state: "Charging", battery_level: 39 },
      vehicle_state: { private: "hidden" },
    }),
  };
  t.mock.method(globalThis, "fetch", async (url, init) => {
    calls.push([url, init]);
    if (url === "https://fleet-auth.prd.vn.cloud.tesla.com/oauth2/v3/token") {
      if (fixture.renewalError && init.body.has("refresh_token")) {
        return Response.json({ error: fixture.renewalError }, { status: 400 });
      }
      return Response.json({ access_token: "access-" + calls.length,
        refresh_token: "refresh-" + calls.length, expires_in: fixture.expires });
    }
    if (url === base) return Response.json({ response: { vin: fixture.vin } });
    if (url !== base + "/vehicle_data_cached") throw Error("unexpected request");
    if (fixture.status !== 200) return new Response("private error", { status: fixture.status });
    return Response.json({ response: await fixture.data() });
  });
  const request = (action, extra = {}, jwt = "session") => handleRequest(
    new Request("https://example.invalid/tesla-battery", {
      method: "POST", headers: { authorization: "Bearer " + jwt },
      body: JSON.stringify({ action, vehicleId: model, ...extra }),
    }), pilot, db,
  );
  const callback = (state, code = "code=temporary") => handleCallback(
    new Request(pilot.callback + "?state=" + state + "&" + code), pilot, db);
  const start = async () => new URL((await (await request("connect")).json()).url);
  const connect = async () => {
    const url = await start();
    const result = await callback(url.searchParams.get("state"));
    assert.equal(result.status, 200);
  };
  const read = async () => (await request("read")).json();
  return { request, start, connect, callback, read, calls, db, fixture, unlock: () => reserved = false };
}

test("only the approved account and selected model can request the fixed car", async (t) => {
  const { request, read, db, calls } = harness(t);
  assert.equal((await request("connect", {}, "other")).status, 403);
  assert.equal((await request("read", { vehicleId: "wrong" })).status, 403);
  assert.equal((await request("read", { vin: pilot.vin })).status, 400);
  assert.equal((await request("wake")).status, 400);
  assert.equal((await read()).linked, false);
  db.model = async () => null;
  assert.equal((await request("connect")).status, 403);
  assert.equal(calls.length, 0);
});

test("single-use consent binds to one VIN and only returns recent charge fields", async (t) => {
  const { start, callback, read, calls, db } = harness(t);
  const url = await start();
  assert.equal(url.origin, "https://auth.tesla.com");
  assert.equal(url.searchParams.get("scope"), "openid offline_access vehicle_device_data");
  assert.equal(url.searchParams.get("redirect_uri"), pilot.callback);
  const state = url.searchParams.get("state");
  assert.equal((await callback(crypto.randomUUID())).status, 400);
  assert.equal(calls.length, 0);
  assert.equal((await callback(state)).status, 200);
  assert.equal((await callback(state)).status, 400);
  assert.equal(calls.length, 2);
  assert.equal(calls[0][1].body.get("grant_type"), "authorization_code");
  assert.equal(calls[0][1].body.get("redirect_uri"), pilot.callback);
  assert.doesNotMatch((await db.link()).sealed_tokens, /access-|refresh-/);
  const [one, two] = await Promise.all([read(), read()]);
  const result = one.reading ? one : two;
  assert.deepEqual(result, { account: pilot.account, vehicleId: model, linked: true,
    reading: { observedAt: result.reading.observedAt, percent: 39, charging: "charging" } });
  assert.equal(calls.length, 3);
  assert.equal(calls[2][0], base + "/vehicle_data_cached");
  assert.equal(calls[2][1].redirect, "error");
  assert.equal(calls[2][1].headers.Authorization, "Bearer access-1");
});

test("denial, replay and the wrong authorized car cannot create a link", async (t) => {
  const { start, callback, calls, fixture, read } = harness(t);
  const state = (await start()).searchParams.get("state");
  assert.equal((await callback(state, "error=access_denied")).status, 400);
  assert.equal((await callback(state)).status, 400);
  assert.equal(calls.length, 0);
  fixture.vin = "other";
  const result = await callback((await start()).searchParams.get("state"));
  assert.equal(result.status, 400);
  assert.doesNotMatch(await result.text(), /access-|refresh-|other/);
  assert.equal((await read()).linked, false);
});

test("rotates expiring credentials before reading and honors disconnect during refresh", async (t) => {
  const { fixture, connect, calls, read, db, unlock } = harness(t);
  fixture.expires = 15;
  await connect();
  const old = (await db.link()).sealed_tokens;
  await read();
  assert.notEqual((await db.link()).sealed_tokens, old);
  assert.equal(calls[2][1].body.get("refresh_token"), "refresh-1");
  assert.equal(calls[3][1].headers.Authorization, "Bearer access-3");
  unlock();
  db.save = async () => { await db.remove(); return false; };
  assert.equal((await read()).linked, false);
  assert.equal(calls[4][1].body.get("refresh_token"), "refresh-3");
  assert.equal(calls.length, 5);
});

test("a rejected renewal removes consent without using the expired access token", async (t) => {
  const { fixture, connect, read, calls, db } = harness(t);
  fixture.expires = 15;
  await connect();
  fixture.renewalError = "invalid_grant";
  assert.deepEqual(await read(), { linked: false, account: pilot.account, vehicleId: model });
  assert.equal(await db.link(), null);
  assert.equal(calls.length, 3);
  assert.equal(calls[2][1].body.get("grant_type"), "refresh_token");
});

test("mismatched cached VIN drops the link and never publishes the reading", async (t) => {
  const { fixture, connect, read, db } = harness(t);
  await connect();
  const original = fixture.data();
  fixture.data = () => ({ ...original, vin: "different" });
  assert.deepEqual(await read(), { linked: false, account: pilot.account, vehicleId: model });
  assert.equal(await db.link(), null);
});

test("temporary failures never wake the car or expose Tesla errors, lost consent unlinks", async (t) => {
  const { fixture, connect, read, calls, unlock } = harness(t);
  await connect();
  for (const status of [404, 412, 429, 503]) {
    fixture.status = status;
    unlock();
    assert.deepEqual(await read(), { linked: true, account: pilot.account, vehicleId: model });
  }
  unlock();
  fixture.status = 401;
  assert.equal((await read()).linked, false);
  assert.equal((await read()).linked, false);
  assert.equal(calls.length, 7);
  assert.ok(calls.slice(2).every(([url]) => url === base + "/vehicle_data_cached"));
});

test("disconnect wins over an in-flight cached response", async (t) => {
  const { request, fixture, connect, read } = harness(t);
  await connect();
  const data = fixture.data();
  fixture.data = async () => { await request("disconnect"); return data; };
  assert.deepEqual(await read(), { linked: false, account: pilot.account, vehicleId: model });
});

test("the block timestamp, not the fetch time, governs freshness and validity", () => {
  const now = Date.now();
  for (const timestamp of [null, now / 1000, now + 1, now - 300000, "now", NaN]) {
    assert.equal(observation({ timestamp, battery_level: 33 }, now), null);
  }
  for (const battery_level of [undefined, null, NaN, 102, -1, "34"]) {
    assert.equal(observation({ timestamp: now, battery_level }, now), null);
  }
  assert.deepEqual(observation({ timestamp: now, battery_level: 0 }, now),
    { observedAt: now, percent: 0 });
  for (const [charging_state, charging] of Object.entries({
    Starting: "pluggedIn", Charging: "charging", Stopped: "paused", Complete: "completed",
    NoPower: "interrupted", Disconnected: "disconnected", Other: "unknown",
  })) {
    assert.deepEqual(observation({ timestamp: now, charging_state }, now),
      { observedAt: now, charging });
  }
});
