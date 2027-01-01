// Prognosis Prep payments (Supabase Edge Function "billing"). Holds no secrets: they live in
// Supabase > Edge Functions > Secrets as STRIPE_SECRET_KEY and STRIPE_WEBHOOK_SECRET.
//   POST /billing          {"action":"checkout","plan":"monthly|half|yearly"} or {"action":"portal"}   (signed-in student)
//   POST /billing/webhook  events from Stripe, checked against the signing secret
// Deployed with verify_jwt off because Stripe has no Supabase login: both routes check the caller below.

const env = (k: string): string => Deno.env.get(k) ?? "";
const SITE = "https://prognosisprep.com.au";
const SB = env("SUPABASE_URL");
const named = (json: string): string => { try { return JSON.parse(json).default ?? ""; } catch { return ""; } };
const SB_SECRET = named(env("SUPABASE_SECRET_KEYS")) || env("SUPABASE_SERVICE_ROLE_KEY");
const SB_PUBLIC = named(env("SUPABASE_PUBLISHABLE_KEYS")) || env("SUPABASE_ANON_KEY");

// Keep in step with PLANS in index.html. Changing an amount makes a new Stripe price; current subscribers keep theirs.
const PLANS: Record<string, { name: string; cents: number; months: number }> = {
  monthly: { name: "Prognosis Prep: Monthly", cents: 1500, months: 1 },
  half: { name: "Prognosis Prep: 6 months", cents: 7200, months: 6 },
  yearly: { name: "Prognosis Prep: Yearly", cents: 12000, months: 12 },
};
const ENTITLED = ["active", "trialing", "past_due"];
const GRACE_DAYS = 7; // access kept after a failed renewal while Stripe retries the card

const CORS = {
  "Access-Control-Allow-Origin": SITE, "Vary": "Origin",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type", "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const reply = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });
class HttpError extends Error {
  status: number;
  constructor(status: number, message: string) { super(message); this.status = status; }
}
const isTestKey = () => /^(sk|rk)_test_/.test(env("STRIPE_SECRET_KEY"));

// deno-lint-ignore no-explicit-any
type Any = any;
async function stripe(method: string, path: string, params?: Record<string, string>, idem?: string): Promise<Any> {
  const q = params ? new URLSearchParams(params).toString() : "";
  const res = await fetch("https://api.stripe.com/v1/" + path + (method === "GET" && q ? "?" + q : ""), {
    method,
    headers: {
      Authorization: "Bearer " + env("STRIPE_SECRET_KEY"), "Stripe-Version": "2026-09-30.endive",
      "Content-Type": "application/x-www-form-urlencoded", ...(idem ? { "Idempotency-Key": idem } : {}),
    },
    body: method === "POST" ? q : undefined,
  });
  const j = await res.json();
  if (!res.ok) { const e: Any = new Error(`stripe ${res.status} ${j?.error?.code ?? j?.error?.type ?? ""}`); e.code = j?.error?.code; throw e; }
  return j;
}
async function db(method: string, path: string, body?: unknown, prefer = "return=minimal"): Promise<Any> {
  const headers: Record<string, string> = { apikey: SB_SECRET, "Content-Type": "application/json", Prefer: prefer };
  if (!SB_SECRET.startsWith("sb_")) headers.Authorization = "Bearer " + SB_SECRET;
  const res = await fetch(SB + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
  const t = await res.text();
  if (!res.ok) { const e: Any = new Error(`database ${res.status}`); e.status = res.status; throw e; }
  return t ? JSON.parse(t) : null;
}
const rowFor = async (uid: string) =>
  (await db("GET", `/rest/v1/subscriptions?user_id=eq.${encodeURIComponent(uid)}&select=*`))?.[0] ?? null;
const saveRow = (row: Record<string, unknown>) =>
  db("POST", "/rest/v1/subscriptions?on_conflict=user_id", { ...row, updated_at: new Date().toISOString() }, "resolution=merge-duplicates,return=minimal");

/* ---------- student requests ---------- */
async function caller(req: Request): Promise<Any> {
  const auth = req.headers.get("authorization") ?? "";
  if (!/^Bearer .+/.test(auth)) throw new HttpError(401, "sign in first");
  const res = await fetch(SB + "/auth/v1/user", { headers: { apikey: SB_PUBLIC, Authorization: auth } });
  const u = res.ok ? await res.json() : null;
  if (!u?.id) throw new HttpError(401, "sign in first");
  return u;
}
async function priceId(plan: string): Promise<string> {
  const p = PLANS[plan], key = `prognosis_${plan}_aud_${p.cents}`;
  const found = await stripe("GET", "prices", { "lookup_keys[]": key, active: "true", limit: "1" });
  if (found.data[0]) return found.data[0].id;
  const yearly = p.months === 12;
  const made = await stripe("POST", "prices", {
    currency: "aud", unit_amount: String(p.cents), lookup_key: key, "product_data[name]": p.name,
    "recurring[interval]": yearly ? "year" : "month", "recurring[interval_count]": yearly ? "1" : String(p.months),
  }, "price-" + key);
  return made.id;
}
async function customerId(u: Any, row: Any): Promise<string> {
  const old = row?.stripe_customer_id;
  if (old) {
    try { const c = await stripe("GET", "customers/" + old); if (!c.deleted) return c.id; }
    catch (e) { if ((e as Any).code !== "resource_missing") throw e; } // e.g. a test customer after going live
  }
  const c = await stripe("POST", "customers", { email: u.email, "metadata[user_id]": u.id }, `customer-${u.id}-${old ?? "new"}`);
  await saveRow({ user_id: u.id, stripe_customer_id: c.id });
  return c.id;
}
async function checkout(u: Any, plan: string) {
  if (!Object.hasOwn(PLANS, plan)) throw new HttpError(400, "unknown plan");
  const customer = await customerId(u, await rowFor(u.id));
  const subs = await stripe("GET", "subscriptions", { customer, status: "all", limit: "100" });
  if (subs.data.some((s: Any) => [...ENTITLED, "unpaid", "paused"].includes(s.status))) throw new HttpError(409, "already subscribed");
  // Close any checkout page left open in another tab, so nobody can pay twice.
  const open = await stripe("GET", "checkout/sessions", { customer, status: "open", limit: "20" });
  for (const s of open.data) await stripe("POST", `checkout/sessions/${s.id}/expire`);
  const s = await stripe("POST", "checkout/sessions", {
    mode: "subscription", customer, client_reference_id: u.id,
    "line_items[0][price]": await priceId(plan), "line_items[0][quantity]": "1",
    "subscription_data[metadata][user_id]": u.id, "subscription_data[metadata][plan]": plan,
    // Sell directly in Australian dollars by card. Managed Payments (on by default for new Stripe accounts) would
    // make Stripe the legal seller and add a 3.5% fee, which doesn't match our Terms.
    "managed_payments[enabled]": "false", "adaptive_pricing[enabled]": "false", "allowed_payment_method_types[0]": "card",
    success_url: SITE + "/?billing=success", cancel_url: SITE + "/?billing=cancelled",
  });
  return s.url;
}
async function portal(u: Any) {
  const row = await rowFor(u.id);
  if (!row?.stripe_customer_id) throw new HttpError(404, "no subscription");
  const list = await stripe("GET", "billing_portal/configurations", { active: "true", limit: "100" });
  let cfg = list.data.find((c: Any) => c.metadata?.app === "prognosis-1");
  if (!cfg) {
    cfg = await stripe("POST", "billing_portal/configurations", {
      "metadata[app]": "prognosis-1",
      "business_profile[privacy_policy_url]": SITE + "/#privacy", "business_profile[terms_of_service_url]": SITE + "/#terms",
      "features[invoice_history][enabled]": "true", "features[payment_method_update][enabled]": "true",
      "features[subscription_cancel][enabled]": "true", "features[subscription_cancel][mode]": "at_period_end",
    }, "portal-config-1");
  }
  const s = await stripe("POST", "billing_portal/sessions", { customer: row.stripe_customer_id, configuration: cfg.id, return_url: SITE + "/?billing=managed" });
  return s.url;
}

/* ---------- Stripe events ---------- */
async function signedByStripe(body: string, header: string): Promise<boolean> {
  const secret = env("STRIPE_WEBHOOK_SECRET");
  if (!secret) return false;
  let t = ""; const sigs: string[] = [];
  for (const part of header.split(",")) { const [k, v] = part.trim().split("="); if (k === "t") t = v; if (k === "v1" && v) sigs.push(v); }
  if (!/^\d+$/.test(t) || Math.abs(Date.now() / 1000 - Number(t)) > 300) return false;
  const enc = new TextEncoder();
  const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const want = [...new Uint8Array(await crypto.subtle.sign("HMAC", key, enc.encode(t + "." + body)))].map((b) => b.toString(16).padStart(2, "0")).join("");
  let ok = false;
  for (const s of sigs) { if (s.length !== want.length) continue; let d = 0; for (let i = 0; i < s.length; i++) d |= s.charCodeAt(i) ^ want.charCodeAt(i); if (d === 0) ok = true; }
  return ok;
}
async function syncSubscription(id: string): Promise<string> {
  const s = await stripe("GET", "subscriptions/" + id); // always the current state, so late or repeated events do no harm
  const uid = s.metadata?.user_id;
  if (!uid || !/^[0-9a-f-]{36}$/i.test(uid)) return "ignored: not a site subscription";
  let user: Any;
  try { user = await db("GET", "/auth/v1/admin/users/" + uid); }
  catch (e) { if ((e as Any).status === 404) return "ignored: account deleted"; throw e; }
  // Anyone can type in a test card, so a test subscription only counts for accounts marked as testers.
  if (!s.livemode && user.app_metadata?.stripe_tester !== true) return "ignored: test payment";
  const entitled = ENTITLED.includes(s.status), row = await rowFor(uid);
  if (row && !entitled && (row.status === "comp" || (row.stripe_subscription_id && row.stripe_subscription_id !== s.id))) return "ignored: older subscription";
  const item = s.items?.data?.[0] ?? {};
  let end = item.current_period_end ?? s.current_period_end;
  const start = item.current_period_start ?? s.current_period_start;
  // No end date means no expiry in has_access(), so never save a paid status without one.
  if (entitled && !end) throw new Error("subscription has no period end");
  // Stripe moves the period on before a renewal is paid, so an unpaid renewal only gets a few days.
  if (s.status === "past_due" && start) end = Math.min(end, start + GRACE_DAYS * 86400);
  await saveRow({
    user_id: uid, status: s.status, plan: s.metadata?.plan ?? null, current_period_end: end ? new Date(end * 1000).toISOString() : null,
    cancels: !!(s.cancel_at_period_end || s.cancel_at), stripe_customer_id: typeof s.customer === "string" ? s.customer : s.customer?.id, stripe_subscription_id: s.id,
  });
  return "saved: " + s.status;
}
async function webhook(req: Request): Promise<Response> {
  const body = await req.text();
  if (!await signedByStripe(body, req.headers.get("stripe-signature") ?? "")) return reply(400, { error: "bad signature" });
  const ev = JSON.parse(body), o = ev.data?.object ?? {};
  if (ev.livemode === isTestKey()) return reply(200, { result: "ignored: wrong mode" });
  let id: Any = null;
  if (String(ev.type).startsWith("customer.subscription.")) id = o.id;
  else if (ev.type === "checkout.session.completed") id = o.subscription;
  else if (["invoice.paid", "invoice.payment_failed"].includes(ev.type)) id = o.parent?.subscription_details?.subscription ?? o.subscription;
  if (id && typeof id === "object") id = id.id;
  const result = id ? await syncSubscription(id) : "ignored: " + ev.type;
  console.log(ev.type, result);
  return reply(200, { result });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
  if (req.method !== "POST") return reply(405, { error: "method not allowed" });
  try {
    if (new URL(req.url).pathname.replace(/\/+$/, "").endsWith("/webhook")) return await webhook(req);
    const u = await caller(req);
    const b = await req.json().catch(() => ({}));
    if (!env("STRIPE_SECRET_KEY")) throw new HttpError(503, "payments are not set up yet");
    if (isTestKey() && u.app_metadata?.stripe_tester !== true) throw new HttpError(403, "payments are not open yet");
    if (b.action === "checkout") return reply(200, { url: await checkout(u, String(b.plan)) });
    if (b.action === "portal") return reply(200, { url: await portal(u) });
    throw new HttpError(400, "unknown action");
  } catch (e) {
    if (e instanceof HttpError) return reply(e.status, { error: e.message });
    console.error(String(e));
    return reply(500, { error: "something went wrong" });
  }
});
