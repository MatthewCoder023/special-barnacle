// Exercises the actual Edge Function authorization gate without network access.
import assert from "node:assert/strict";
import { test } from "node:test";
import { newsAccess } from "../supabase/functions/fetch-ev-news/access.ts";

const request = (headers, method = "POST") =>
  new Request("https://example.invalid/fetch-ev-news", { method, headers });

function store(role, failure = null) {
  return {
    auth: {
      getUser: async (jwt) => jwt === "session"
        ? { data: { user: { id: "caller", user_metadata: { role: "admin" } } } }
        : { error: "invalid session" },
    },
    from(table) {
      assert.equal(table, "profiles");
      return this;
    },
    select(column) {
      assert.equal(column, "role");
      return this;
    },
    eq(column, id) {
      assert.deepEqual([column, id], ["id", "caller"]);
      return this;
    },
    async maybeSingle() {
      return { data: role ? { role } : null, error: failure };
    },
  };
}

test("news refresh requires a verified session and a current admin profile", async () => {
  const db = store("admin");
  assert.equal(await newsAccess(request({}), db), 401);
  assert.equal(await newsAccess(request({ authorization: "Bearer public-key" }), db), 401);
  const req = request({ authorization: "Bearer session" });
  for (const role of ["guest", "member", "provider", null]) {
    assert.equal(await newsAccess(req, store(role)), 403);
  }
  assert.equal(await newsAccess(req, store("admin", "failed")), 503);
  assert.equal(await newsAccess(req, db), 200);
  assert.equal(await newsAccess(request({ authorization: "Bearer session" }, "GET"), db), 405);
});

test("only a configured matching job credential permits scheduled refresh", async () => {
  const secret = crypto.randomUUID();
  const job = (value) => request({ "x-news-cron-secret": value });
  assert.equal(await newsAccess(job(secret), {}, undefined), 403);
  assert.equal(await newsAccess(job(""), {}, ""), 403);
  assert.equal(await newsAccess(job("short"), {}, "short"), 403);
  assert.equal(await newsAccess(job(crypto.randomUUID()), {}, secret), 403);
  assert.equal(await newsAccess(job(secret), {}, secret), 200);
});
