-- Éjjeli Járat – Beérkezett: hibák és ötletek egy helyen (játék + Discord + e-mail) az Irányítópulton
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run. Többször is lefuttatható.
-- Előfeltétel: az admin_dash.sql (admin_users tábla) és a feedback tábla már létezik.
-- A játékosok adataihoz nem nyúl; a feedback táblát csak két új oszloppal bővíti (állapot, megjegyzés).

-- 1) A játékon belüli visszajelzések: állapot + saját megjegyzés
alter table public.feedback add column if not exists allapot text;
alter table public.feedback add column if not exists megj text;

-- 2) Discordról és e-mailből érkező tételek (ezeket a "beerkezett" Edge Function írja, service role kulccsal)
create table if not exists public.inbox (
  id         bigserial primary key,
  src        text not null check (src in ('discord', 'email')),
  ext_id     text not null,                 -- Discord-üzenet azonosító / Gmail-üzenet azonosító
  created_at timestamptz not null default now(),
  author     text,
  kind       text,                          -- hiba / otlet / egyeb
  title      text,                          -- e-mail tárgya, Discord-csatorna neve
  body       text,
  link       text,                          -- Discord-üzenet linkje
  meta       jsonb not null default '{}'::jsonb,
  allapot    text not null default 'uj' check (allapot in ('uj', 'folyamatban', 'kesz')),
  megj       text,
  unique (src, ext_id)
);
alter table public.inbox enable row level security;   -- nincs szabály: az API-ból csak az alábbi admin-függvényeken át látszik
create index if not exists inbox_created_idx on public.inbox (created_at desc);

-- 3) Lista az Irányítópultnak (csak admin)
create or replace function public.ej_inbox_list(p_limit int default 300) returns jsonb
language plpgsql security definer set search_path = public as $$
declare res jsonb;
begin
  if not exists (select 1 from public.admin_users where user_id = auth.uid()) then
    raise exception 'nincs jogosultság';
  end if;
  select coalesce(jsonb_agg(x order by x.at desc), '[]'::jsonb) into res from (
    (select 'jatek' as src, f.id, f.created_at as at, f.char_name as author, f.char_level as level,
            f.kind, null::text as title, f.body, null::text as link, f.device, f.build,
            coalesce(f.allapot, case when f.done then 'kesz' else 'uj' end) as allapot, f.megj
       from public.feedback f order by f.created_at desc limit greatest(1, least(p_limit, 1000)))
    union all
    (select i.src, i.id, i.created_at, i.author, null::int, i.kind, i.title, i.body, i.link, null, null, i.allapot, i.megj
       from public.inbox i order by i.created_at desc limit greatest(1, least(p_limit, 1000)))
  ) x;
  return res;
end $$;

-- 4) Állapot / megjegyzés mentése (csak admin)
create or replace function public.ej_inbox_set(p_src text, p_id bigint, p_allapot text, p_megj text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.admin_users where user_id = auth.uid()) then
    raise exception 'nincs jogosultság';
  end if;
  if p_allapot not in ('uj', 'folyamatban', 'kesz') then raise exception 'rossz állapot'; end if;
  if p_src = 'jatek' then
    update public.feedback set allapot = p_allapot, done = (p_allapot = 'kesz'), megj = left(p_megj, 1000) where id = p_id;
  elsif p_src in ('discord', 'email') then
    update public.inbox set allapot = p_allapot, megj = left(p_megj, 1000) where id = p_id and src = p_src;
  else
    raise exception 'ismeretlen forrás';
  end if;
end $$;

revoke all on function public.ej_inbox_list(int) from public, anon;
revoke all on function public.ej_inbox_set(text, bigint, text, text) from public, anon;
grant execute on function public.ej_inbox_list(int) to authenticated;
grant execute on function public.ej_inbox_set(text, bigint, text, text) to authenticated;

-- ellenőrzés: mindkét sorban "true"-nak kell állnia
select 'inbox tábla' as mi, to_regclass('public.inbox') is not null as rendben
union all
select 'admin-függvények', to_regprocedure('public.ej_inbox_list(int)') is not null and to_regprocedure('public.ej_inbox_set(text,bigint,text,text)') is not null;
