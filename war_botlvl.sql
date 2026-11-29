-- Éjjeli Járat – céhharc: a gépi céh harcosai azon a szinten harcoljanak, amit a ranglétrán mutat a játék
-- (eddig az adatbázis felülírta a hadüzenetben a gépi céh szintjét a támadó vezető aktuális szintjére)
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run

create or replace function public.ej_check_war() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  c  public.characters;
  e  jsonb;
  lv int;
begin
  select * into c from public.characters where id = new.atk_ch;
  if c.id is null then raise exception 'Ismeretlen hős'; end if;
  if c.suspect then raise exception 'A hősöd ellenőrzés alatt áll, most nem üzenhetsz hadat.'; end if;
  if new.def_bot is not null and jsonb_typeof(new.def_bot) = 'object' then
    -- a megtámadott gépi céh a támadó vezető mentett ranglétrájából: onnan jön a szintje és a mérete, nem a kérésből
    select x into e from jsonb_array_elements(case when jsonb_typeof(c.data->'guildLadder') = 'array' then c.data->'guildLadder' else '[]'::jsonb end) x
     where x->>'id' = new.def_bot->>'id' limit 1;
    if e is not null then
      lv := coalesce(public.ej_num(e->'lvl'), c.level + coalesce(public.ej_num(e->'off'), 0))::int;
      new.def_bot := new.def_bot
        || jsonb_build_object('lvl', greatest(1, lv))
        || jsonb_build_object('size', least(12, greatest(4, coalesce(public.ej_num(e->'size'), 4)))::int)
        || jsonb_build_object('off', 0);
    else
      new.def_bot := new.def_bot
        || jsonb_build_object('lvl', c.level)
        || jsonb_build_object('size', least(12, greatest(4, coalesce(public.ej_num(new.def_bot->'size'), 4)))::int)
        || jsonb_build_object('off', least(6, greatest(-3, coalesce(public.ej_num(new.def_bot->'off'), 0)))::int);
    end if;
  end if;
  new.status := 'pending'; new.result := null;
  return new;
end $$;

-- a már folyamatban lévő hadüzenetek javítása is (csak a még meg nem vívott, gépi céh elleni harcok)
update public.guild_wars w
   set def_bot = w.def_bot
       || jsonb_build_object('lvl', greatest(1, coalesce(public.ej_num(e.x->'lvl'), c.level + coalesce(public.ej_num(e.x->'off'), 0))::int))
       || jsonb_build_object('off', 0)
  from public.characters c,
       lateral (select x from jsonb_array_elements(case when jsonb_typeof(c.data->'guildLadder') = 'array' then c.data->'guildLadder' else '[]'::jsonb end) x
                 where x->>'id' = w.def_bot->>'id' limit 1) e
 where w.status = 'pending' and w.def_bot is not null and c.id = w.atk_ch
returning w.id, w.atk_name, w.def_name, w.def_bot;
