-- Éjjeli Járat – csalásvédelem: lazább korlátok + 3 napos szünet (december 15. 0:00 – december 18. 0:00, budapesti idő)
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run. Többször is lefuttatható, adatot nem töröl.
-- A szünet magától lejár december 18-án éjfélkor, utána a lazább korlátokkal megy tovább.
-- A szünet alatt a rendszer senkit nem jelöl meg, de amit megjelölt volna, azt az ac_pause_log táblába írja, hogy utólag átnézhessük.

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
