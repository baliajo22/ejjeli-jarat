-- Éjjeli Járat – heti városi főgonosz: legyőzés után nem lehet tovább ütni, és nem "éled újra"
-- Supabase: SQL Editor -> New query -> illeszd be -> Run. Többször is lefuttatható.
-- Szabály (ugyanaz, mint a játékban): életerő = 10 000 + minden résztvevő hős szintje × 3400,
-- de egy új hős csak akkor növeli, ha a főgonosznak még több mint a fele megvan.
create or replace function public.ej_boss_cap() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  tot bigint := 0; mx bigint := 10000; r record; seen text[] := '{}';
begin
  perform pg_advisory_xact_lock(hashtext('wb:' || new.week));   -- egyszerre csak egy csapás számolódik
  for r in select char_id, level, dmg from public.world_boss_hits where week = new.week order by id loop
    if not (r.char_id = any(seen)) then
      seen := seen || r.char_id;
      if mx - tot > mx * 0.5 then mx := mx + coalesce(r.level, 1) * 3400; end if;
    end if;
    tot := tot + r.dmg;
  end loop;
  if tot >= mx then raise exception 'A főgonosz már legyőzve.'; end if;
  if not (new.char_id = any(seen)) and mx - tot > mx * 0.5 then mx := mx + coalesce(new.level, 1) * 3400; end if;
  new.dmg := least(new.dmg, mx - tot);   -- az utolsó csapás csak a maradék életet viheti el
  return new;
end $$;
drop trigger if exists ej_boss_cap on public.world_boss_hits;
create trigger ej_boss_cap before insert on public.world_boss_hits for each row execute function public.ej_boss_cap();
