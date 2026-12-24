-- Éjjeli Járat – A Céh Kútja (céhes végtelen mélység): jelentkezés szerdán és vasárnap 18:00-tól másnap 14:00-ig, akkor indul a menet
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run. Többször is lefuttatható.
-- Előfeltétel: a pass_ac.sql (ej_gold_bonus) már lefutott.
-- Mit csinál:
--   1) guild_deep_signups: ki jelentkezett melyik napi menetre (a hős harci adataival, a jelentkezéskor)
--   2) guild_deep_runs: a menet eredménye (meddig jutott a céh), céhenként és naponként egyszer
--   3) a csalásvédelem a Kút forint-jutalmát átengedi (legfeljebb annyit, amennyit a legmélyebb menet adhat)
-- A játékosok meglévő adataihoz nem nyúl.

-- 1) Jelentkezések
create table if not exists public.guild_deep_signups (
  session    text not null check (session ~ '^\d{4}-\d{2}-\d{2}$'),   -- a jelentkezés napja (szerda vagy vasárnap), budapesti idő
  leader_ch  text not null,                                         -- a céh vezetőjének hőse
  char_id    text not null,
  user_id    uuid not null default auth.uid(),
  name       text,
  level      int,
  snap       jsonb,                                                 -- a hős harci adatai (életerő, sebzés, statok, páncél, képességek)
  created_at timestamptz not null default now(),
  primary key (session, char_id)
);
alter table public.guild_deep_signups enable row level security;

-- jelentkezni szerdán/vasárnap 18:00-tól másnap 14:00-ig lehet, csak a saját hősöddel, és csak abba a céhbe, amelynek tagja (vagy vezetője) vagy
create or replace function public.ej_kut_can_sign(p_session text, p_leader text, p_char text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.characters c where c.id = p_char and c.user_id = auth.uid())
     and now() < (((p_session::date + 1) + time '14:00') at time zone 'Europe/Budapest')
     and now() > ((p_session::date + time '18:00') at time zone 'Europe/Budapest') - interval '1 minute'
     and extract(isodow from p_session::date) in (3, 7)
     and exists (select 1 from public.characters l where l.id = p_leader
                  and (l.id = p_char or l.data->'guild'->'members' @> jsonb_build_array(jsonb_build_object('cid', p_char))));
$$;
revoke all on function public.ej_kut_can_sign(text, text, text) from public, anon;
grant execute on function public.ej_kut_can_sign(text, text, text) to authenticated;

drop policy if exists "kut sign read"   on public.guild_deep_signups;
drop policy if exists "kut sign insert" on public.guild_deep_signups;
drop policy if exists "kut sign update" on public.guild_deep_signups;
drop policy if exists "kut sign delete" on public.guild_deep_signups;
create policy "kut sign read"   on public.guild_deep_signups for select to authenticated using (true);
create policy "kut sign insert" on public.guild_deep_signups for insert to authenticated
  with check (user_id = auth.uid() and public.ej_kut_can_sign(session, leader_ch, char_id));
create policy "kut sign update" on public.guild_deep_signups for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid() and public.ej_kut_can_sign(session, leader_ch, char_id));
create policy "kut sign delete" on public.guild_deep_signups for delete to authenticated
  using (user_id = auth.uid() and now() < (((session::date + 1) + time '14:00') at time zone 'Europe/Budapest'));

-- 2) Menetek eredménye (az első tag gépe számolja ki másnap 14:00 után; mindenkinél ugyanaz jön ki, mert rögzített véletlen-maggal megy)
create table if not exists public.guild_deep_runs (
  session    text not null,
  leader_ch  text not null,
  floor      int  not null,
  result     jsonb,
  created_at timestamptz not null default now(),
  primary key (session, leader_ch)
);
alter table public.guild_deep_runs enable row level security;
alter table public.guild_deep_runs drop constraint if exists guild_deep_runs_floor_check;
alter table public.guild_deep_runs add constraint guild_deep_runs_floor_check check (floor between 0 and 1000);
-- hihető-e az eredmény: a jelentkezők valódi (adatbázisban tárolt) legmagasabb szintjének legfeljebb a kétszerese
create or replace function public.ej_kut_floor_ok(p_session text, p_leader text, p_floor int) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(p_floor <= 2 * max(c.level), false)
    from public.guild_deep_signups s join public.characters c on c.id::text = s.char_id
   where s.session = p_session and s.leader_ch = p_leader;
$$;
revoke all on function public.ej_kut_floor_ok(text, text, int) from public, anon;
grant execute on function public.ej_kut_floor_ok(text, text, int) to authenticated;
drop policy if exists "kut run read"   on public.guild_deep_runs;
drop policy if exists "kut run insert" on public.guild_deep_runs;
create policy "kut run read"   on public.guild_deep_runs for select to authenticated using (true);
create policy "kut run insert" on public.guild_deep_runs for insert to authenticated with check (
  now() >= (((session::date + 1) + time '14:00') at time zone 'Europe/Budapest')
  and exists (select 1 from public.guild_deep_signups s join public.characters c on c.id = s.char_id
               where s.session = guild_deep_runs.session and s.leader_ch = guild_deep_runs.leader_ch and c.user_id = auth.uid())
  and public.ej_kut_floor_ok(session, leader_ch, floor));
create index if not exists guild_deep_signups_leader_idx on public.guild_deep_signups (leader_ch, session);

-- 3) Csalásvédelem: a Kút forintja. A játékos mentésében kut = {s: menet napja, f: elért emelet}.
--    Új menet átvételekor legfeljebb annyi forintot enged, amennyit az adott menet legmélyebb eredménye adhat a játékos szintjén.
create or replace function public.ej_kut_allow(d jsonb, old_d jsonb, lvl int) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare s text := d #>> '{kut,s}'; f int; mx int;
begin
  if s is null or s = coalesce(old_d #>> '{kut,s}', '') or s !~ '^\d{4}-\d{2}-\d{2}$' then return 0; end if;
  f := least(coalesce(public.ej_num(d #> '{kut,f}'), 0), 1000)::int;
  select max(r.floor) into mx from public.guild_deep_runs r join public.guild_deep_signups g on g.session = r.session and g.leader_ch = r.leader_ch
   where r.session = s and g.char_id = d->>'cid';   -- csak az a menet számít, amelyikre ez a hős jelentkezett
  f := least(f, coalesce(mx, 0));
  if f <= 0 then return 0; end if;
  return (50 + 30 * lvl) * (f / 7.0 + f * f / 2400.0) * public.ej_gold_bonus(d) * 1.05;   -- egy nehéz küldetés díja × küldetésnyi
end $$;

do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public.ej_char_problems(jsonb,integer,jsonb,integer,numeric)'::regprocedure);
  if d like '%ej_kut_allow%' then raise notice 'már be van építve'; return; end if;
  n := replace(d, '* public.ej_gold_bonus(d) then', '* public.ej_gold_bonus(d) + public.ej_kut_allow(d, old_d, lvl) then');
  if n = d then raise exception 'ej_char_problems: nem találom a forint-szabályt (előbb a pass_ac.sql kell)'; end if;
  execute n;
end $$;

-- ellenőrzés: mindhárom sorban "true" kell
select 'jelentkezések tábla' as mi, to_regclass('public.guild_deep_signups') is not null as rendben
union all select 'menetek tábla', to_regclass('public.guild_deep_runs') is not null
union all select 'csalásvédelem', pg_get_functiondef('public.ej_char_problems(jsonb,integer,jsonb,integer,numeric)'::regprocedure) like '%ej_kut_allow%';
