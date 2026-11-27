// Supabase backend config — STEP 1 of the GitHub + Vercel + Supabase move.
// 1. Create a free project at https://supabase.com (see src/backend/README.md).
// 2. Paste your project URL + anon key below, set enabled: true.
// 3. Tell me and I'll wire auth, wallet ledger, presence and top-up orders into the app.
// Until enabled:true, the app keeps using its built-in local wallet (works offline).
window.SUPABASE_CONFIG = {
  url: "https://xyzcompany.supabase.co",
  anonKey: "PASTE_YOUR_ANON_KEY_HERE",
  enabled: false,
  // Public LiveKit Cloud URL (safe to commit — it is NOT a secret).
  // The API SECRET goes ONLY in Supabase Edge Function secrets, never here.
  livekitUrl: "wss://your-project.livekit.cloud"
};
