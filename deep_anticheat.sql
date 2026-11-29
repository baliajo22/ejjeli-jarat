-- Éjjeli Járat – anti-cheat javítás: Mélység-tárgyak (emeletszint), 150 feletti szint, edzett alap tulajdonságok
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run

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
  cap := 100 + 12 * lvl;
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
    if lvl - old_lvl > 2 + dt / 60 then out := out || format('túl gyors szintlépés: %s -> %s, %s mp alatt', old_lvl, lvl, round(dt)); end if;
    if g - og > 10000 + 800 * lvl + dt * (5 + 2 * lvl) then out := out || format('túl gyorsan jött pénz: +%s, %s mp alatt', g - og, round(dt)); end if;
    if pg - opg > 40 + dt / 60 then out := out || format('túl gyorsan jött pogácsa: +%s, %s mp alatt', pg - opg, round(dt)); end if;
    if coalesce(old_d->>'cls', '') <> '' and coalesce(d->>'cls', '') <> coalesce(old_d->>'cls', '') then out := out || 'kaszt megváltozott'::text; end if;
  end if;
  return out;
end $$;

-- a Mélység miatt tévesen megjelölt hősök visszaállítása (csak azokat, akiknél MINDEN ok ezek közül való volt; a túl gyors pénz/szint/pogácsa jelölés marad)
alter table public.characters disable trigger user;
update public.characters c set suspect = false, flags = '[]'::jsonb
 where suspect
   and not exists (select 1 from jsonb_array_elements(c.flags) f, jsonb_array_elements_text(f->'why') w
                    where w not like '%túl erős%' and w not like '%páncél túl nagy%' and w not like '%tulajdonsága túl%'
                      and w not like 'túl nagy alap%' and w not like 'lehetetlen szint%')
returning name, level;
alter table public.characters enable trigger user;
