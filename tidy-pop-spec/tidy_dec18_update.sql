-- =====================================================================
-- TIDY POP: 12월 18일 업데이트 (콜사인: tidypop)
-- Supabase SQL Editor 에 전체 붙여넣고 Run 한 번이면 끝.
-- 마지막 결과 6줄(포근한 침대 → 훅 구석 → 창틀 → 서랍장 위 → 숙제 책상 → 공책 칸)과
-- 오른쪽 math 칸에 ok 가 나오면 성공.
--
-- 들어 있는 것
--  1) 다시 시작하는 방 정리 퀘스트 6개 (12월 18일 사진 기준)
--  2) 수학 숙제 도우미: 아이가 막히면 사진과 함께 아빠한테 질문, 부모 설정에서 답장
-- 기존 기록은 그대로입니다. 두 번 실행해도 괜찮습니다.
-- =====================================================================

-- =====================================================================
-- 2) 수학 숙제 도우미: 막히면 아빠한테 물어보기
-- =====================================================================
create table if not exists public.tidy_math_questions (
  id         uuid primary key default gen_random_uuid(),
  family_id  uuid not null references public.tidy_families(id) on delete cascade,
  created_at timestamptz not null default now(),
  kind       text not null check (kind in ('dont_get','stuck','check')),
  page       text check (page is null or char_length(page) <= 40),
  note       text check (note is null or char_length(note) <= 300),
  tried      boolean not null default false,
  path       text,
  thumb_path text,
  status     text not null default 'open' check (status in ('open','answered','done','self')),
  reply      text check (reply is null or char_length(reply) <= 500),
  replied_at timestamptz,
  closed_at  timestamptz
);
create index if not exists tidy_math_family_idx on public.tidy_math_questions(family_id, created_at desc);
alter table public.tidy_math_questions enable row level security;
revoke all on public.tidy_math_questions from anon, authenticated;

-- 상태 함수: math_questions(최근 30일, 최대 30개, 사진 주소 없이), math_open(기다리는 질문 수) 추가
create or replace function public._tidy_state(p_fid uuid, p_day date) returns json
language sql security definer set search_path = public as $$
  select json_build_object(
    'ok', true,
    'child_name', (select child_name from tidy_families where id = p_fid),
    'stars',  (select coalesce(sum(delta),0) from tidy_ledger where family_id = p_fid),
    'total',  (select coalesce(sum(delta),0) from tidy_ledger where family_id = p_fid and delta > 0 and kind <> 'adjust'),
    'streak', public._tidy_streak(p_fid, p_day),
    'days',   (select coalesce(json_agg(json_build_object('day',day,'zones',zones,'all_bonus',all_bonus,
                        'parent_checked',parent_checked,'streak_paid',streak_paid,
                        'journal',journal,'photo_bonus',photo_bonus,'rest_day',rest_day) order by day),'[]'::json)
                 from tidy_days where family_id = p_fid and day > p_day - 7 and day <= p_day),
    'quests', (select coalesce(json_agg(quest_id),'[]'::json) from tidy_quests where family_id = p_fid),
    'custom_quests', (select coalesce(json_agg(json_build_object(
                        'id',id,'name',name,'name_ko',name_ko,'steps',steps,'steps_ko',steps_ko,
                        'stars',stars,'done',done_at is not null,'done_at',done_at) order by created_at),'[]'::json)
                 from tidy_custom_quests where family_id = p_fid and active),
    'rewards',(select coalesce(json_agg(json_build_object('id',id,'cat',cat,'name',name,'cost',cost) order by cost),'[]'::json)
                 from tidy_rewards where family_id = p_fid and active),
    'ledger', (select coalesce(json_agg(x),'[]'::json) from (
                 select delta, reason, created_at from tidy_ledger
                  where family_id = p_fid order by id desc limit 20) x),
    'check_items', (select coalesce(json_agg(json_build_object(
                        'id',id,'zone',zone,'text_en',text_en,'text_ko',text_ko,'sort',sort)
                        order by zone, sort, created_at),'[]'::json)
                 from tidy_check_items where family_id = p_fid and active),
    'check_marks', (select coalesce(json_agg(item_id),'[]'::json)
                 from tidy_check_marks where family_id = p_fid and day = p_day),
    'photo_zones', (select coalesce(json_agg(zone),'[]'::json)
                 from tidy_photos where family_id = p_fid and day = p_day),
    'times_today', (select json_build_object(
                        'played', true,
                        'finished', finished_at is not null,
                        'correct', correct,
                        'stars', stars)
                 from tidy_times_runs where family_id = p_fid and day = p_day and official),
    'times_practice_today', (select count(*) from tidy_times_runs
                 where family_id = p_fid and day = p_day and not official and finished_at is not null),
    'rest_days', (select coalesce(json_agg(day order by day),'[]'::json)
                 from tidy_days where family_id = p_fid and rest_day
                  and day between p_day - 31 and p_day + 62),
    'rest_left_this_month', 3 - (select count(*) from tidy_days where family_id = p_fid and rest_day
                  and date_trunc('month', day) = date_trunc('month', p_day)),
    'paused', exists (select 1 from tidy_pauses where family_id = p_fid and end_day is null),
    'paused_since', (select start_day from tidy_pauses where family_id = p_fid and end_day is null),
    'pause_ranges', (select coalesce(json_agg(json_build_object('start',start_day,'end',end_day) order by start_day),'[]'::json)
                 from tidy_pauses where family_id = p_fid
                  and (end_day is null or end_day >= p_day - 62)),
    'math_questions', (select coalesce(json_agg(json_build_object(
                        'id',id,'created_at',created_at,'kind',kind,'page',page,'note',note,'tried',tried,
                        'status',status,'reply',reply,'replied_at',replied_at,
                        'has_photo', path is not null) order by created_at desc),'[]'::json)
                 from (select * from tidy_math_questions where family_id = p_fid
                        and created_at > now() - interval '30 days'
                        order by created_at desc limit 30) mq),
    'math_open', (select count(*) from tidy_math_questions where family_id = p_fid and status = 'open')
  )
$$;

-- 아이: 질문 보내기 (PIN 없음). 사진은 그다음 Edge Function 으로 붙임
create or replace function public.tidy_math_ask(
  p_callsign text, p_today date, p_kind text, p_page text, p_note text, p_tried boolean)
returns json language plpgsql security definer set search_path = public as $$
declare fid uuid; qid uuid; recent int;
begin
  perform public._tidy_check_day(p_today);
  fid := public._tidy_family(p_callsign);
  if p_kind not in ('dont_get','stuck','check')
     or char_length(coalesce(p_page,'')) > 40 or char_length(coalesce(p_note,'')) > 300 then
    return json_build_object('ok',false,'error','bad_math_input');
  end if;
  -- 너무 많이 보내지 않게: 10분에 5개까지
  select count(*) into recent from tidy_math_questions
   where family_id = fid and created_at > now() - interval '10 minutes';
  if recent >= 5 then return json_build_object('ok',false,'error','math_too_many'); end if;
  insert into tidy_math_questions(family_id, kind, page, note, tried)
  values (fid, p_kind, nullif(trim(coalesce(p_page,'')),''), nullif(trim(coalesce(p_note,'')),''), coalesce(p_tried,false))
  returning id into qid;
  return json_build_object('ok', true, 'question_id', qid, 'state', public._tidy_state(fid, p_today));
end $$;

-- 아이: 질문 닫기. p_how = 'got_it'(이해했어요) 또는 'self'(혼자 풀었어요)
create or replace function public.tidy_math_close(p_callsign text, p_today date, p_id uuid, p_how text)
returns json language plpgsql security definer set search_path = public as $$
declare fid uuid;
begin
  perform public._tidy_check_day(p_today);
  fid := public._tidy_family(p_callsign);
  if p_how not in ('got_it','self') then return json_build_object('ok',false,'error','bad_math_input'); end if;
  update tidy_math_questions
     set status = case when p_how = 'self' then 'self' else 'done' end, closed_at = now()
   where id = p_id and family_id = fid and status in ('open','answered');
  if not found then return json_build_object('ok',false,'error','math_not_found'); end if;
  return public._tidy_state(fid, p_today);
end $$;

-- 부모: 답장 (PIN). p_done 이면 답장과 함께 끝냄. 답장 없이 끝내기도 가능
create or replace function public.tidy_math_reply(
  p_callsign text, p_today date, p_pin text, p_id uuid, p_reply text, p_done boolean)
returns json language plpgsql security definer set search_path = public as $$
declare fid uuid; r text := nullif(trim(coalesce(p_reply,'')),'');
begin
  perform public._tidy_check_day(p_today);
  fid := public._tidy_family(p_callsign);
  if not public._tidy_pin_ok(fid, p_pin) then return json_build_object('ok',false,'error','bad_pin'); end if;
  if char_length(coalesce(r,'')) > 500 then return json_build_object('ok',false,'error','bad_math_input'); end if;
  update tidy_math_questions
     set reply      = coalesce(r, reply),
         replied_at = case when r is not null then now() else replied_at end,
         status     = case when coalesce(p_done,false) then 'done'
                           when r is not null then 'answered' else status end,
         closed_at  = case when coalesce(p_done,false) then now() else closed_at end
   where id = p_id and family_id = fid;
  if not found then return json_build_object('ok',false,'error','math_not_found'); end if;
  return public._tidy_state(fid, p_today);
end $$;

-- 사진 (Edge Function 전용): 경로 만들기 → 올린 뒤 저장 → 부모 목록
create or replace function public.tidy_math_photo_begin(p_callsign text, p_today date, p_id uuid)
returns json language plpgsql security definer set search_path = public as $$
declare fid uuid; u text := replace(gen_random_uuid()::text, '-', ''); base text;
begin
  perform public._tidy_check_day(p_today);
  fid := public._tidy_family(p_callsign);
  if not exists (select 1 from tidy_math_questions
                  where id = p_id and family_id = fid and path is null
                    and created_at > now() - interval '15 minutes') then
    return json_build_object('ok',false,'error','math_not_found');
  end if;
  base := fid::text || '/math/' || p_id::text || '-' || u;
  return json_build_object('ok',true,'path',base||'.jpg','thumb_path',base||'_t.jpg');
end $$;

create or replace function public.tidy_math_photo_commit(
  p_callsign text, p_today date, p_id uuid, p_path text, p_thumb_path text)
returns json language plpgsql security definer set search_path = public as $$
declare fid uuid; prefix text;
begin
  perform public._tidy_check_day(p_today);
  fid := public._tidy_family(p_callsign);
  prefix := fid::text || '/math/' || p_id::text || '-';
  if left(p_path, char_length(prefix)) <> prefix or left(p_thumb_path, char_length(prefix)) <> prefix then
    return json_build_object('ok',false,'error','bad_path');
  end if;
  update tidy_math_questions set path = p_path, thumb_path = p_thumb_path
   where id = p_id and family_id = fid and path is null;
  if not found then return json_build_object('ok',false,'error','math_not_found'); end if;
  return json_build_object('ok', true, 'state', public._tidy_state(fid, p_today));
end $$;

create or replace function public.tidy_math_photo_list(p_callsign text, p_today date, p_pin text)
returns json language plpgsql security definer set search_path = public as $$
declare fid uuid;
begin
  perform public._tidy_check_day(p_today);
  fid := public._tidy_family(p_callsign);
  if not public._tidy_pin_ok(fid, p_pin) then return json_build_object('ok',false,'error','bad_pin'); end if;
  return json_build_object('ok', true,
    'photos', (select coalesce(json_agg(json_build_object('id',id,'path',path,'thumb_path',thumb_path)),'[]'::json)
                 from (select id, path, thumb_path from tidy_math_questions
                        where family_id = fid and path is not null
                          and created_at > now() - interval '30 days'
                        order by created_at desc limit 30) x));
end $$;

grant execute on function
  public.tidy_math_ask(text,date,text,text,text,boolean),
  public.tidy_math_close(text,date,uuid,text),
  public.tidy_math_reply(text,date,text,uuid,text,boolean)
  to anon, authenticated;
revoke execute on function
  public.tidy_math_photo_begin(text,date,uuid),
  public.tidy_math_photo_commit(text,date,uuid,text,text),
  public.tidy_math_photo_list(text,date,text)
  from public, anon, authenticated;
grant execute on function
  public.tidy_math_photo_begin(text,date,uuid),
  public.tidy_math_photo_commit(text,date,uuid,text,text),
  public.tidy_math_photo_list(text,date,text)
  to service_role;

-- =====================================================================
-- 1) 12월 18일 다시 시작: 방 정리 퀘스트 6개 (화면 왼쪽 위가 1번)
--    금: 침대, 훅 구석 / 토: 창틀, 서랍장 위 / 일: 책상, 공책 칸
-- =====================================================================
insert into public.tidy_custom_quests (family_id, name, name_ko, steps, steps_ko, stars)
select f.id, q.name, q.name_ko, '', '', q.stars
from public.tidy_families f
cross join (values
  ('Cozy Bed',        '포근한 침대',    5),
  ('Hook Corner',     '훅 구석',        5),
  ('Window Sill',     '창틀',           5),
  ('Dresser Top',     '서랍장 위',     10),
  ('Homework Desk',   '숙제 책상',     10),
  ('Notebook Shelf',  '공책 칸',        5)
) as q(name, name_ko, stars)
where f.callsign = 'tidypop'
  and not exists (
    select 1 from public.tidy_custom_quests c
     where c.family_id = f.id and c.active and c.done_at is null and c.name = q.name);

update public.tidy_custom_quests c
   set name_ko    = v.name_ko,
       steps      = v.steps,
       steps_ko   = v.steps_ko,
       created_at = timestamptz '2025-12-31 00:00:00+00' + (v.ord || ' minutes')::interval
  from public.tidy_families f,
  (values
  (1, 'Cozy Bed', '포근한 침대',
'Make your bed flat and cozy. (Friday)
1. Pink earmuffs: hang them on a hook.
2. Shake the yellow comforter and lay it flat. Pillow at the top.
3. Fold the fluffy white blanket and put it at the foot of the bed.
4. The long white pillow goes along the wall.
5. Only 3 or 4 plushies on the bed. The rest go to the plushie basket.
6. Crocs: side by side next to the bed.
7. Done when the comforter is flat and the floor by the bed is empty!',
'침대를 평평하고 포근하게 만들자. (금요일)
1. 분홍 귀마개: 훅에 걸어.
2. 노란 이불을 털어서 평평하게 펴. 베개는 위쪽에.
3. 하얀 털 담요는 개서 침대 발치에.
4. 긴 하얀 베개는 벽 쪽에 길게.
5. 침대 위 인형은 3~4개만. 나머지는 인형 바구니로.
6. 크록스는 침대 옆에 나란히.
7. 이불이 평평하고 침대 옆 바닥이 비면 성공!'),

  (2, 'Hook Corner', '훅 구석',
'Hang it up, do not drop it! (Friday)
1. Gray hoodie: hang it on a hook by the hood. Dirty? Laundry hamper.
2. MoMA bag: take everything out and put each thing where it lives.
3. Keep only empty bags you really use on the hook.
4. Pink slippers: side by side next to the bed.
5. Nothing on the floor in the corner.
6. Done when the hooks hold things and the floor is empty!',
'떨어뜨리지 말고 걸자! (금요일)
1. 회색 후드티: 모자 부분을 훅에 걸어. 빨 옷이면 빨래통.
2. MoMA 쇼핑백: 안에 든 걸 다 꺼내서 제자리로.
3. 훅에는 진짜 쓰는 빈 가방만 걸어 둬.
4. 분홍 슬리퍼는 침대 옆에 나란히.
5. 구석 바닥에는 아무것도 없게.
6. 훅에 잘 걸려 있고 바닥이 비면 성공!'),

  (3, 'Window Sill', '창틀',
'Only a few things live on the window sill. (Saturday)
1. Stay: the two remotes and the dalmatian doll.
2. Plate with pink clips and bits: Craft Basket.
3. Rhinestone stickers: Craft Basket.
4. Plastic bags and the red paper bag: recycling or trash.
5. Green ball and the keycap toy: toy bin.
6. Card game tin: bookshelf bottom.
7. The mesh bag: ask Dad where it goes.
8. Done when only the remotes and the dalmatian are left!',
'창틀에는 몇 개만 남기자. (토요일)
1. 남기는 것: 리모컨 2개, 달마시안 인형.
2. 분홍 클립이랑 부스러기 담긴 접시: 만들기 바구니.
3. 큐빅 스티커: 만들기 바구니.
4. 비닐봉지랑 빨간 종이봉투: 재활용이나 쓰레기통.
5. 초록 공이랑 키캡 장난감: 장난감 통.
6. 카드 게임 통: 책장 맨 아래 칸.
7. 망사 주머니: 아빠한테 어디 둘지 물어봐.
8. 리모컨이랑 달마시안만 남으면 성공!'),

  (4, 'Dresser Top', '서랍장 위',
'Only daily things on top of the dresser. (Saturday)
1. Socks: laundry hamper or the sock drawer.
2. New lip balms in boxes: keep one out, the rest go in the top drawer.
3. Keychains and tiny food charms: into the little tray.
4. Green ribbon, scrunchie, hair ties: hair basket.
5. Panda: plushie basket.
6. Lotions: one neat row at the back.
7. Stays on top: mirror, jewelry stand, brush cup, clock, tray, lotions.
8. Done when you can see the dresser top around everything!',
'서랍장 위에는 매일 쓰는 것만. (토요일)
1. 양말: 빨래통이나 양말 서랍.
2. 상자째 있는 새 립밤: 하나만 꺼내 두고 나머지는 맨 위 서랍.
3. 키링이랑 작은 음식 장식: 작은 쟁반에 모아.
4. 초록 리본, 곱창밴드, 머리끈: 머리 바구니.
5. 판다 인형: 인형 바구니.
6. 로션: 뒤쪽에 한 줄로.
7. 위에 남는 것: 거울, 액세서리 걸이, 빗 통, 시계, 쟁반, 로션.
8. 물건 사이로 서랍장 바닥이 보이면 성공!'),

  (5, 'Homework Desk', '숙제 책상',
'Make room for math homework! (Sunday)
1. Food first: drink can to recycling, pomegranate bowl and candy canes to the kitchen.
2. Purple sock: laundry hamper.
3. Drawings and comics: art box. They are great, keep them flat!
4. School papers and notes: school box.
5. Pens, scissors, nail file: pencil cup or desk drawer.
6. Books: stand them up on the bookshelf.
7. Small toys and charms: toy bin or Daily Basket.
8. Done when the middle of the desk is empty for homework!',
'수학 숙제할 자리를 만들자! (일요일)
1. 음식 먼저: 음료 캔은 재활용, 석류 그릇이랑 캔디케인은 부엌.
2. 보라색 양말: 빨래통.
3. 그림이랑 만화: 작품 상자. 멋진 작품이니 구기지 말고!
4. 학교 종이랑 메모: 학교 상자.
5. 펜, 가위, 손톱 줄: 연필꽂이나 책상 서랍.
6. 책: 책장에 세워서 꽂아.
7. 작은 장난감이랑 장식: 장난감 통이나 매일 바구니.
8. 책상 가운데가 비어서 숙제할 수 있으면 성공!'),

  (6, 'Notebook Shelf', '공책 칸',
'Stand up the notebooks on the bookshelf. (Sunday)
1. Take everything out of the top right box of the green bookshelf.
2. Fluffy pencil cases: desk drawer.
3. Notebooks and folders: stand them up straight.
4. Loose papers: school box or recycling.
5. Done when every notebook stands up!',
'초록 책장의 공책을 세우자. (일요일)
1. 초록 책장 오른쪽 맨 위 칸을 전부 꺼내.
2. 털 필통: 책상 서랍.
3. 공책이랑 파일: 똑바로 세워서 꽂아.
4. 굴러다니는 종이: 학교 상자나 재활용.
5. 공책이 전부 서 있으면 성공!')
  ) as v(ord, name, name_ko, steps, steps_ko)
 where f.id = c.family_id
   and f.callsign = 'tidypop'
   and c.active
   and c.done_at is null
   and c.name = v.name;

-- 확인용
select c.name_ko as quest, c.stars,
       (select 'ok' where exists (select 1 from pg_proc where proname = 'tidy_math_ask')) as math
from public.tidy_custom_quests c
join public.tidy_families f on f.id = c.family_id
where f.callsign = 'tidypop' and c.active and c.done_at is null
order by c.created_at
limit 6;
