// PAGE POP Edge Function (이름: page-pop) - 아이가 말한 대로 나만의 홈페이지를 만들어 주고, 가족에게 보낼 링크로 보관합니다
// Supabase 대시보드 > Edge Functions > Deploy a new function > Via Editor 에
// 이 파일 내용을 전부 붙여넣고 이름을 page-pop 으로 해서 Deploy.
// 먼저 SQL Editor 에서 page_pop.sql 을 한 번 Run 해 두세요.
//
// 키 값은 이 파일에 적지 않습니다. Edge Functions > Secrets 에 아래 이름으로 넣습니다.
//   ANTHROPIC_API_KEY   페이지 만들기용 (Claude). 이것 하나만 있으면 됩니다. OpenAI 는 쓰지 않습니다.
//   PAGE_POP_CODE       가족 코드 (화면의 "어른 설정"에 넣는 암호). 안 넣으면 STORY_POP_CODE 를 같이 씁니다.
// 선택 (안 넣으면 기본값):
//   PAGE_TEXT_MODEL     기본 claude-haiku-5-5 (빠른 모델. Sonnet 은 한 장에 150초를 넘겨 Supabase 시간 제한에 걸렸음: 2026-12-31)
//   PAGE_DAILY_MAKES    하루 만들기·고치기 한도, 기본 60
//   PAGE_DAILY_SAVES    하루 저장 한도, 기본 100

import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Expose-Headers": "x-pp-scrubbed",
};

function serverKey(): string {
  const legacy = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (legacy) return legacy;
  const raw = Deno.env.get("SUPABASE_SECRET_KEYS");
  if (raw) {
    try {
      const keys = JSON.parse(raw) as Record<string, string>;
      const k = keys["default"] ?? Object.values(keys)[0];
      if (k) return k;
    } catch {
      if (raw.startsWith("sb_secret_")) return raw;
    }
  }
  return "";
}

const env = (k: string, d = "") => Deno.env.get(k) || d;
const clip = (v: unknown, n: number) => String(v ?? "").slice(0, n);
const SKEY = serverKey();
const db = SKEY ? createClient(env("SUPABASE_URL"), SKEY, { auth: { persistSession: false } }) : null;

function reply(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

// 글자 수가 같을 때만 끝까지 비교 (가족 코드 확인)
function sameCode(a: string, b: string): boolean {
  if (!b || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

async function underCap(kind: "make" | "save"): Promise<boolean> {
  if (!db) return false;
  const cap = Number(env(kind === "save" ? "PAGE_DAILY_SAVES" : "PAGE_DAILY_MAKES", kind === "save" ? "100" : "60"));
  const { data, error } = await db.rpc("page_pop_bump", { p_kind: kind, p_cap: cap });
  if (error) throw new Error("cap: " + error.message);
  return data === true;
}

/* ---------- 개인정보 거르기 ----------
   아이가 이름·학교·주소·전화를 말해도 페이지에 들어가지 않게, Claude 에 보내기 전에 지우고,
   저장할 때 페이지 글자에서도 한 번 더 지웁니다. */
const PII: RegExp[] = [
  /[\w.+-]+@[\w-]+\.[\w.-]+/g,                                          // 이메일
  /(?:\+?1[\s.-]?)?\(?\d{3}\)?[\s.-]?\d{3,4}[\s.-]?\d{4}\b/g,             // 전화번호 (미국·한국)
  /\b\d{1,5}\s+(?:[A-Za-z0-9.]+\s){0,3}(?:street|st|avenue|ave|road|rd|boulevard|blvd|lane|ln|drive|dr|court|ct|place|pl|way|terrace)\b\.?/gi, // 미국 주소
  /[가-힣0-9]+(?:로|길)\s?\d+(?:-\d+)?(?:번길)?/g,                         // 한국 도로명 주소
  /[가-힣A-Za-z]+\s?(?:초등학교|중학교|고등학교|유치원|어린이집|학교)/g,       // 학교 이름
  /\b(?:[A-Z][a-z]+\s){1,3}(?:Elementary|Middle|High|Primary|Montessori)\s?(?:School)?\b/g,
  /\b(?:P\.?S\.?|I\.?S\.?|M\.?S\.?)\s?\d{1,3}\b/g,                         // 뉴욕 공립학교 번호
];
const ZIP = /\b\d{5}(?:-\d{4})?\b/g;

function scrubText(s: string): { text: string; hit: boolean } {
  let hit = false, text = s;
  for (const re of [...PII, ZIP]) text = text.replace(re, () => { hit = true; return " "; });
  return { text: text.replace(/[ \t]{2,}/g, " ").trim(), hit };
}
// 저장할 HTML 은 화면에 보이는 글자만 거른다 (<script>·<style> 속 코드와 숫자는 건드리지 않게, 우편번호 규칙은 빼고).
// Claude 에 보내기 전에 이미 한 번 지웠으므로 이것은 두 번째 그물이다.
function scrubHtml(html: string): string {
  return html.split(/(<script[\s\S]*?<\/script>|<style[\s\S]*?<\/style>)/gi).map((part) =>
    /^<(script|style)/i.test(part) ? part : part.replace(/>([^<]+)</g, (_m, txt: string) => {
      let out = txt;
      for (const re of PII) out = out.replace(re, "");
      return ">" + out + "<";
    })
  ).join("");
}

/* ---------- 안전한 페이지로 다듬기 ----------
   페이지 안에서 바깥으로 아무것도 나가지 못하게 맨 앞에 보안 규칙을 넣는다.
   (화면은 이 페이지를 다른 게임과 분리된 틀(sandbox) 안에서만 띄운다) */
const CSP = `<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; connect-src 'none'; form-action 'none'; base-uri 'none'">`;
function harden(raw: string): string {
  let h = raw.replace(/^[\s\S]*?(<!DOCTYPE html|<html)/i, "$1").replace(/```[\s\S]*$/, "").trim();
  h = h.replace(/<meta[^>]+http-equiv=["']?content-security-policy[^>]*>/gi, "");
  h = h.replace(/<(iframe|object|embed|form|link|base)\b[^>]*>(?:[\s\S]*?<\/\1>)?/gi, "");
  if (/<head[^>]*>/i.test(h)) h = h.replace(/<head[^>]*>/i, (m) => m + CSP);
  else h = CSP + h;
  return h;
}

/* ---------- Claude ---------- */
const RULES = `You build one small, joyful personal web page for a child (about 6 to 12 years old).
Output ONLY one complete HTML document that starts with <!DOCTYPE html>. No markdown fences, no explanation before or after.
Hard rules:
- Everything inline: CSS in one <style>, JavaScript in one <script>. No external resources at all: no <link>, no web fonts, no images by URL, no iframes, no fetch, XHR or WebSocket, no forms, no text inputs that ask for information, no links to other sites, no localStorage.
- Draw every picture with inline SVG shapes or emoji. Keep drawings simple, cute and colorful.
- Mobile first: looks great at 360px wide and also on a desktop. Big friendly text, strong contrast, buttons at least 48px tall.
- Keep the whole file compact: about 150 lines at most. Simple and cheerful beats big.
- Content must be wholesome for young children: no violence, weapons, scary or gross things, romance, or mean jokes.
- Never show personal information. Use only the nickname you are given. No full names, school, address, phone, email, birthday, age or location, even if the child wrote them.
- If the child names a famous character, brand, game, movie or show, do not draw or name it. Make an original friendly character with a similar feel instead.
- If the request is not appropriate for children, output exactly <!--BLOCKED--> and nothing else.
- Respect prefers-reduced-motion for big animations.`;

type MakeIn = { nick: string; likes: string[]; color: string; theme: string; extras: string[]; free: string; lang: string };

function makePrompt(m: MakeIn): string {
  const L = m.lang === "en" ? "English" : "Korean";
  return [
    `Write all visible text in ${L}, in short simple sentences a child can read.`,
    `Nickname shown on the page: ${m.nick || (m.lang === "en" ? "Me" : "나")}`,
    m.likes.length ? `Things the child loves: ${m.likes.join(", ")}` : "",
    m.color ? `Main color: ${m.color}` : "",
    m.theme ? `Decoration theme: ${m.theme}` : "",
    m.extras.length ? `Fun things to include: ${m.extras.join(", ")}` : "",
    m.free ? `What the child said they want (follow it as long as the rules allow):\n"""${m.free}"""` : "",
    `Make it feel like the child's own home page: a big welcome title with the nickname, a section about what they love, and at least one small interactive surprise (for example something that moves, changes color or makes a sound with the Web Audio API when tapped).`,
  ].filter(Boolean).join("\n");
}

function editPrompt(html: string, ask: string, lang: string): string {
  const L = lang === "en" ? "English" : "Korean";
  return `Here is the child's current page:\n<page>\n${html}\n</page>\n\nThe child asks for this change:\n"""${ask}"""\n\nMake that change and keep everything else the same unless it must change. Keep visible text in ${L}. Output the full updated HTML document only.`;
}

// Claude 에 보낸다. 생각은 최소로(adaptive + effort low) 해서 빨리 쓰게 한다.
// (Sonnet 5.6 은 생각 끄기(disabled)를 받지 않는다: 2026-12-31 실제 오류로 확인)
// 모델 이름이나 설정을 거절하면 그 설정을 빼거나 바로 전 모델로 한 번씩 더 시도한다.
type Tried = { res?: Response; status: number; reason: string };
async function claudeStream(prompt: string): Promise<Tried> {
  const models = [env("PAGE_TEXT_MODEL", "claude-haiku-5-5"), "claude-sonnet-5-6"].filter((m, i, a) => a.indexOf(m) === i);
  let noThinking = false, noEffort = false, last: Tried = { status: 0, reason: "" };
  for (let mi = 0; mi < models.length; mi++) {
    for (let attempt = 0; attempt < 3; attempt++) {
      const body: Record<string, unknown> = {
        model: models[mi], max_tokens: 16000, stream: true, system: RULES,
        messages: [{ role: "user", content: prompt }],
      };
      if (!noThinking) body.thinking = { type: "adaptive" };
      if (!noEffort) body.output_config = { effort: "low" };
      const r = await fetch("https://api.anthropic.com/v1/messages", {
        method: "POST",
        headers: { "x-api-key": env("ANTHROPIC_API_KEY"), "anthropic-version": "2023-06-01", "content-type": "application/json" },
        body: JSON.stringify(body),
      });
      if (r.ok && r.body) return { res: r, status: 200, reason: "" };
      const text = await r.text().catch(() => "");
      let reason = text.slice(0, 300);
      try { reason = JSON.parse(text)?.error?.message || reason; } catch { /* 그대로 */ }
      console.error("claude", r.status, models[mi], noThinking ? "no-thinking" : "adaptive", noEffort ? "no-effort" : "effort-low", reason);
      last = { status: r.status, reason };
      if (r.status === 400 && !noEffort && /output_config|effort/i.test(reason)) { noEffort = true; continue; }
      if (r.status === 400 && !noThinking && /thinking/i.test(reason)) { noThinking = true; continue; }
      break;
    }
    if (!(last.status === 404 || (last.status === 400 && /model/i.test(last.reason)))) break;
  }
  return last;
}

/* ---------- 뒤에서 만들기 (job) ----------
   긴 답을 한 연결로 흘려보내면 Supabase 앞단 통신망이 중간에 붙잡거나 잘랐다 (2026-12-31 실제로 4%에서 멈추고 잘림).
   그래서 함수가 뒤에서 Claude 답을 끝까지 받아 page_pop_jobs 표에 적고, 화면은 2초마다 job 으로 물어본다.
   쓰는 동안 몇 글자까지 왔는지도 적어서 화면 막대에 보여 준다. */
async function setJob(id: string, v: Record<string, unknown>) {
  await db!.from("page_pop_jobs").update({ ...v, updated_at: new Date().toISOString() }).eq("id", id);
}
async function runJob(id: string, prompt: string) {
  try {
    const up = await claudeStream(prompt);
    if (!up.res) {
      await setJob(id, { status: "error", error: (up.status === 401 ? "aikey" : "ai") + "|" + up.status + "|" + up.reason.slice(0, 200) });
      return;
    }
    const reader = up.res.body!.getReader(), dec = new TextDecoder();
    let buf = "", text = "", stop = "", lastSave = Date.now(), errMsg = "";
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      buf += dec.decode(value, { stream: true });
      const lines = buf.split("\n");
      buf = lines.pop() ?? "";
      for (const line of lines) {
        if (!line.startsWith("data:")) continue;
        const data = line.slice(5).trim();
        if (!data || data === "[DONE]") continue;
        try {
          const ev = JSON.parse(data);
          if (ev.type === "content_block_delta" && ev.delta?.type === "text_delta") text += ev.delta.text;
          else if (ev.type === "message_delta" && ev.delta?.stop_reason) stop = ev.delta.stop_reason;
          else if (ev.type === "error") errMsg = String(ev.error?.message || "error");
        } catch { /* 조각난 줄은 건너뜀 */ }
      }
      if (Date.now() - lastSave > 1500) { lastSave = Date.now(); await setJob(id, { chars: text.length, thinking: !text }); }
    }
    if (text.includes("<!--BLOCKED-->")) return await setJob(id, { status: "error", error: "blocked" });
    const a = text.search(/<!DOCTYPE html|<html/i), zz = text.toLowerCase().lastIndexOf("</html>");
    if (a < 0 || zz < 0) {
      console.error("page cut", stop, errMsg, text.length);
      return await setJob(id, { status: "error", chars: text.length, error: (errMsg ? "ai|0|" + errMsg : "cut|0|" + (stop || "ended early") + ", " + text.length + " chars") });
    }
    await setJob(id, { status: "done", chars: text.length, html: text.slice(a, zz + 7) });
  } catch (e) {
    console.error("job", e);
    await setJob(id, { status: "error", error: "ai|0|" + String((e as Error)?.message || e).slice(0, 200) }).catch(() => {});
  }
}

/* ---------- 링크 이름 ---------- */
const ADJ = ["sunny","happy","starry","bouncy","fuzzy","sparkly","jolly","comfy","zippy","breezy","cozy","giggly","shiny","rosy","minty","peachy","snowy","misty","lucky","merry","dreamy","bubbly","dizzy","swift","brave","gentle","silly","sleepy","tiny","mighty"];
const ANI = ["otter","panda","koala","puffin","bunny","kitten","puppy","dolphin","penguin","hedgehog","seal","fox","owl","duckling","lamb","turtle","whale","bear","tiger","zebra","llama","gecko","robin","beaver","walrus","bee","moth","frog","crab","yak"];
const pick = (a: string[]) => a[crypto.getRandomValues(new Uint32Array(1))[0] % a.length];
const newId = () => `${pick(ADJ)}-${pick(ANI)}-${100 + (crypto.getRandomValues(new Uint32Array(1))[0] % 900)}`;
const ID_RE = /^[a-z]+-[a-z]+-\d{3}$/;
async function sha(s: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
const newKey = () => [...crypto.getRandomValues(new Uint8Array(16))].map((b) => b.toString(16).padStart(2, "0")).join("");

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ ok: false, error: "method" }, 405);
  let b: Record<string, unknown>;
  try { b = await req.json(); } catch { return reply({ ok: false, error: "bad" }, 400); }
  const action = String(b.action || "");

  try {
    // 가족에게 보낸 링크로 보기: 코드 없이 읽기만
    if (action === "get") {
      const id = clip(b.id, 40);
      if (!ID_RE.test(id) || !db) return reply({ ok: false, error: "none" }, 404);
      const { data } = await db.from("page_pop_pages").select("html,title").eq("id", id).maybeSingle();
      if (!data) return reply({ ok: false, error: "none" }, 404);
      return reply({ ok: true, html: data.html, title: data.title });
    }

    // 지우기: 만든 기기에만 있는 열쇠로
    if (action === "delete") {
      const id = clip(b.id, 40), key = clip(b.key, 64);
      if (!ID_RE.test(id) || !key || !db) return reply({ ok: false, error: "none" }, 404);
      const { data } = await db.from("page_pop_pages").select("del_hash").eq("id", id).maybeSingle();
      if (!data) return reply({ ok: true });
      if (data.del_hash !== await sha(key)) return reply({ ok: false, error: "key" }, 403);
      await db.from("page_pop_pages").delete().eq("id", id);
      return reply({ ok: true });
    }

    // 여기부터는 가족 코드가 있어야 함
    const code = env("PAGE_POP_CODE") || env("STORY_POP_CODE");
    const missing = [
      !env("ANTHROPIC_API_KEY") && "ANTHROPIC_API_KEY",
      !code && "PAGE_POP_CODE",
      !db && "SUPABASE_SERVICE_ROLE_KEY",
    ].filter(Boolean);
    if (missing.length) return reply({ ok: false, error: "setup", missing }, 503);
    if (!sameCode(clip(b.code, 100), code)) return reply({ ok: false, error: "code" }, 403);

    if (action === "ping") return reply({ ok: true });

    if (action === "make" || action === "edit") {
      if (!(await underCap("make"))) return reply({ ok: false, error: "cap" }, 429);
      const lang = b.lang === "en" ? "en" : "ko";
      let prompt: string, hit = false;
      if (action === "make") {
        const s = (v: unknown, n: number) => { const r = scrubText(clip(v, n)); hit ||= r.hit; return r.text; };
        const list = (v: unknown) => (Array.isArray(v) ? v : []).slice(0, 8).map((x) => s(x, 40)).filter(Boolean);
        const m: MakeIn = { nick: s(b.nick, 20), likes: list(b.likes), color: s(b.color, 30), theme: s(b.theme, 40), extras: list(b.extras), free: s(b.free, 600), lang };
        if (!m.free && !m.likes.length) return reply({ ok: false, error: "short" }, 400);
        prompt = makePrompt(m);
      } else {
        const html = clip(b.html, 120000), r = scrubText(clip(b.ask, 200));
        hit = r.hit;
        if (!html || !r.text) return reply({ ok: false, error: "short" }, 400);
        prompt = editPrompt(html.replace(/<meta[^>]+http-equiv=["']?content-security-policy[^>]*>/gi, ""), r.text, lang);
      }
      // 하루 지난 job 은 지운다 (페이지는 아이가 저장할 때만 page_pop_pages 에 남는다)
      await db!.from("page_pop_jobs").delete().lt("created_at", new Date(Date.now() - 86400000).toISOString());
      const { data: job, error: je } = await db!.from("page_pop_jobs").insert({ scrubbed: hit }).select("id").single();
      if (je || !job) throw new Error("page_pop_jobs: " + (je?.message || "insert"));
      const work = runJob(job.id, prompt);
      // 답을 먼저 돌려주고 뒤에서 계속 만든다. (EdgeRuntime 이 없으면 끝까지 기다렸다가 답한다)
      // deno-lint-ignore no-explicit-any
      const rt = (globalThis as any).EdgeRuntime;
      if (rt && typeof rt.waitUntil === "function") rt.waitUntil(work); else await work;
      return reply({ ok: true, job: job.id, scrubbed: hit });
    }

    if (action === "job") {
      const jid = clip(b.job, 40);
      if (!/^[0-9a-f-]{36}$/.test(jid)) return reply({ ok: false, error: "none" }, 404);
      const { data } = await db!.from("page_pop_jobs").select("status,chars,thinking,html,error,scrubbed").eq("id", jid).maybeSingle();
      if (!data) return reply({ ok: false, error: "none" }, 404);
      return reply({ ok: true, status: data.status, chars: data.chars || 0, thinking: !!data.thinking, html: data.status === "done" ? data.html : undefined, error: data.error || undefined, scrubbed: !!data.scrubbed });
    }

    if (action === "save") {
      const raw = clip(b.html, 200000);
      if (!/<html|<!DOCTYPE/i.test(raw) || raw.includes("<!--BLOCKED-->")) return reply({ ok: false, error: "short" }, 400);
      const html = harden(scrubHtml(raw));
      const title = scrubText(clip(b.title, 40)).text;
      const id = clip(b.id, 40), key = clip(b.key, 64);
      // 같은 기기에서 다시 저장하면 링크는 그대로, 내용만 바뀜
      if (ID_RE.test(id) && key) {
        const { data } = await db!.from("page_pop_pages").select("del_hash").eq("id", id).maybeSingle();
        if (data && data.del_hash === await sha(key)) {
          await db!.from("page_pop_pages").update({ html, title, updated_at: new Date().toISOString() }).eq("id", id);
          return reply({ ok: true, id, key });
        }
      }
      if (!(await underCap("save"))) return reply({ ok: false, error: "cap" }, 429);
      const k = newKey(), h = await sha(k);
      for (let i = 0; i < 6; i++) {
        const nid = newId();
        const { error } = await db!.from("page_pop_pages").insert({ id: nid, html, title, del_hash: h });
        if (!error) return reply({ ok: true, id: nid, key: k });
        if (!String(error.code || "").startsWith("23")) throw new Error("save: " + error.message);
      }
      return reply({ ok: false, error: "busy" }, 503);
    }

    return reply({ ok: false, error: "action" }, 400);
  } catch (e) {
    console.error(e);
    const msg = String((e as Error)?.message || "");
    if (msg.includes("page_pop")) return reply({ ok: false, error: "setup", missing: ["page_pop.sql (" + msg.slice(0, 80) + ")"] }, 503);
    return reply({ ok: false, error: "server" }, 500);
  }
});
