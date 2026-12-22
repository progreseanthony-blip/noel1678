import { createClient } from "npm:@supabase/supabase-js@2.99.1";

const headers = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Cache-Control": "no-store",
};

function result(status: number, message: string) {
  return Response.json(status === 200 ? { deleted: true } : { error: message }, { status, headers });
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers });
  if (request.method !== "POST") return result(405, "POST required");
  const jwt = request.headers.get("authorization")?.match(/^Bearer (\S+)$/i)?.[1];
  if (!jwt) return result(401, "Sign in again");

  const options = { auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false } };
  const url = Deno.env.get("SUPABASE_URL")!;
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY")!;
  try {
    const auth = createClient(url, anonKey, options).auth;
    // Resolve the owner on the Auth server. Never trust a client-supplied ID,
    // email, role or an editable public profile.
    const { data: { user }, error } = await auth.getUser(jwt);
    if (error || !user?.email) return result(401, "Sign in again");
    const body = await request.json().catch(() => null);
    if (body?.confirm !== true || typeof body.password !== "string" ||
        !body.password || body.password.length > 4096 ||
        Object.keys(body).some(k => k !== "password" && k !== "confirm")) {
      return result(400, "Confirmation and password required");
    }

    const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, options);
    const check = await admin.rpc("account_deletion_check", { target_id: user.id });
    if (check.data === "last_admin") return result(409, "Another administrator is required");
    if (check.error || check.data !== "ready") return result(503, "Deletion unavailable");

    const verified = await auth.signInWithPassword({ email: user.email, password: body.password });
    if (verified.error?.status === 429) return result(429, "Try again later");
    if (verified.error) return result(403, "Password verification failed");
    let deleted = false;
    try {
      if (verified.data.user?.id !== user.id || !verified.data.session) {
        return result(403, "Password verification failed");
      }
      // true requests irreversible identity erasure without cascading DELETE
      // into shared daily reports. The profile trigger runs in that transaction.
      const removal = await admin.auth.admin.deleteUser(user.id, true);
      if (removal.error) return result(503, "Deletion unavailable");
      deleted = true;
      return result(200, "");
    } finally {
      if (!deleted) await auth.signOut({ scope: "local" });
    }
  } catch {
    return result(503, "Deletion unavailable");
  }
});
