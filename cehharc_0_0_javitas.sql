-- Céhharc: a hibásan 0:0-val lezárt harcok újrajátszása, és védelem, hogy többé ne menthessen ilyet senki
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run. Többször is lefuttatható.
-- 1) védelem: ha volt jelentkező, üres (0 támadó, 0 védő) eredményt a harc kezdete utáni 6 órában nem fogad el
create or replace function public.ej_gw_no_empty() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.status = 'pending' and new.status = 'done' and now() < old.starts_at + interval '6 hours'
     and coalesce(jsonb_array_length(case when jsonb_typeof(new.result->'A') = 'array' then new.result->'A' end), 0) = 0
     and coalesce(jsonb_array_length(case when jsonb_typeof(new.result->'D') = 'array' then new.result->'D' end), 0) = 0
     and exists (select 1 from public.guild_war_signups s join public.characters c on c.id = s.char_id where s.war_id = old.id and not c.suspect)
  then return null; end if;     -- a harc függőben marad, a következő belépő játékosnál újraszámolódik
  return new;
end $$;
drop trigger if exists ej_gw_no_empty on public.guild_wars;
create trigger ej_gw_no_empty before update on public.guild_wars for each row execute function public.ej_gw_no_empty();

-- 2) az utolsó 2 nap hibás harcai új harcként indulnak (ugyanazokkal a jelentkezőkkel), a hibás bejegyzés törlődik
create table if not exists public.ej_gw_fix_log (old_id bigint, new_id bigint, atk text, def text, tamadok int, vedok int, old_row jsonb, at timestamptz default now());
alter table public.ej_gw_fix_log enable row level security;
revoke all on public.ej_gw_fix_log from anon, authenticated;
do $$
declare w public.guild_wars; n bigint;
begin
  for w in select g.* from public.guild_wars g where g.status = 'done' and g.starts_at > now() - interval '2 days'
      and jsonb_typeof(g.result->'A') = 'array' and jsonb_array_length(g.result->'A') = 0
      and jsonb_typeof(g.result->'D') = 'array' and jsonb_array_length(g.result->'D') = 0
      and exists (select 1 from public.guild_war_signups s where s.war_id = g.id and s.side = 'a')
      and exists (select 1 from public.guild_war_signups s where s.war_id = g.id and s.side = 'd') loop
    insert into public.guild_wars(atk_ch, atk_name, atk_emblem, def_ch, def_name, def_emblem, def_bot, created_by, created_at, starts_at, status)
      values (w.atk_ch, w.atk_name, w.atk_emblem, w.def_ch, w.def_name, w.def_emblem, w.def_bot, w.created_by, w.created_at, now() - interval '1 second', 'pending') returning id into n;
    insert into public.guild_war_signups(war_id, char_id, user_id, side, name, cls, sex, level, created_at)
      select n, char_id, user_id, side, name, cls, sex, level, created_at from public.guild_war_signups where war_id = w.id;
    insert into public.ej_gw_fix_log(old_id, new_id, atk, def, tamadok, vedok, old_row)
      select w.id, n, w.atk_name, w.def_name, count(*) filter (where side = 'a'), count(*) filter (where side = 'd'), to_jsonb(w) from public.guild_war_signups where war_id = w.id;
    delete from public.guild_wars where id = w.id;
  end loop;
end $$;
-- az eredmény: mely harcok indulnak újra, és hány jelentkezővel. Az "uj_allapot" done lesz, amint valaki a két céhből megnyitja a játékot
select l.old_id as regi_harc, l.new_id as uj_harc, l.atk as tamado, l.def as vedo, l.tamadok, l.vedok, g.status as uj_allapot,
       l.old_row #>> '{result,srv}' as szamolta   -- ha van benne dátum: a harcszerver, ha üres: egy játékos gépe
from public.ej_gw_fix_log l left join public.guild_wars g on g.id = l.new_id order by l.at desc;
