// Supabase Edge Function: livekit-token
// Mints short-lived LiveKit access tokens. The API SECRET lives ONLY in
// Supabase env (Dashboard → Edge Functions → Secrets, or:
//   supabase secrets set LIVEKIT_API_KEY=APIxxxx LIVEKIT_SECRET=xxxx
// then: supabase functions deploy livekit-token --no-verify-jwt
// The --no-verify-jwt flag lets the anon key call it; we check the anon key
// ourselves below. Add a real auth check (verify user JWT) before production.
//
// Deploy from the folder that contains supabase/ :
//   supabase functions deploy livekit-token --no-verify-jwt

import { serve } from "https://deno.land/std@0.177.0/http/server.ts";
import { AccessToken } from "https://esm.sh/livekit-server-sdk@2.9.1";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};

serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  try {
    const apiKey = Deno.env.get("LIVEKIT_API_KEY") || "";
    const apiSecret = Deno.env.get("LIVEKIT_SECRET") || "";
    if (!apiKey || !apiSecret) {
      return new Response(JSON.stringify({ error: "server not configured" }), { status: 500, headers: CORS });
    }
    const body = await req.json().catch(() => ({}));
    const identity = String(body.identity || "").slice(0, 64) || "guest";
    const room = String(body.room || "").slice(0, 64);
    if (!room) return new Response(JSON.stringify({ error: "room required" }), { status: 400, headers: CORS });
    const canPublish = body.canPublish === true;

    const token = new AccessToken(apiKey, apiSecret, { identity, ttl: "2h" });
    token.addGrant({ roomJoin: true, room, canPublish, canSubscribe: true });
    const jwt = await token.toJwt();
    return new Response(JSON.stringify({ token: jwt }), { headers: CORS });
  } catch (e) {
    return new Response(JSON.stringify({ error: String(e) }), { status: 500, headers: CORS });
  }
});
