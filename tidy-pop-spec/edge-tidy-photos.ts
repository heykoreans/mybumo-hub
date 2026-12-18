// TIDY POP 사진 Edge Function (이름: tidy-photos) - 자기 전 사진 + 수학 질문 사진
// Supabase 대시보드 > Edge Functions > Deploy a new function > Via Editor 에
// 이 파일 내용을 전부 붙여넣고 Deploy.
// 키 값은 Supabase가 자동으로 넣어 주므로 여기에 아무 키도 적지 않습니다.

import { createClient } from "npm:@supabase/supabase-js@2";

const BUCKET = "tidy-photos";
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

// 서버 전용 키: 예전 방식(service_role)이 있으면 그걸 쓰고, 없으면 새 방식(secret) 키를 씀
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

const db = createClient(
  Deno.env.get("SUPABASE_URL")!,
  serverKey(),
  { auth: { persistSession: false } },
);

function reply(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

function toBytes(b64: string): Uint8Array {
  const clean = b64.replace(/^data:image\/jpeg;base64,/, "");
  const bin = atob(clean);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

const isJpeg = (u: Uint8Array) =>
  u.length > 3 && u[0] === 0xff && u[1] === 0xd8 && u[2] === 0xff;

// deno-lint-ignore no-explicit-any
async function rpc(fn: string, args: Record<string, unknown>): Promise<any> {
  const { data, error } = await db.rpc(fn, args);
  if (error) throw new Error(`${fn}: ${error.message}`);
  return data;
}

async function removeFiles(paths: (string | null | undefined)[]) {
  const list = paths.filter((p): p is string => !!p);
  if (list.length) await db.storage.from(BUCKET).remove(list);
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ ok: false, error: "method" }, 405);

  try {
    const b = await req.json();

    // 아이: 사진 올리기 (PIN 없음)
    if (b.action === "upload") {
      let full: Uint8Array, thumb: Uint8Array;
      try {
        full = toBytes(String(b.image ?? ""));
        thumb = toBytes(String(b.thumb ?? ""));
      } catch {
        return reply({ ok: false, error: "bad_image" });
      }
      if (!isJpeg(full) || !isJpeg(thumb) || full.length > 1_500_000 || thumb.length > 200_000) {
        return reply({ ok: false, error: "bad_image" });
      }

      const begin = await rpc("tidy_photo_begin", {
        p_callsign: b.callsign, p_today: b.today, p_zone: b.zone,
      });
      if (!begin.ok) return reply(begin);

      const up1 = await db.storage.from(BUCKET)
        .upload(begin.path, full, { contentType: "image/jpeg", upsert: false });
      if (up1.error) throw new Error(`upload: ${up1.error.message}`);
      const up2 = await db.storage.from(BUCKET)
        .upload(begin.thumb_path, thumb, { contentType: "image/jpeg", upsert: false });
      if (up2.error) {
        await removeFiles([begin.path]);
        throw new Error(`upload thumb: ${up2.error.message}`);
      }

      const done = await rpc("tidy_photo_commit", {
        p_callsign: b.callsign, p_today: b.today, p_zone: b.zone,
        p_path: begin.path, p_thumb_path: begin.thumb_path,
      });
      if (!done.ok) {
        await removeFiles([begin.path, begin.thumb_path]);
        return reply(done);
      }
      await removeFiles([done.old_path, done.old_thumb_path]); // 다시 찍은 경우 예전 사진 삭제
      return reply(done.state);
    }

    // 부모: 사진 목록 (PIN 필요). 주소는 1시간 동안만 열림
    if (b.action === "list") {
      const r = await rpc("tidy_photo_list", {
        p_callsign: b.callsign, p_today: b.today, p_pin: b.pin, p_day: b.day ?? null,
      });
      if (!r.ok) return reply(r);
      const photos = r.photos ?? [];
      if (photos.length) {
        // deno-lint-ignore no-explicit-any
        const paths = photos.flatMap((p: any) => [p.path, p.thumb_path]);
        const { data, error } = await db.storage.from(BUCKET).createSignedUrls(paths, 3600);
        if (error) throw new Error(`sign: ${error.message}`);
        const map = new Map((data ?? []).map((d: { path: string | null; signedUrl: string }) => [d.path, d.signedUrl]));
        for (const p of photos) {
          p.url = map.get(p.path) ?? null;
          p.thumb_url = map.get(p.thumb_path) ?? null;
          delete p.path;
          delete p.thumb_path;
        }
      }
      return reply({ ok: true, day: r.day, days: r.days, photos });
    }

    // 부모: 사진 삭제 (PIN 필요)
    if (b.action === "remove") {
      const r = await rpc("tidy_photo_remove", {
        p_callsign: b.callsign, p_today: b.today, p_pin: b.pin, p_id: b.id,
      });
      if (!r.ok) return reply(r);
      await removeFiles([r.old_path, r.old_thumb_path]);
      return reply({ ok: true });
    }

    // 아이: 수학 질문에 사진 붙이기 (PIN 없음, 질문을 만든 지 15분 안에 한 번만)
    if (b.action === "math_photo") {
      let full: Uint8Array, thumb: Uint8Array;
      try {
        full = toBytes(String(b.image ?? ""));
        thumb = toBytes(String(b.thumb ?? ""));
      } catch {
        return reply({ ok: false, error: "bad_image" });
      }
      if (!isJpeg(full) || !isJpeg(thumb) || full.length > 1_500_000 || thumb.length > 200_000) {
        return reply({ ok: false, error: "bad_image" });
      }
      const begin = await rpc("tidy_math_photo_begin", {
        p_callsign: b.callsign, p_today: b.today, p_id: b.id,
      });
      if (!begin.ok) return reply(begin);
      const up1 = await db.storage.from(BUCKET)
        .upload(begin.path, full, { contentType: "image/jpeg", upsert: false });
      if (up1.error) throw new Error(`upload: ${up1.error.message}`);
      const up2 = await db.storage.from(BUCKET)
        .upload(begin.thumb_path, thumb, { contentType: "image/jpeg", upsert: false });
      if (up2.error) {
        await removeFiles([begin.path]);
        throw new Error(`upload thumb: ${up2.error.message}`);
      }
      const done = await rpc("tidy_math_photo_commit", {
        p_callsign: b.callsign, p_today: b.today, p_id: b.id,
        p_path: begin.path, p_thumb_path: begin.thumb_path,
      });
      if (!done.ok) {
        await removeFiles([begin.path, begin.thumb_path]);
        return reply(done);
      }
      return reply(done.state);
    }

    // 부모: 수학 질문 사진 주소 (PIN 필요). 주소는 1시간 동안만 열림
    if (b.action === "math_list") {
      const r = await rpc("tidy_math_photo_list", {
        p_callsign: b.callsign, p_today: b.today, p_pin: b.pin,
      });
      if (!r.ok) return reply(r);
      const photos = r.photos ?? [];
      const out: { id: string; url: string | null; thumb_url: string | null }[] = [];
      if (photos.length) {
        // deno-lint-ignore no-explicit-any
        const paths = photos.flatMap((p: any) => [p.path, p.thumb_path]);
        const { data, error } = await db.storage.from(BUCKET).createSignedUrls(paths, 3600);
        if (error) throw new Error(`sign: ${error.message}`);
        const map = new Map<string | null, string>(
          (data ?? []).map((d: { path: string | null; signedUrl: string }) => [d.path, d.signedUrl] as [string | null, string]),
        );
        // deno-lint-ignore no-explicit-any
        for (const p of photos as any[]) {
          out.push({ id: p.id, url: map.get(p.path) ?? null, thumb_url: map.get(p.thumb_path) ?? null });
        }
      }
      return reply({ ok: true, photos: out });
    }

    return reply({ ok: false, error: "bad_action" });
  } catch (e) {
    const msg = String((e as Error)?.message ?? e);
    console.error(msg);
    // 잘못된 날짜/가족 같은 예상된 오류는 그대로 알려 줌
    for (const code of ["invalid_day", "family_not_found", "math_not_found"]) {
      if (msg.includes(code)) return reply({ ok: false, error: code });
    }
    return reply({ ok: false, error: "server_error" }, 500);
  }
});
