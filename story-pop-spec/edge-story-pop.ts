// STORY POP Edge Function (이름: story-pop) - 아이 이야기를 장면으로 나누고 장면 그림을 만듭니다
// Supabase 대시보드 > Edge Functions > Deploy a new function > Via Editor 에
// 이 파일 내용을 전부 붙여넣고 이름을 story-pop 으로 해서 Deploy.
//
// 키 값은 이 파일에 적지 않습니다. Edge Functions > Secrets 에 아래 이름으로 넣습니다.
//   ANTHROPIC_API_KEY   글(장면 나누기)용
//   OPENAI_API_KEY      그림용
//   STORY_POP_CODE      가족 코드 (화면의 "어른 설정"에 넣는 암호. 원하는 글자로 정함)
// 선택 (안 넣으면 기본값):
//   STORY_TEXT_MODEL    기본 claude-sonnet-5-6
//   STORY_IMAGE_MODEL   기본 gpt-image-2.6-flare
//   STORY_IMAGE_QUALITY 기본 medium (low / medium / high)
//   STORY_DAILY_BOOKS   하루 책 한도, 기본 10
//   STORY_DAILY_IMAGES  하루 그림 한도, 기본 80

import { createClient } from "npm:@supabase/supabase-js@2";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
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
  throw new Error("server key missing");
}

const db = createClient(Deno.env.get("SUPABASE_URL")!, serverKey(), {
  auth: { persistSession: false },
});

function reply(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

const env = (k: string, d = "") => Deno.env.get(k) || d;
const clip = (v: unknown, n: number) => String(v ?? "").slice(0, n);

// 글자 수가 같을 때만 끝까지 비교 (가족 코드 확인)
function sameCode(a: string, b: string): boolean {
  if (!b || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

async function underCap(kind: "book" | "image"): Promise<boolean> {
  const cap = kind === "book"
    ? Number(env("STORY_DAILY_BOOKS", "10"))
    : Number(env("STORY_DAILY_IMAGES", "80"));
  const { data, error } = await db.rpc("story_pop_bump", { p_kind: kind, p_cap: cap });
  if (error) throw new Error("setup");
  return data === true;
}

const SCENE_SYSTEM = `You help a child turn the story they told into a picture book.
The story belongs to the child. Keep their ideas, characters, order of events and funny details. Do not add new plot.
Fix only what is needed so each page reads well aloud. Use short, warm sentences a young child can read.
Keep everything gentle and safe for young children. If the story has something scary or violent, soften it kindly.
Write the page text and the title in the same language the child used.
The hero of the book is the child. Use the hero's name.

Return only JSON, no other words:
{"title": "...", "scenes": [{"text": "...", "art": "..."}]}
- "scenes" has exactly the number of pages asked for.
- "text": 1 to 3 short sentences for that page.
- "art": one or two English sentences describing what the picture shows: the place, what the hero is doing, other characters, the mood. Do not describe the hero's face, hair or clothes. No words or letters in the picture.`;

async function makeScenes(story: string, heroName: string, pages: number) {
  const r = await fetch("https://api.anthropic.com/v1/messages", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "x-api-key": env("ANTHROPIC_API_KEY"),
      "anthropic-version": "2023-06-01",
    },
    body: JSON.stringify({
      model: env("STORY_TEXT_MODEL", "claude-sonnet-5-6"),
      max_tokens: 2000,
      system: SCENE_SYSTEM,
      messages: [{
        role: "user",
        content: `Hero's name: ${heroName}\nNumber of pages: ${pages}\n\nThe child's story:\n${story}`,
      }],
    }),
  });
  if (!r.ok) throw new Error("ai");
  const j = await r.json();
  const text = (j.content ?? []).map((c: { text?: string }) => c.text ?? "").join("");
  const a = text.indexOf("{"), z = text.lastIndexOf("}");
  if (a < 0 || z < a) throw new Error("ai");
  const out = JSON.parse(text.slice(a, z + 1));
  const scenes = (Array.isArray(out.scenes) ? out.scenes : [])
    .slice(0, 8)
    .map((s: { text?: string; art?: string }) => ({ text: clip(s.text, 400), art: clip(s.art, 500) }))
    .filter((s: { text: string }) => s.text);
  if (!scenes.length) throw new Error("ai");
  return { title: clip(out.title, 80), scenes };
}

async function makeImage(hero: string, art: string, text: string) {
  const prompt = [
    "A page illustration for a children's picture book.",
    "Style: soft watercolor and colored pencil, warm gentle colors, rounded friendly shapes, simple cozy background.",
    `The main character in every picture: ${hero}. Keep this character looking the same.`,
    `This page shows: ${art || text}`,
    "Safe and gentle for young children. No words, letters or numbers anywhere in the picture.",
  ].join("\n");
  const r = await fetch("https://api.openai.com/v1/images/generations", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      "authorization": `Bearer ${env("OPENAI_API_KEY")}`,
    },
    body: JSON.stringify({
      model: env("STORY_IMAGE_MODEL", "gpt-image-2.6-flare"),
      prompt,
      n: 1,
      size: "1536x1024",
      quality: env("STORY_IMAGE_QUALITY", "medium"),
      output_format: "jpeg",
      output_compression: 85,
    }),
  });
  if (!r.ok) {
    const body = await r.text();
    throw new Error(/moderation|safety/i.test(body) ? "blocked" : "ai");
  }
  const j = await r.json();
  const b64 = j?.data?.[0]?.b64_json;
  if (!b64) throw new Error("ai");
  return b64 as string;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ ok: false, error: "method" }, 405);
  try {
    const b = await req.json();
    const code = env("STORY_POP_CODE");
    if (!code || !env("ANTHROPIC_API_KEY") || !env("OPENAI_API_KEY")) {
      return reply({ ok: false, error: "setup" }, 503);
    }
    if (!sameCode(clip(b.code, 100), code)) return reply({ ok: false, error: "code" }, 403);

    if (b.action === "ping") return reply({ ok: true });

    if (b.action === "scenes") {
      const story = clip(b.story, 4000).trim();
      if (story.length < 10) return reply({ ok: false, error: "short" }, 400);
      const pages = Math.min(8, Math.max(3, Number(b.pages) || 6));
      if (!(await underCap("book"))) return reply({ ok: false, error: "cap" }, 429);
      const out = await makeScenes(story, clip(b.name, 40) || "the child", pages);
      return reply({ ok: true, ...out });
    }

    if (b.action === "image") {
      const hero = clip(b.hero, 300);
      const art = clip(b.art, 500), text = clip(b.text, 400);
      if (!hero || !(art || text)) return reply({ ok: false, error: "short" }, 400);
      if (!(await underCap("image"))) return reply({ ok: false, error: "cap" }, 429);
      return reply({ ok: true, image: await makeImage(hero, art, text) });
    }

    return reply({ ok: false, error: "action" }, 400);
  } catch (e) {
    const m = e instanceof Error ? e.message : "";
    const known = ["ai", "blocked", "setup"].includes(m) ? m : "server";
    return reply({ ok: false, error: known }, known === "setup" ? 503 : 500);
  }
});
