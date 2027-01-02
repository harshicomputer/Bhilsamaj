import { createClient } from "npm:@supabase/supabase-js@2.121.0";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: Record<string, unknown>, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders,
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store, max-age=0",
      "Pragma": "no-cache",
    },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ error: "केवल POST अनुरोध मान्य है।" }, 405);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const publicKey = Deno.env.get("SUPABASE_ANON_KEY") ?? Deno.env.get("SUPABASE_PUBLISHABLE_KEY");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !publicKey || !serviceKey) {
    return json({ error: "सर्वर सेटिंग उपलब्ध नहीं है।" }, 500);
  }

  const authorization = req.headers.get("Authorization") ?? "";
  const bearer = authorization.match(/^Bearer\s+(.+)$/i)?.[1];
  if (!bearer) return json({ error: "लॉगिन आवश्यक है।" }, 401);

  try {
    const caller = createClient(supabaseUrl, publicKey, {
      global: { headers: { Authorization: `Bearer ${bearer}` } },
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    });
    const { data: userData, error: userError } = await caller.auth.getUser(bearer);
    if (userError || !userData.user) return json({ error: "लॉगिन की पुष्टि नहीं हुई।" }, 401);

    const { data: isAdmin, error: adminError } = await caller.rpc("is_committee_admin");
    if (adminError || isAdmin !== true) return json({ error: "केवल समिति Admin यह काम कर सकता है।" }, 403);

    const payload = await req.json().catch(() => null) as { user_id?: unknown } | null;
    const userId = typeof payload?.user_id === "string" ? payload.user_id.trim() : "";
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(userId)) {
      return json({ error: "सदस्य खाता ID सही नहीं है।" }, 400);
    }

    const service = createClient(supabaseUrl, serviceKey, {
      auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
    });
    const { data: account, error: accountError } = await service
      .from("member_accounts")
      .select("user_id,must_change_password")
      .eq("user_id", userId)
      .maybeSingle();
    if (accountError) return json({ error: "सदस्य खाता जाँचा नहीं जा सका।" }, 500);
    if (!account) return json({ error: "सदस्य खाता नहीं मिला।" }, 404);

    const temporaryPassword = `Bhil@${crypto.randomUUID().replaceAll("-", "")}9Aa`;
    const { error: flagError } = await service
      .from("member_accounts")
      .update({ must_change_password: true, updated_at: new Date().toISOString() })
      .eq("user_id", userId);
    if (flagError) return json({ error: "पासवर्ड reset की तैयारी नहीं हुई।" }, 500);

    const { error: passwordError } = await service.auth.admin.updateUserById(userId, { password: temporaryPassword });
    if (passwordError) {
      await service
        .from("member_accounts")
        .update({ must_change_password: account.must_change_password, updated_at: new Date().toISOString() })
        .eq("user_id", userId);
      return json({ error: "नया अस्थायी पासवर्ड जारी नहीं हुआ।" }, 500);
    }

    await service.from("profile_activity_logs").insert({
      actor_user_id: userData.user.id,
      event: `member_password_reset_issued:${userId}`,
    });

    return json({ temporary_password: temporaryPassword });
  } catch (_error) {
    return json({ error: "पासवर्ड reset पूरा नहीं हुआ।" }, 500);
  }
});
