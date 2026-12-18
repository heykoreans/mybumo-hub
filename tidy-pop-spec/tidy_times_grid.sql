-- =====================================================================
-- TIDY POP: 구구단 완성판 업데이트 (콜사인: tidypop)
-- Supabase SQL Editor 에 전체 붙여넣고 Run 한 번이면 끝.
-- 마지막 결과에 ok | 외운 칸 수 | 연습 기록 수 가 나오면 성공.
--
-- 들어 있는 것
--  1) 구구단 완성판: 2~9단 64칸. 5초 안에 3번 연속 맞힌 칸은 "외움". 한 단을 다 외우면 +5 (단마다 한 번)
--  2) 틀린 문제부터 연습: 연습 문제는 안 외운 칸, 최근에 틀린 칸이 더 자주 나옴
--  3) 하루 연습 목표: 연습 3판 하면 +1 (하루 한 번)
--  4) 시간 단계: 처음 보는 칸 8초, 익히는 중 5초, 외운 칸 3초 (진짜 도전은 그대로 5초)
--  * 지금까지 푼 기록으로 완성판을 미리 채움
-- 기존 기록은 그대로입니다. 두 번 실행해도 괜찮습니다.
-- =====================================================================

create table if not exists public.tidy_times_facts (
  id         bigserial primary key,
  family_id  uuid not null references public.tidy_families(id) on delete cascade,
  run_id     uuid references public.tidy_times_runs(id) on delete cascade,
  idx        int,
  a          int not null check (a between 2 and 9),
  b          int not null check (b between 2 and 9),
  correct    boolean not null,
  ms         int,
  created_at timestamptz not null default now(),
  unique (run_id, idx)
);
create index if not exists tidy_times_facts_cell_idx on public.tidy_times_facts(family_id, a, b, id desc);

create table if not exists public.tidy_times_table_awards (
  family_id  uuid not null references public.tidy_families(id) on delete cascade,
  a          int not null check (a between 2 and 9),
  awarded_at timestamptz not null default now(),
  primary key (family_id, a)
);

alter table public.tidy_times_runs add column if not exists ms int[];
alter table public.tidy_days add column if not exists practice_bonus boolean not null default false;

alter table public.tidy_times_facts enable row level security;
alter table public.tidy_times_table_awards enable row level security;
revoke all on public.tidy_times_facts, public.tidy_times_table_awards from anon, authenticated;

-- 지금까지 푼 기록 옮기기 (이미 옮긴 건 건너뜀). 시간 기록이 없던 예전 문제는 5초 안에 맞힌 걸로 봄
insert into public.tidy_times_facts(family_id, run_id, idx, a, b, correct, ms, created_at)
select r.family_id, r.id, (q.ord - 1)::int, (q.v->>'a')::int, (q.v->>'b')::int,
       coalesce(r.answers[q.ord] = (q.v->>'a')::int * (q.v->>'b')::int, false)
         and (r.finished_at - r.started_at) <= interval '60 seconds',
       null, r.finished_at + (q.ord || ' milliseconds')::interval
from public.tidy_times_runs r
cross join lateral jsonb_array_elements(r.questions) with ordinality as q(v, ord)
where r.finished_at is not null
  and (q.v->>'a')::int between 2 and 9 and (q.v->>'b')::int between 2 and 9
on conflict (run_id, idx) do nothing;

-- ---------------------------------------------------------------------
-- 완성판 계산: 칸마다 최근 3번
--   mastered(외움): 최근 3번 모두 5초 안에 정답
--   learning(익히는 중): 최근 3번 중 한 번이라도 정답
--   new(처음): 그 외
-- ---------------------------------------------------------------------
create or replace function public._tidy_times_grid(p_fid uuid)
returns table(a int, b int, s text, last_ok boolean)
language sql stable security definer set search_path = public as $$
  with cells as (select x as a, y as b from generate_series(2,9) x, generate_series(2,9) y),
  recent as (
    select f.a, f.b, f.correct, (f.correct and (f.ms is null or f.ms <= 5000)) as fast,
           row_number() over (partition by f.a, f.b order by f.id desc) as rn
      from tidy_times_facts f where f.family_id = p_fid)
  select c.a, c.b,
         case when count(r.a) = 3 and bool_and(r.fast) then 'mastered'
              when bool_or(r.correct) then 'learning'
              else 'new' end,
         bool_or(r.correct) filter (where r.rn = 1)
    from cells c
    left join recent r on r.a = c.a and r.b = c.b and r.rn <= 3
   group by c.a, c.b
$$;

-- ---------------------------------------------------------------------
-- 상태 함수: times_grid(64칸), times_tables_done(+5 받은 단), times_practice_bonus(오늘 연습 목표) 추가
-- 나머지는 기존과 동일 (수학 질문 포함)
-- ---------------------------------------------------------------------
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
    'math_open', (select count(*) from tidy_math_questions where family_id = p_fid and status = 'open'),
    'times_grid', (select coalesce(json_agg(json_build_object('a',g.a,'b',g.b,'s',g.s) order by g.a, g.b),'[]'::json)
                 from public._tidy_times_grid(p_fid) g),
    'times_tables_done', (select coalesce(json_agg(a order by a),'[]'::json)
                 from tidy_times_table_awards where family_id = p_fid),
    'times_practice_bonus', coalesce((select practice_bonus from tidy_days where family_id = p_fid and day = p_day), false)
  )
$$;

-- ---------------------------------------------------------------------
-- 시작: 연습은 안 외운 칸, 최근 틀린 칸 위주로 뽑고 칸마다 시간(8초/5초/3초)을 줌
--       진짜 도전은 그대로 2~9단 랜덤, 5초
-- ---------------------------------------------------------------------
create or replace function public.tidy_times_start(p_callsign text, p_today date, p_mode text, p_tables int[])
returns json language plpgsql security definer set search_path = public as $$
declare fid uuid; q jsonb; is_official boolean; rid uuid; tbl int[];
begin
  perform public._tidy_check_day(p_today);
  fid := public._tidy_family(p_callsign);
  if p_mode not in ('practice','challenge') then
    return json_build_object('ok',false,'error','bad_mode');
  end if;

  is_official := (p_mode = 'challenge');
  if is_official and exists (select 1 from tidy_times_runs where family_id = fid and day = p_today and official) then
    return json_build_object('ok',false,'error','challenge_done');
  end if;

  select coalesce(array_agg(distinct t order by t), array[2,3,4,5,6,7,8,9]) into tbl
    from unnest(coalesce(p_tables, '{}'::int[])) t where t between 2 and 9;
  if is_official or cardinality(tbl) = 0 then tbl := array[2,3,4,5,6,7,8,9]; end if;

  if is_official then
    select jsonb_agg(jsonb_build_object('a', a, 'b', b, 'limit_ms', 5000)) into q
      from (select a, b from unnest(tbl) a, generate_series(2,9) b order by random() limit 5) x;
  else
    select jsonb_agg(jsonb_build_object('a', x.a, 'b', x.b, 'limit_ms', x.lim) order by x.k) into q
      from (select g.a, g.b,
                   case g.s when 'mastered' then 3000 when 'learning' then 5000 else 8000 end as lim,
                   -ln(greatest(random(), 1e-9)) /
                     (case when g.last_ok = false then 6 when g.s = 'new' then 4 when g.s = 'learning' then 3 else 1 end) as k
              from public._tidy_times_grid(fid) g
             where g.a = any(tbl)
             order by k limit 5) x;
  end if;

  insert into tidy_times_runs(family_id, day, official, questions)
  values (fid, p_today, is_official, q) returning id into rid;
  return json_build_object('ok', true, 'run_id', rid, 'official', is_official, 'questions', q);
end $$;

-- ---------------------------------------------------------------------
-- 제출 (새 버전): 칸마다 걸린 시간(p_ms)도 받음. 완성판 기록, 단 완성 +5, 연습 3판 +1
-- ---------------------------------------------------------------------
create or replace function public.tidy_times_submit(p_callsign text, p_today date, p_run uuid, p_answers int[], p_ms int[])
returns json language plpgsql security definer set search_path = public as $$
declare fid uuid; r tidy_times_runs%rowtype; i int; n_ok int := 0; s int := 0; late boolean; ok boolean;
        results jsonb := '[]'::jsonb; qa int; qb int; ans int; msv int;
        before_m text[]; after_m text[]; new_m jsonb; tbl int; awarded int[] := '{}'; d tidy_days%rowtype;
        pcount int; pbonus boolean := false;
begin
  perform public._tidy_check_day(p_today);
  fid := public._tidy_family(p_callsign);
  select * into r from tidy_times_runs where id = p_run and family_id = fid for update;
  if not found then return json_build_object('ok',false,'error','run_not_found'); end if;
  if r.finished_at is not null then return json_build_object('ok',false,'error','already_finished'); end if;

  select coalesce(array_agg(g.a||'x'||g.b), '{}') into before_m from public._tidy_times_grid(fid) g where g.s = 'mastered';

  late := now() - r.started_at > interval '60 seconds';
  for i in 0..4 loop
    qa := (r.questions->i->>'a')::int;
    qb := (r.questions->i->>'b')::int;
    ans := case when p_answers is not null and array_length(p_answers,1) >= i+1 then p_answers[i+1] end;
    msv := case when p_ms is not null and array_length(p_ms,1) >= i+1 then greatest(0, least(p_ms[i+1], 60000)) end;
    ok := (not late and ans is not null and ans = qa*qb);
    if ok then n_ok := n_ok + 1; end if;
    results := results || jsonb_build_object('a',qa,'b',qb,'answer',ans,'correct_answer',qa*qb,'ok',ok);
    if qa between 2 and 9 and qb between 2 and 9 then
      insert into tidy_times_facts(family_id, run_id, idx, a, b, correct, ms)
      values (fid, r.id, i, qa, qb, ok, msv) on conflict (run_id, idx) do nothing;
    end if;
  end loop;

  s := case when n_ok = 5 then 2 when n_ok = 4 then 1 else 0 end;
  if not r.official then s := 0; end if;

  update tidy_times_runs
     set answers = p_answers, ms = p_ms, correct = n_ok, stars = s, finished_at = now()
   where id = r.id;

  if s > 0 then
    insert into tidy_ledger(family_id, delta, reason, kind)
    values (fid, s, '구구단 도전 '||n_ok||'/5', 'times');
  end if;

  -- 새로 외운 칸
  select coalesce(array_agg(g.a||'x'||g.b), '{}') into after_m from public._tidy_times_grid(fid) g where g.s = 'mastered';
  select coalesce(jsonb_agg(x), '[]'::jsonb) into new_m from unnest(after_m) x where not (x = any(before_m));

  -- 한 단을 다 외우면 +5 (단마다 한 번)
  for tbl in select g.a from public._tidy_times_grid(fid) g group by g.a having bool_and(g.s = 'mastered') order by g.a loop
    insert into tidy_times_table_awards(family_id, a) values (fid, tbl) on conflict do nothing;
    if found then
      awarded := awarded || tbl;
      insert into tidy_ledger(family_id, delta, reason, kind) values (fid, 5, '구구단 '||tbl||'단 완성', 'times_table');
    end if;
  end loop;

  -- 하루 연습 목표: 제시간에 끝낸 연습 3판이면 +1 (하루 한 번)
  if not r.official and not late then
    insert into tidy_days(family_id, day) values (fid, p_today) on conflict do nothing;
    select * into d from tidy_days where family_id = fid and day = p_today for update;
    select count(*) into pcount from tidy_times_runs
     where family_id = fid and day = p_today and not official and finished_at is not null
       and finished_at - started_at <= interval '60 seconds';
    if pcount >= 3 and not d.practice_bonus then
      update tidy_days set practice_bonus = true where family_id = fid and day = p_today;
      insert into tidy_ledger(family_id, delta, reason, kind) values (fid, 1, '구구단 연습 3판', 'times_practice');
      pbonus := true;
    end if;
  end if;

  return json_build_object('ok', true, 'official', r.official, 'late', late,
    'correct', n_ok, 'stars', s, 'results', results,
    'new_mastered', new_m, 'tables_done', to_json(awarded), 'practice_bonus', pbonus,
    'state', public._tidy_state(fid, p_today));
end $$;

-- 예전 제출(시간 없이)도 새 방식으로 기록
create or replace function public.tidy_times_submit(p_callsign text, p_today date, p_run uuid, p_answers int[])
returns json language sql security definer set search_path = public as $$
  select public.tidy_times_submit(p_callsign, p_today, p_run, p_answers, null::int[])
$$;

grant execute on function
  public.tidy_times_start(text,date,text,int[]),
  public.tidy_times_submit(text,date,uuid,int[],int[]),
  public.tidy_times_submit(text,date,uuid,int[])
  to anon, authenticated;
revoke execute on function public._tidy_times_grid(uuid) from public, anon, authenticated;

-- 확인용
select 'ok' as result,
       (select count(*) from public._tidy_times_grid((select id from public.tidy_families where callsign = 'tidypop')) g
         where g.s = 'mastered') as mastered_cells,
       (select count(*) from public.tidy_times_facts f join public.tidy_families fa on fa.id = f.family_id
         where fa.callsign = 'tidypop') as practice_records;
