-- Éjjeli Járat – irányítópult (admin.html) adatforrása
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run. Többször is lefuttatható.
-- FONTOS: előbb a moderation.sql-t futtasd le (abban van a reports tábla).
-- Csak az admin_users táblában szereplő fiók hívhatja; mindenki másnak hibát ad.

create table if not exists public.admin_users (user_id uuid primary key);
alter table public.admin_users enable row level security;   -- nincs szabály: az API-ból senki nem látja

create or replace function public.ej_admin_dash() returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  today date := (now() at time zone 'Europe/Budapest')::date;
  res jsonb;
begin
  if not exists (select 1 from public.admin_users where user_id = auth.uid()) then
    raise exception 'nincs jogosultság';
  end if;

  with
  d as (select user_id, (created_at at time zone 'Europe/Budapest')::date nap,
               count(*) filter (where kind = 'ping') pings
          from public.events group by 1, 2),
  f as (select user_id, min(nap) elso from d group by 1),
  pay as (select user_id, (paid_at at time zone 'Europe/Budapest')::date nap, amount
            from public.purchases where status = 'paid' and livemode),
  src as (select distinct on (user_id) user_id, v->>'src' s, v->>'lang' l
            from public.events where kind = 'open' order by user_id, (v->>'src' is null), created_at),
  ret as (select f.user_id, f.elso,
                 exists (select 1 from d where d.user_id = f.user_id and d.nap = f.elso + 1) r1,
                 exists (select 1 from d where d.user_id = f.user_id and d.nap between f.elso + 6 and f.elso + 8) r7,
                 exists (select 1 from d where d.user_id = f.user_id and d.nap between f.elso + 27 and f.elso + 33) r30
            from f)
  select jsonb_build_object(
    'today', today,
    'kpi', jsonb_build_object(
      'dau',  (select count(distinct user_id) from d where nap = today),
      'wau',  (select count(distinct user_id) from d where nap > today - 7),
      'mau',  (select count(distinct user_id) from d where nap > today - 30),
      'new7', (select count(*) from f where elso > today - 7),
      'new30',(select count(*) from f where elso > today - 30),
      'rev30',(select coalesce(sum(amount), 0) from pay where nap > today - 30),
      'payers30', (select count(distinct user_id) from pay where nap > today - 30),
      'revAll',   (select coalesce(sum(amount), 0) from pay),
      'payersAll',(select count(distinct user_id) from pay),
      'players',  (select count(*) from f),
      'min7', (select round(sum(pings) * 5.0 / nullif(count(*), 0), 1) from d where nap > today - 7)
    ),
    'daily', (select coalesce(jsonb_agg(x order by x.nap), '[]') from (
        select g::date nap,
               (select count(distinct user_id) from d where d.nap = g::date) aktiv,
               (select count(*) from f where f.elso = g::date) uj,
               (select coalesce(sum(amount), 0) from pay where pay.nap = g::date) bevetel
          from generate_series(today - 59, today, interval '1 day') g) x),
    'cohorts', (select coalesce(jsonb_agg(x order by x.het desc), '[]') from (
        select date_trunc('week', elso)::date het, count(*) n,
               round(100.0 * count(*) filter (where r1)  / nullif(count(*) filter (where elso + 1  < today), 0)) d1,
               round(100.0 * count(*) filter (where r7)  / nullif(count(*) filter (where elso + 8  < today), 0)) d7,
               round(100.0 * count(*) filter (where r30) / nullif(count(*) filter (where elso + 33 < today), 0)) d30
          from ret where elso > today - 84 group by 1) x),
    'sources', (select coalesce(jsonb_agg(x order by x.n desc), '[]') from (
        select forras, nyelv, count(*) n,
               count(*) filter (where elso > today - 30) uj30,
               round(100.0 * count(*) filter (where r7) / nullif(count(*) filter (where elso + 8 < today), 0)) d7,
               count(*) filter (where rev > 0) fizeto, sum(rev) bevetel
          from (select ret.*, coalesce(nullif(src.s, ''), 'nincs jelölve') forras, coalesce(nullif(src.l, ''), '?') nyelv,
                       (select coalesce(sum(amount), 0) from pay where pay.user_id = ret.user_id) rev
                  from ret left join src using (user_id)) uu
         group by 1, 2) x),
    'funnel', (select to_jsonb(t) from stats.tolcser t),
    'reports', (select coalesce(jsonb_agg(x order by x.created_at desc), '[]') from (
        select r.id, r.created_at, r.target_char, r.target_name, r.reason, r.msg_body,
               (select count(*) from public.reports r2 where r2.target_char = r.target_char) osszes,
               (select name from public.characters c where c.id = r.reporter_char) bejelento
          from public.reports r where r.status = 'open' order by r.created_at desc limit 50) x),
    'levels', (select coalesce(jsonb_agg(x order by x.s), '[]') from (
        select (level / 10) * 10 s, count(*) n from public.characters group by 1) x)
  ) into res;
  return res;
end $$;

revoke all on function public.ej_admin_dash() from public, anon;
grant execute on function public.ej_admin_dash() to authenticated;

-- EGYSZER: tedd magad adminná. Az e-mail címedet csak itt, az SQL Editorban írd be (ne kerüljön fájlba):
-- insert into public.admin_users (user_id) select id from auth.users where email = 'IDE_AZ_EMAILED' on conflict do nothing;
