-- PAGE POP 표 (Supabase > SQL Editor 에 전부 붙여넣고 Run). 여러 번 실행해도 안전합니다.
-- 아이가 만든 페이지를 보관하고, 하루에 몇 번 만들었는지 셉니다.
-- 정책(policy)을 만들지 않으므로 화면(anon 키)에서는 이 표를 직접 읽거나 쓸 수 없습니다.
-- 읽기·쓰기는 page-pop Edge Function(서버 키)만 합니다.

create table if not exists public.page_pop_pages (
  id text primary key,                 -- 링크에 쓰는 무작위 이름 (예: sunny-otter-482)
  html text not null,                  -- 페이지 내용 (서버가 개인정보를 한 번 더 거른 뒤)
  title text not null default '',
  del_hash text not null,              -- 지우기 열쇠의 해시 (열쇠 자체는 만든 기기에만 있음)
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.page_pop_pages enable row level security;

create table if not exists public.page_pop_usage (
  day date primary key,
  makes int not null default 0,        -- 만들기 + 고치기 횟수 (AI 비용이 드는 일)
  saves int not null default 0         -- 저장 횟수
);
alter table public.page_pop_usage enable row level security;

-- 만드는 중인 페이지 (함수가 뒤에서 Claude 답을 받아 적고, 화면이 2초마다 물어본다). 하루 지나면 함수가 지운다.
create table if not exists public.page_pop_jobs (
  id uuid primary key default gen_random_uuid(),
  status text not null default 'running',   -- running / done / error
  chars int not null default 0,              -- 지금까지 쓴 글자 수 (진행 막대용)
  thinking boolean not null default true,
  html text,
  error text,
  scrubbed boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.page_pop_jobs enable row level security;

create or replace function public.page_pop_bump(p_kind text, p_cap int)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  d date := (now() at time zone 'America/New_York')::date;
  v int;
begin
  insert into page_pop_usage(day) values (d) on conflict (day) do nothing;
  if p_kind = 'save' then
    update page_pop_usage set saves = saves + 1
      where day = d and saves < p_cap returning saves into v;
  else
    update page_pop_usage set makes = makes + 1
      where day = d and makes < p_cap returning makes into v;
  end if;
  return v is not null;
end $$;

revoke all on function public.page_pop_bump(text, int) from public, anon, authenticated;
grant execute on function public.page_pop_bump(text, int) to service_role;
