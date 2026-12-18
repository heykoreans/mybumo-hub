-- =====================================================================
-- TIDY POP: 퀘스트 완료는 아빠 확인 후 별 받기 (콜사인: tidypop)
-- Supabase SQL Editor 에 전체 붙여넣고 Run 한 번이면 끝.
-- 마지막 결과에 확인 기다리는 퀘스트 목록(예: 훅 구석 | 5)이 나오면 성공.
--
-- 바뀌는 점
--  * 아이가 "다 했어요"를 누르면 바로 별을 받지 않고 "아빠 확인 기다리는 중"이 됨
--  * 아빠가 부모 설정에서 확인(또는 그 자리에서 PIN)하면 그때 별 지급
--  * "아직이야"를 누르면 한마디와 함께 다시 하기로 돌아감
--  * 오늘(12월 18일) 이후 아이가 혼자 끝낸 퀘스트(예: 훅 구석)는 별을 되돌리고 확인 기다리는 중으로 바꿈
--    아빠가 확인하면 별이 다시 들어감
-- 기존 기록은 그대로입니다. 두 번 실행해도 괜찮습니다.
-- =====================================================================

alter table public.tidy_custom_quests add column if not exists pending_at  timestamptz;
alter table public.tidy_custom_quests add column if not exists reject_note text check (reject_note is null or char_length(reject_note) <= 200);
alter table public.tidy_custom_quests add column if not exists rejected_at timestamptz;

-- 오늘 이후 혼자 끝낸 퀘스트를 "확인 기다리는 중"으로 (별은 되돌림, 아빠가 확인하면 다시 지급)
with moved as (
  update public.tidy_custom_quests c
     set pending_at = c.done_at, done_at = null
    from public.tidy_families f
   where f.id = c.family_id and f.callsign = 'tidypop'
     and c.active and c.done_at is not null
     and c.done_at >= timestamptz '2026-12-18 05:00:00+00'
  returning c.family_id, c.name, c.stars
)
insert into public.tidy_ledger(family_id, delta, reason, kind)
select family_id, -stars, name || ' undone', 'cquest' from moved;

-- 상태 함수: custom_quests 에 pending, pending_at, reject_note / cquest_pending(확인 기다리는 수) 추가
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
                        'stars',stars,'done',done_at is not null,'done_at',done_at,
                        'pending',pending_at is not null,'pending_at',pending_at,'reject_note',reject_note) order by created_at),'[]'::json)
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
    'math_open', (select count(*) from tidy_math_questions where family_id = p_fid and status = 'open'),
    'times_grid', (select coalesce(json_agg(json_build_object('a',g.a,'b',g.b,'s',g.s) order by g.a, g.b),'[]'::json)
                 from public._tidy_times_grid(p_fid) g),
    'times_tables_done', (select coalesce(json_agg(a order by a),'[]'::json)
                 from tidy_times_table_awards where family_id = p_fid),
    'times_practice_bonus', coalesce((select practice_bonus from tidy_days where family_id = p_fid and day = p_day), false),
    'cquest_pending', (select count(*) from tidy_custom_quests where family_id = p_fid and active and done_at is null and pending_at is not null)
  )
$$;

-- 아이: "다 했어요" = 확인 요청, 한 번 더 누르면 요청 취소 (별은 아빠가 확인할 때)
create or replace function public.tidy_cquest_toggle(p_callsign text, p_today date, p_id uuid)
returns json language plpgsql security definer set search_path = public as $$
declare fid uuid; q tidy_custom_quests%rowtype;
begin
  perform public._tidy_check_day(p_today);
  fid := public._tidy_family(p_callsign);
  select * into q from tidy_custom_quests where id = p_id and family_id = fid and active for update;
  if not found then return json_build_object('ok',false,'error','quest_not_found'); end if;
  if q.done_at is not null then return json_build_object('ok',false,'error','quest_checked'); end if;
  if q.pending_at is null then
    update tidy_custom_quests set pending_at = now(), reject_note = null where id = q.id;
  else
    update tidy_custom_quests set pending_at = null where id = q.id;
  end if;
  return public._tidy_state(fid, p_today);
end $$;

-- 부모: 확인 → 별 지급 (PIN)
create or replace function public.tidy_cquest_approve(p_callsign text, p_today date, p_pin text, p_id uuid)
returns json language plpgsql security definer set search_path = public as $$
declare fid uuid; q tidy_custom_quests%rowtype;
begin
  perform public._tidy_check_day(p_today);
  fid := public._tidy_family(p_callsign);
  if not public._tidy_pin_ok(fid, p_pin) then return json_build_object('ok',false,'error','bad_pin'); end if;
  select * into q from tidy_custom_quests where id = p_id and family_id = fid and active for update;
  if not found then return json_build_object('ok',false,'error','quest_not_found'); end if;
  if q.done_at is null then
    update tidy_custom_quests set done_at = now(), pending_at = null, reject_note = null where id = q.id;
    insert into tidy_ledger(family_id, delta, reason, kind) values (fid, q.stars, 'Quest: '||q.name, 'cquest');
  end if;
  return public._tidy_state(fid, p_today);
end $$;

-- 부모: 아직이야 (PIN). 한마디 남기면 아이 카드에 보임
create or replace function public.tidy_cquest_reject(p_callsign text, p_today date, p_pin text, p_id uuid, p_note text)
returns json language plpgsql security definer set search_path = public as $$
declare fid uuid; n text := nullif(trim(coalesce(p_note,'')),'');
begin
  perform public._tidy_check_day(p_today);
  fid := public._tidy_family(p_callsign);
  if not public._tidy_pin_ok(fid, p_pin) then return json_build_object('ok',false,'error','bad_pin'); end if;
  if char_length(coalesce(n,'')) > 200 then return json_build_object('ok',false,'error','bad_quest_input'); end if;
  update tidy_custom_quests set pending_at = null, reject_note = n, rejected_at = now()
   where id = p_id and family_id = fid and active and done_at is null;
  if not found then return json_build_object('ok',false,'error','quest_not_found'); end if;
  return public._tidy_state(fid, p_today);
end $$;

grant execute on function
  public.tidy_cquest_toggle(text,date,uuid),
  public.tidy_cquest_approve(text,date,text,uuid),
  public.tidy_cquest_reject(text,date,text,uuid,text)
  to anon, authenticated;

-- 확인용: 확인 기다리는 퀘스트
select c.name_ko as waiting_quest, c.stars
from public.tidy_custom_quests c
join public.tidy_families f on f.id = c.family_id
where f.callsign = 'tidypop' and c.active and c.done_at is null and c.pending_at is not null
union all
select 'ok (기다리는 퀘스트 없음)', 0
where not exists (select 1 from public.tidy_custom_quests c join public.tidy_families f on f.id = c.family_id
                   where f.callsign = 'tidypop' and c.active and c.done_at is null and c.pending_at is not null);
