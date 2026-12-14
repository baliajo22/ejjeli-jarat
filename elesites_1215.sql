-- Éjjeli Járat – a december 15-i frissítéshez szükséges adatbázis-módosítások, egyben.
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run. Már most lefuttatható (a régi játékverziót nem zavarja), többször is futtatható. Adatot nem töröl, csak a mostani gyanús jelöléseket oldja fel.
-- 1) aréna-visszajátszás tábla  2) Eredmények: az eddigi teljesítmény jóváírása  3) csalásvédelem: lazább korlátok + szünet dec. 18. éjfélig
-- 4) céh: a tiszt a friss befizetésekből is azonnal fejleszthet (nem kell a vezetőre várni)

-- ===== 1) aréna-visszajátszás =====

create table if not exists public.arena_replay (
  id          bigint generated always as identity primary key,
  attacker_id text not null references public.characters(id) on delete cascade,
  defender_id text not null,
  created_at  timestamptz not null default now(),
  data        jsonb not null
);
create index if not exists arena_replay_def_idx on public.arena_replay(defender_id, created_at desc);
create index if not exists arena_replay_at_idx on public.arena_replay(created_at);
alter table public.arena_replay enable row level security;

drop policy if exists "replay insert" on public.arena_replay;
create policy "replay insert" on public.arena_replay for insert to authenticated with check (
  exists (select 1 from public.characters c where c.id = attacker_id and c.user_id = auth.uid())
  and octet_length(data::text) < 60000);

drop policy if exists "replay read" on public.arena_replay;
create policy "replay read" on public.arena_replay for select to authenticated using (
  exists (select 1 from public.characters c where c.id in (attacker_id, defender_id) and c.user_id = auth.uid()));

grant select, insert on public.arena_replay to authenticated;

create or replace function public.ej_replay_cleanup() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  delete from public.arena_replay where created_at < now() - interval '7 days';
  return null;
end $$;
drop trigger if exists ej_replay_cleanup on public.arena_replay;
create trigger ej_replay_cleanup after insert on public.arena_replay
  for each statement execute function public.ej_replay_cleanup();

-- ===== 2) Eredmények jóváírása =====
--  becslés a szint alapján (óvatosan, alulbecsülve): küldetések, keresett forint, elfogyasztott kávé

create table if not exists public.ach_backfill (
  char_id    text primary key references public.characters(id) on delete cascade,
  user_id    uuid not null,
  life       jsonb not null,
  created_at timestamptz not null default now()
);
alter table public.ach_backfill enable row level security;
drop policy if exists "ab read" on public.ach_backfill;
create policy "ab read" on public.ach_backfill for select to authenticated using (user_id = auth.uid());
grant select on public.ach_backfill to authenticated;

with base as (
  select c.id, c.user_id, greatest(1, c.level) as lvl, c.data as d from public.characters c
), est as (
  -- szintenként: a szintlépéshez kellő XP fele küldetésből jön (óvatos becslés)
  select b.id,
         round(sum(60*power(l,1.45) / ((14+9*l)*1.15*0.76*(4+6*least(1,greatest(0,(l-1)/29.0)))/4.3) * 0.5))                                         as quests,
         round(sum(60*power(l,1.45) / ((14+9*l)*1.15*0.76*(4+6*least(1,greatest(0,(l-1)/29.0)))/4.3) * 0.5 * (5+7.5*l)*1.15*0.76*(4+6*least(1,greatest(0,(l-1)/29.0)))/4.3)) as gold,
         round(sum(60*power(l,1.45) / ((14+9*l)*1.15*0.76*(4+6*least(1,greatest(0,(l-1)/29.0)))/4.3) * 0.5 * 0.76*(4+6*least(1,greatest(0,(l-1)/29.0)))))           as coffee
    from base b, generate_series(1, greatest(1, b.lvl-1)) l
   group by b.id
), dung as (
  select b.id, coalesce((select sum(case when jsonb_typeof(v)='number' then v::text::numeric else 0 end) from jsonb_each(case when jsonb_typeof(b.d->'dungeons')='object' then b.d->'dungeons' else '{}'::jsonb end) x(k,v)),0)
             as floors   -- a Mélység külön számít (A Mélység eredmény), ide nem
    from base b
), boss as (select char_id as id, count(*) as n from public.world_boss_hits group by char_id
), raid as (select char_id as id, count(*) as n from public.guild_raid_hits group by char_id
), days as (select char_id as id, count(distinct (created_at at time zone 'Europe/Budapest')::date) as n from public.events where char_id is not null group by char_id
), gw as (
  select b.id, count(*) as n
    from base b join public.guild_wars w on w.status = 'done' and w.result is not null
   where (coalesce(w.result->'A','[]'::jsonb) @> jsonb_build_array(jsonb_build_object('cid', b.id)) and coalesce((w.result->>'atkWon')::boolean,false))
      or (coalesce(w.result->'D','[]'::jsonb) @> jsonb_build_array(jsonb_build_object('cid', b.id)) and not coalesce((w.result->>'atkWon')::boolean,false))
   group by b.id
)
insert into public.ach_backfill (char_id, user_id, life)
select b.id, b.user_id, jsonb_build_object(
    'quest',     greatest(coalesce(public.ej_num(b.d #> '{petStat,q}'),0), coalesce(e.quests,0))::bigint,
    'arena_win', coalesce(public.ej_num(b.d->'wins'),0)::bigint,
    'dungeon',   coalesce(dg.floors,0)::bigint,
    'boss',      coalesce(bo.n,0),
    'raid',      coalesce(ra.n,0),
    'gwwin',     coalesce(g.n,0),
    'days',      greatest(coalesce(da.n,0), coalesce(public.ej_num(b.d #> '{petStat,days}'),0))::bigint,
    'gold',      coalesce(e.gold,0)::bigint,
    'coffee',    coalesce(e.coffee,0)::bigint)
  from base b
  left join est e on e.id = b.id left join dung dg on dg.id = b.id left join boss bo on bo.id = b.id
  left join raid ra on ra.id = b.id left join days da on da.id = b.id left join gw g on g.id = b.id
on conflict (char_id) do update set life = excluded.life, created_at = now();

-- ellenőrzés: a legmagasabb szintűek

-- ===== 3) csalásvédelem =====

-- 1) lazább korlátok (szint: +50%, pénz és pogácsa: kb. kétszeres, alap tulajdonság: +15%)
create or replace function public.ej_char_problems(d jsonb, lvl int, old_d jsonb, old_lvl int, dt numeric) returns text[]
language plpgsql immutable as $$
declare
  out text[] := '{}'; k text; v jsonb; p text; cap numeric; maxl numeric;
  g numeric; og numeric; pg numeric; opg numeric;
begin
  if d is null or jsonb_typeof(d) <> 'object' then return out; end if;
  if lvl < 1 or lvl > 1000 then out := out || format('lehetetlen szint: %s', lvl); end if;
  -- alap tulajdonságok: szintlépésből + edzésből sem lehet ennél több
  -- az edzés a játékban nincs szinthez kötve (pénzből bármennyi vehető), ezért bőkezű a korlát
  cap := 150 + 14 * lvl;
  if d->'stats' is not null and jsonb_typeof(d->'stats') = 'object' then
    for k, v in select * from jsonb_each(d->'stats') loop
      if public.ej_num(v) is null or public.ej_num(v) > cap then out := out || format('túl nagy alap %s: %s (max %s)', k, v #>> '{}', cap); end if;
    end loop;
  end if;
  -- felszerelés és táska
  -- a Mélység a padló szintjén ad tárgyat (49 + emelet, a boss +3), ez lehet több a hős szintjénél
  maxl := greatest(lvl, 52 + coalesce(public.ej_num(d #> '{deep,best}'), 0)) + 8;
  if d->'equip' is not null and jsonb_typeof(d->'equip') = 'object' then
    for k, v in select * from jsonb_each(d->'equip') loop
      p := public.ej_item_problem(v, maxl); if p is not null then out := out || ('viselt ' || p); end if;
    end loop;
  end if;
  if d->'inv' is not null and jsonb_typeof(d->'inv') = 'array' then
    for v in select * from jsonb_array_elements(d->'inv') loop
      p := public.ej_item_problem(v, maxl); if p is not null then out := out || ('táska: ' || p); end if;
    end loop;
  end if;
  -- céhfejlesztések
  if d #> '{guild,upg}' is not null and jsonb_typeof(d #> '{guild,upg}') = 'object' then
    for k, v in select * from jsonb_each(d #> '{guild,upg}') loop
      if public.ej_num(v) is null or public.ej_num(v) > 30 then out := out || format('céhfejlesztés túl magas: %s %s', k, v #>> '{}'); end if;
    end loop;
  end if;
  g := public.ej_num(d->'gold'); pg := public.ej_num(d->'pog');
  if g is null or pg is null then out := out || 'hibás pénz'::text; return out; end if;
  if old_d is null then
    -- első feltöltés: nincs mihez hasonlítani, csak durva felső korlát
    if g > 50000 + 400 * lvl * lvl then out := out || format('túl sok pénz: %s', g); end if;
    if pg > 300 + 10 * lvl then out := out || format('túl sok pogácsa: %s', pg); end if;
  else
    og := coalesce(public.ej_num(old_d->'gold'), 0); opg := coalesce(public.ej_num(old_d->'pog'), 0);
    if lvl - old_lvl > 3 + dt / 40 then out := out || format('túl gyors szintlépés: %s -> %s, %s mp alatt', old_lvl, lvl, round(dt)); end if;
    if g - og > 25000 + 1600 * lvl + dt * (10 + 4 * lvl) then out := out || format('túl gyorsan jött pénz: +%s, %s mp alatt', g - og, round(dt)); end if;
    if pg - opg > 60 + dt / 45 then out := out || format('túl gyorsan jött pogácsa: +%s, %s mp alatt', pg - opg, round(dt)); end if;
    if coalesce(old_d->>'cls', '') <> '' and coalesce(d->>'cls', '') <> coalesce(old_d->>'cls', '') then out := out || 'kaszt megváltozott'::text; end if;
  end if;
  return out;
end $$;

-- 2) 3 napos szünet: a mentés-ellenőrzés után fut (betűrendben később), és visszavonja az új jelölést
create table if not exists public.ac_pause_log (char_id text, name text, level int, why jsonb, at timestamptz default now());
alter table public.ac_pause_log enable row level security;   -- csak a Supabase felületről olvasható

create or replace function public.ej_ac_pause() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if now() >= timestamptz '2026-12-18 00:00:00+01' then return new; end if;
  if tg_op = 'INSERT' then
    if new.suspect then insert into public.ac_pause_log(char_id, name, level, why) values (new.id, new.name, new.level, new.flags->-1->'why'); end if;
    new.suspect := false; new.flags := '[]'::jsonb;
  elsif new.suspect and not coalesce(old.suspect, false) then
    insert into public.ac_pause_log(char_id, name, level, why) values (new.id, new.name, new.level, new.flags->-1->'why');
    new.suspect := false; new.flags := old.flags;
  end if;
  return new;
end $$;
drop trigger if exists ej_zz_ac_pause on public.characters;
create trigger ej_zz_ac_pause before insert or update of data, level, cls, name on public.characters
  for each row execute function public.ej_ac_pause();

-- 3) akik most felülvizsgálat alatt állnak, azok feloldása (az okot elmentjük az unflag_log táblába)
create table if not exists public.unflag_log (name text, flags jsonb, at timestamptz default now());
insert into public.unflag_log(name, flags) select name, flags from public.characters where suspect = true;
alter table public.characters disable trigger user;
update public.characters set suspect = false, flags = '[]'::jsonb where suspect = true;
alter table public.characters enable trigger user;

-- ellenőrzés: 0 gyanús hős, és a szünet trigger megvan
select (select count(*) from public.characters where suspect) as gyanus_most,
       (select count(*) from pg_trigger where tgname = 'ej_zz_ac_pause') as szunet_trigger;

-- ===== 4) céh: tiszti fejlesztés a friss befizetésekből is =====
--
-- Eddig a tagok befizetését csak a vezető játéka könyvelte be a kasszába, a belépésekor. Mostantól a tiszt
-- fejlesztésekor a szerver előbb bekönyveli a várakozó befizetéseket (kassza + ki mennyit adott), és utána fejleszt.
-- A könyvelésről napló készül (guild_don_book). Ha a vezető játéka egy régebbi állapotot mentene vissza,
-- a szerver a mentéskor hozzáadja a már bekönyvelt összegeket (a donBook jelző alapján, kétszer soha).

-- a tisztek fejlesztésnaplója (ha még nem lenne meg)
create table if not exists public.guild_upg_log (
  id          bigint generated always as identity primary key,
  leader_char text not null references public.characters(id) on delete cascade,
  gname       text,
  upg         text not null,
  lvl         int  not null,          -- a fejlesztés utáni szint
  ft          numeric not null,
  pog         numeric not null,
  by_char     text,
  by_name     text,
  created_at  timestamptz not null default now()
);
create index if not exists guild_upg_log_leader_idx on public.guild_upg_log(leader_char, created_at);
alter table public.guild_upg_log enable row level security;
drop policy if exists "gul read" on public.guild_upg_log;
create policy "gul read" on public.guild_upg_log for select to authenticated using (
  exists (select 1 from public.characters c where c.id = leader_char and c.user_id = auth.uid()) or public.ej_is_officer(leader_char));
grant select on public.guild_upg_log to authenticated;

create table if not exists public.guild_don_book (
  id          bigint generated always as identity primary key,
  leader_char text not null references public.characters(id) on delete cascade,
  gname       text,
  ft          numeric not null default 0,
  pog         numeric not null default 0,
  contrib     jsonb not null default '{}'::jsonb,     -- név -> forint
  contrib_pog jsonb not null default '{}'::jsonb,     -- név -> pogácsa
  created_at  timestamptz not null default now()
);
create index if not exists guild_don_book_leader_idx on public.guild_don_book(leader_char, id);
alter table public.guild_don_book enable row level security;
drop policy if exists "gdb read" on public.guild_don_book;
create policy "gdb read" on public.guild_don_book for select to authenticated using (
  exists (select 1 from public.characters c where c.id = leader_char and c.user_id = auth.uid()) or public.ej_is_officer(leader_char));
grant select on public.guild_don_book to authenticated;

-- a név szerinti összegeket hozzáadja egy {név: összeg} objektumhoz
create or replace function public.ej_add_map(m jsonb, add jsonb) returns jsonb
language sql immutable as $$
  select coalesce(m, '{}'::jsonb) || coalesce((select jsonb_object_agg(k, coalesce(public.ej_num(m->k), 0) + public.ej_num(v))
                                              from jsonb_each(coalesce(add, '{}'::jsonb)) x(k, v)), '{}'::jsonb);
$$;

-- a várakozó befizetések bekönyvelése a céh adataiba (a hívó már zárolta a vezető sorát)
create or replace function public.ej_book_donations(leader text, g jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r record; ft numeric := 0; pg numeric := 0; cf jsonb := '{}'::jsonb; cp jsonb := '{}'::jsonb; bid bigint; nm text;
begin
  for r in delete from public.guild_donations where leader_char = leader
           returning coalesce(from_name, 'Ismeretlen') as fname, amount, coalesce(currency, 'ft') as cur loop
    nm := r.fname;
    if r.cur = 'pog' then pg := pg + r.amount; cp := cp || jsonb_build_object(nm, coalesce(public.ej_num(cp->nm), 0) + r.amount);
    else ft := ft + r.amount; cf := cf || jsonb_build_object(nm, coalesce(public.ej_num(cf->nm), 0) + r.amount); end if;
  end loop;
  if ft = 0 and pg = 0 then return g; end if;
  insert into public.guild_don_book(leader_char, gname, ft, pog, contrib, contrib_pog)
    values (leader, g->>'name', ft, pg, cf, cp) returning id into bid;
  g := g || jsonb_build_object(
    'treasury',   coalesce(public.ej_num(g->'treasury'), 0) + ft,
    'pog',        coalesce(public.ej_num(g->'pog'), 0) + pg,
    'contrib',    public.ej_add_map(g->'contrib', cf),
    'contribPog', public.ej_add_map(g->'contribPog', cp),
    'donBook',    bid);
  return g;
end $$;
revoke all on function public.ej_book_donations(text, jsonb) from public, anon, authenticated;

-- a tiszt fejlesztése: előbb könyvel, utána ellenőriz, levon, szintet emel a vezető mentésében, naplóz
create or replace function public.ej_guild_upgrade(leader text, upg text, by_char text) returns json
language plpgsql security definer set search_path = public as $$
#variable_conflict use_variable
declare d jsonb; g jsonb; l int; c numeric; p numeric; t numeric; gp numeric; nm text;
begin
  if upg not in ('kincstar','edzo','klub','fegyver') then raise exception 'EJ_UPG: ismeretlen fejlesztés'; end if;
  if not exists (select 1 from public.characters o where o.id = by_char and o.user_id = auth.uid()) then
    raise exception 'EJ_UPG: ez nem a te hősöd'; end if;
  select data into d from public.characters where id = leader for update;
  g := d->'guild';
  if g is null then raise exception 'EJ_UPG: nincs ilyen céh'; end if;
  if not (coalesce(g->'officers', '[]'::jsonb) ? by_char
          and coalesce(g->'members', '[]'::jsonb) @> jsonb_build_array(jsonb_build_object('cid', by_char))) then
    raise exception 'EJ_UPG: csak tiszt fejleszthet'; end if;
  l := coalesce(public.ej_num(g->'upg'->upg), 0)::int;
  if l >= 30 then raise exception 'EJ_UPG: ez már a legmagasabb szint'; end if;
  if upg = 'klub' and 5 + 2 * l >= 40 then raise exception 'EJ_UPG: a céh már elérte a 40 fős maximumot'; end if;
  c := round(250 * power(l + 1, 2) / 10.0) * 10;          -- ugyanaz, mint a játékban: upgCost
  p := case when l >= 10 then l - 9 else 0 end;            -- upgPog
  g := public.ej_book_donations(leader, g);                -- a friss befizetések is számítanak
  t := coalesce(public.ej_num(g->'treasury'), 0); gp := coalesce(public.ej_num(g->'pog'), 0);
  if t < c or gp < p then raise exception 'EJ_UPG: nincs rá elég a kasszában'; end if;   -- ilyenkor a könyvelés is visszavonódik, a befizetések várnak tovább
  select name into nm from public.characters where id = by_char;
  g := jsonb_set(g, '{upg}', coalesce(g->'upg', '{}'::jsonb) || jsonb_build_object(upg, l + 1));
  g := g || jsonb_build_object('treasury', t - c, 'pog', gp - p);
  perform set_config('ej.gtouch', '1', true);              -- szerveres frissítés, nem játékos-mentés
  update public.characters set data = jsonb_set(data, '{guild}', g) where id = leader;
  perform set_config('ej.gtouch', '', true);
  insert into public.guild_upg_log(leader_char, gname, upg, lvl, ft, pog, by_char, by_name)
    values (leader, g->>'name', upg, l + 1, c, p, by_char, nm);
  delete from public.guild_upg_log where created_at < now() - interval '3 days';
  delete from public.guild_don_book where created_at < now() - interval '60 days';
  return json_build_object('upg', upg, 'lvl', l + 1, 'ft', c, 'pog', p, 'treasury', t - c, 'gpog', gp - p,
                           'contrib', g->'contrib', 'contribPog', g->'contribPog', 'donBook', g->'donBook');
end $$;
revoke all on function public.ej_guild_upgrade(text, text, text) from public, anon;
grant execute on function public.ej_guild_upgrade(text, text, text) to authenticated;

-- ha a vezető játéka régebbi állapotot ment: előbb a bekönyvelt befizetések, utána a tisztek fejlesztései kerülnek vissza
create or replace function public.ej_guild_upg_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare r record; g jsonb; cur int; ch boolean := false; nb bigint;
begin
  if coalesce(current_setting('ej.gtouch', true), '') = '1' then return new; end if;
  g := new.data->'guild';
  if g is null or jsonb_typeof(g) <> 'object' then return new; end if;
  nb := coalesce(public.ej_num(g->'donBook'), 0)::bigint;
  for r in select * from public.guild_don_book
           where leader_char = new.id and id > nb and coalesce(gname, '') = coalesce(g->>'name', '') order by id loop
    g := g || jsonb_build_object(
      'treasury',   coalesce(public.ej_num(g->'treasury'), 0) + r.ft,
      'pog',        coalesce(public.ej_num(g->'pog'), 0) + r.pog,
      'contrib',    public.ej_add_map(g->'contrib', r.contrib),
      'contribPog', public.ej_add_map(g->'contribPog', r.contrib_pog),
      'donBook',    r.id);
    ch := true;
  end loop;
  for r in select * from public.guild_upg_log
           where leader_char = new.id and created_at > now() - interval '3 days' and coalesce(gname, '') = coalesce(g->>'name', '')
           order by lvl, id loop
    cur := coalesce(public.ej_num(g->'upg'->r.upg), 0)::int;
    if cur < r.lvl then
      g := jsonb_set(g, '{upg}', coalesce(g->'upg', '{}'::jsonb) || jsonb_build_object(r.upg, r.lvl));
      g := g || jsonb_build_object('treasury', greatest(0, coalesce(public.ej_num(g->'treasury'), 0) - r.ft),
                                   'pog', greatest(0, coalesce(public.ej_num(g->'pog'), 0) - r.pog));
      ch := true;
    end if;
  end loop;
  if ch then new.data := jsonb_set(new.data, '{guild}', g); end if;
  return new;
end $$;
drop trigger if exists ej_guild_upg_guard on public.characters;
create trigger ej_guild_upg_guard before update of data on public.characters
  for each row execute function public.ej_guild_upg_guard();

