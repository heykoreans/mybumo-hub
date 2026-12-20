-- =====================================================================
-- TIDY POP: DIGIT POP 공부 별 (콜사인: tidypop)
-- Supabase SQL Editor 에 전체 붙여넣고 Run 한 번이면 끝.
-- 마지막 결과에 ok | DIGIT POP 별 이 나오면 성공.
--
-- 규칙
--  * DIGIT POP 에서 3단계 이상(또는 섞어서 풀기) 한 판(5문제)을 끝내면 TIDY POP 별 +1
--  * 하루 5개까지 (5판, 약 20분)
--  * 1분 안에 연달아 끝낸 판은 별을 주지 않음
-- 기존 기록은 그대로입니다. 두 번 실행해도 괜찮습니다.
-- =====================================================================

alter table public.tidy_days add column if not exists digit_rounds  int not null default 0;
alter table public.tidy_days add column if not exists digit_last_at timestamptz;

create or replace function public.tidy_digit_round(p_callsign text, p_today date, p_level int)
returns json language plpgsql security definer set search_path = public as $$
declare fid uuid; d tidy_days%rowtype; cap int := 5; gave boolean := false; why text := null;
begin
  perform public._tidy_check_day(p_today);
  fid := public._tidy_family(p_callsign);
  insert into tidy_days(family_id, day) values (fid, p_today) on conflict do nothing;
  select * into d from tidy_days where family_id = fid and day = p_today for update;
  if coalesce(p_level, 0) < 3 then why := 'low_level';
  elsif d.digit_rounds >= cap then why := 'cap';
  elsif d.digit_last_at is not null and now() - d.digit_last_at < interval '60 seconds' then why := 'too_fast';
  else
    update tidy_days set digit_rounds = digit_rounds + 1, digit_last_at = now()
     where family_id = fid and day = p_today;
    insert into tidy_ledger(family_id, delta, reason, kind) values (fid, 1, 'DIGIT POP 한 판', 'digit');
    gave := true;
    d.digit_rounds := d.digit_rounds + 1;
  end if;
  return json_build_object('ok', true, 'awarded', gave, 'why', why, 'today', d.digit_rounds, 'cap', cap,
    'stars', (select coalesce(sum(delta),0) from tidy_ledger where family_id = fid));
end $$;

grant execute on function public.tidy_digit_round(text,date,int) to anon, authenticated;

-- 확인용
select 'ok' as result, 'DIGIT POP 별' as feature
where exists (select 1 from pg_proc where proname = 'tidy_digit_round');
