-- STORY POP: 하루 사용량 한도(비용 안전장치)용 표와 함수
-- Supabase 대시보드 > SQL Editor 에 전부 붙여넣고 Run. 여러 번 실행해도 안전합니다.

create table if not exists public.story_pop_usage (
  day date primary key,
  books int not null default 0,
  images int not null default 0
);
alter table public.story_pop_usage enable row level security;
-- 정책을 만들지 않으므로 화면(anon 키)에서는 이 표를 읽거나 쓸 수 없습니다.

create or replace function public.story_pop_bump(p_kind text, p_cap int)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  d date := (now() at time zone 'America/New_York')::date;
  v int;
begin
  insert into story_pop_usage(day) values (d) on conflict (day) do nothing;
  if p_kind = 'image' then
    update story_pop_usage set images = images + 1
      where day = d and images < p_cap returning images into v;
  else
    update story_pop_usage set books = books + 1
      where day = d and books < p_cap returning books into v;
  end if;
  return v is not null;
end $$;

revoke all on function public.story_pop_bump(text, int) from public, anon, authenticated;
grant execute on function public.story_pop_bump(text, int) to service_role;
