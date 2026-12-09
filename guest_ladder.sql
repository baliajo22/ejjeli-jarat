-- Éjjeli Járat – a vendégek (még nem regisztráltak) is lássák a ranglistát
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run (egyszer kell)
--
-- A characters tábla csak bejelentkezve olvasható. Ez a függvény a top 150 hősnek csak a ranglistához
-- és a megtekintéshez kellő részét adja ki (felhasználói azonosító, táska, üzenetek, céhchat nélkül).
create or replace function public.ej_guest_ladder() returns json
language sql stable security definer set search_path = public as $$
  select json_build_object(
    'total', (select count(*) from public.characters where not coalesce(suspect, false)),
    'rows', coalesce((select json_agg(r order by r.rating desc) from (
      select c.id, c.name, c.cls, c.level, c.rating,
        jsonb_strip_nulls(jsonb_build_object(
          'cls', c.data->'cls', 'name', c.data->'name', 'home', c.data->'home', 'stats', c.data->'stats', 'equip', c.data->'equip', 'skills', c.data->'skills',
          'skin', c.data->'skin', 'skins', c.data->'skins', 'titles', c.data->'titles', 'titleSel', c.data->'titleSel',
          'founder', c.data->'founder', 'sex', c.data->'sex', 'look', c.data->'look', 'level', c.data->'level',
          'fame', c.data->'fame', 'wins', c.data->'wins', 'losses', c.data->'losses', 'frame', c.data->'frame',
          'vehicle', c.data->'vehicle', 'deep', c.data->'deep', 'pet', c.data->'pet', 'achPts', c.data->'achPts',
          'guild', case when jsonb_typeof(c.data->'guild') = 'object'
                        then (c.data->'guild') - 'chat' - 'candidates' - 'log' - 'treasury' - 'pog' - 'handoff' end,
          'memberOf', c.data->'memberOf')) as data
      from public.characters c
      where not coalesce(c.suspect, false) and c.data ? 'stats'
      order by c.rating desc
      limit 150) r), '[]'::json));
$$;
revoke all on function public.ej_guest_ladder() from public;
grant execute on function public.ej_guest_ladder() to anon, authenticated;
