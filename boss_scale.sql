-- Éjjeli Járat – a heti főgonosz élete a résztvevők erejéhez igazodik (nem csak a szintjükhöz)
-- Supabase: SQL Editor -> New query -> illeszd be -> Run. Többször is lefuttatható.
-- A 2026. december 14-én kezdődő héttől: minden új résztvevő max(szint × 3400, az első csapása × 30) életerőt ad hozzá,
-- (a korábbi szabály marad: ha a főgonosznak már csak a fele van meg, új résztvevő nem növeli.)
-- A mostani (dec. 7-i) hét számolása nem változik, a már legyőzött főgonosz nem éled fel.
create or replace function public.ej_boss_cap() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  tot bigint := 0; mx bigint := 10000; r record; seen text[] := '{}';
  scaled boolean := to_date(new.week, 'YYYY-FMMM-FMDD') >= date '2026-12-14';
begin
  perform pg_advisory_xact_lock(hashtext('wb:' || new.week));   -- egyszerre csak egy csapás számolódik
  for r in select char_id, level, dmg from public.world_boss_hits where week = new.week order by id loop
    if not (r.char_id = any(seen)) then
      seen := seen || r.char_id;
      if mx - tot > mx * 0.5 then
        mx := mx + case when scaled then greatest(coalesce(r.level, 1) * 3400, r.dmg * 30) else coalesce(r.level, 1) * 3400 end;
      end if;
    end if;
    tot := tot + r.dmg;
  end loop;
  if tot >= mx then raise exception 'A főgonosz már legyőzve.'; end if;
  if not (new.char_id = any(seen)) and mx - tot > mx * 0.5 then
    mx := mx + case when scaled then greatest(coalesce(new.level, 1) * 3400, new.dmg * 30) else coalesce(new.level, 1) * 3400 end;
  end if;
  new.dmg := least(new.dmg, mx - tot);   -- az utolsó csapás csak a maradék életet viheti el
  return new;
end $$;
