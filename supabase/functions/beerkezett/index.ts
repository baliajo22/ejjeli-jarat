// Éjjeli Járat – Beérkezett: Discord-csatornák és Gmail-levelek gyűjtése az Irányítópultra (public.inbox tábla)
//
// Két módon hívják (mindig POST, az x-inbox-secret fejléccel):
//   {"mode":"discord"}                         – időzítve (pg_cron, 10 percenként): lehúzza a kijelölt csatornák új üzeneteit
//   {"mode":"email","items":[{id,from,subject,body,date}]} – a Gmail-fiókban futó Google Apps Script küldi a releváns leveleket
//
// Titkok (Edge Functions → Secrets), ezek SEHOVA máshova nem kerülnek:
//   INBOX_SECRET       – egy általad kitalált hosszú, véletlen szöveg; a cron és az Apps Script ugyanezt küldi
//   DISCORD_BOT_TOKEN  – a Discord-bot tokenje (Developer Portal → Bot → Reset Token)
//   DISCORD_CHANNELS   – a figyelt csatornák azonosítói vesszővel elválasztva (pl. 1234567890,9876543210)
// A SUPABASE_URL és a SUPABASE_SERVICE_ROLE_KEY automatikusan elérhető a függvényben.
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const DAPI = "https://discord.com/api/v10";

const kindOf = (s: string) => {
  const t = s.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "");
  if (/hib|bug/.test(t)) return "hiba";
  if (/otlet|javaslat|idea|suggest/.test(t)) return "otlet";
  return "egyeb";
};

async function dget(path: string) {
  const token = Deno.env.get("DISCORD_BOT_TOKEN");
  for (let i = 0; i < 3; i++) {
    const r = await fetch(DAPI + path, { headers: { Authorization: `Bot ${token}` } });
    if (r.status === 429) { const j = await r.json().catch(() => ({})); await new Promise((f) => setTimeout(f, Math.ceil(((j as any).retry_after || 1) * 1000))); continue; }
    if (!r.ok) throw new Error(`discord ${path}: ${r.status} ${await r.text()}`);
    return await r.json();
  }
  throw new Error(`discord ${path}: rate limit`);
}

// egy csatorna (vagy fórum-téma) új üzenetei, az utoljára eltárolt üzenet után
async function pullMessages(chId: string, guildId: string, kind: string, title: string) {
  const { data: last } = await db.from("inbox").select("ext_id").eq("src", "discord").eq("meta->>ch", chId)
    .order("created_at", { ascending: false }).limit(1);
  const after = last && last[0] ? last[0].ext_id : null;
  const msgs: any[] = await dget(`/channels/${chId}/messages?limit=${after ? 100 : 30}${after ? `&after=${after}` : ""}`);
  const rows = msgs
    .filter((m) => !m.author?.bot && (m.type === 0 || m.type === 19) && (m.content || (m.attachments || []).length))
    .map((m) => ({
      src: "discord",
      ext_id: m.id,
      created_at: m.timestamp,
      author: m.member?.nick || m.author?.global_name || m.author?.username || "ismeretlen",
      kind,
      title,
      body: [String(m.content || ""), ...(m.attachments || []).map((a: any) => `[melléklet] ${a.url}`)].filter(Boolean).join("\n").slice(0, 4000),
      link: `https://discord.com/channels/${guildId}/${chId}/${m.id}`,
      meta: { ch: chId },
    }));
  if (rows.length) {
    const { error } = await db.from("inbox").upsert(rows, { onConflict: "src,ext_id", ignoreDuplicates: true });
    if (error) throw error;
  }
  return rows.length;
}

async function pollDiscord() {
  const ids = (Deno.env.get("DISCORD_CHANNELS") || "").split(",").map((s) => s.trim()).filter(Boolean);
  if (!ids.length || !Deno.env.get("DISCORD_BOT_TOKEN")) return { ok: false, msg: "nincs beállítva DISCORD_BOT_TOKEN / DISCORD_CHANNELS" };
  let n = 0; const errs: string[] = [];
  for (const id of ids) {
    try {
      const ch = await dget(`/channels/${id}`);
      const kind = kindOf(ch.name || ""), guild = ch.guild_id;
      if (ch.type === 15 || ch.type === 16) {
        // fórum-csatorna: minden téma külön szál; az aktív és a nemrég archivált témákat nézzük
        const act = await dget(`/guilds/${guild}/threads/active`);
        const arch = await dget(`/channels/${id}/threads/archived/public?limit=25`).catch(() => ({ threads: [] }));
        const threads = [...(act.threads || []).filter((t: any) => t.parent_id === id), ...(arch.threads || [])];
        const seen = new Set<string>();
        for (const t of threads) { if (seen.has(t.id)) continue; seen.add(t.id); n += await pullMessages(t.id, guild, kind, `#${ch.name} · ${t.name}`); }
      } else {
        n += await pullMessages(id, guild, kind, `#${ch.name}`);
      }
    } catch (e) { errs.push(String(e)); console.error(e); }
  }
  return { ok: !errs.length, uj: n, hibak: errs };
}

async function takeEmails(items: any[]) {
  const rows = (Array.isArray(items) ? items : []).slice(0, 50).filter((x) => x && x.id).map((x) => {
    const subject = String(x.subject || "").slice(0, 200), body = String(x.body || "").slice(0, 4000);
    return {
      src: "email",
      ext_id: String(x.id).slice(0, 100),
      created_at: x.date ? new Date(x.date).toISOString() : new Date().toISOString(),
      author: String(x.from || "").slice(0, 200),
      kind: kindOf(subject + " " + body),
      title: subject,
      body,
      meta: {},
    };
  });
  if (rows.length) {
    const { error } = await db.from("inbox").upsert(rows, { onConflict: "src,ext_id", ignoreDuplicates: true });
    if (error) throw error;
  }
  return { ok: true, uj: rows.length };
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("method", { status: 405 });
  const secret = Deno.env.get("INBOX_SECRET");
  if (!secret || req.headers.get("x-inbox-secret") !== secret) return new Response("forbidden", { status: 403 });
  let body: any;
  try { body = await req.json(); } catch { return new Response("bad json", { status: 400 }); }
  try {
    const res = body?.mode === "email" ? await takeEmails(body.items) : body?.mode === "discord" ? await pollDiscord() : { ok: false, msg: "ismeretlen mode" };
    return new Response(JSON.stringify(res), { status: 200, headers: { "Content-Type": "application/json" } });
  } catch (e) {
    console.error(e);
    return new Response(JSON.stringify({ ok: false, msg: String(e) }), { status: 500, headers: { "Content-Type": "application/json" } });
  }
});
