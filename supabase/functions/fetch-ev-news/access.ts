import { timingSafeEqual } from "node:crypto";
import type { SupabaseClient } from "jsr:@supabase/supabase-js@2";

// The function writes using a service client. Check the caller before
// reading feeds, returning run information or performing any maintenance.
export async function newsAccess(
  req: Request,
  db: SupabaseClient,
  cronSecret: string | undefined,
): Promise<number> {
  if (req.method !== "POST") return 405;
  const supplied = req.headers.get("x-news-cron-secret");
  if (supplied !== null) {
    if (!cronSecret || cronSecret.trim().length < 32) return 403;
    const encoder = new TextEncoder();
    const expected = encoder.encode(cronSecret);
    const received = encoder.encode(supplied);
    return received.length === expected.length && timingSafeEqual(received, expected)
      ? 200 : 403;
  }

  const token = req.headers.get("authorization")?.match(/^Bearer\s+(\S+)$/i)?.[1];
  if (!token) return 401;
  try {
    const { data, error } = await db.auth.getUser(token);
    if (error || !data?.user?.id) return 401;
    const { data: profile, error: failure } = await db.from("profiles")
      .select("role").eq("id", data.user.id).maybeSingle();
    if (failure) return 503;
    return profile?.role === "admin" ? 200 : 403;
  } catch {
    return 503;
  }
}
