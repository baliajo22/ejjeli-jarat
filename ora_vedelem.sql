-- Éjjeli Járat: óraállítás elleni védelem a szerveren
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run. Többször is lefuttatható.
-- A játékosok mentéseihez nem nyúl. Felülvizsgálat alá teszi (suspect = true) azt a hőst, amelyiknél
--   1) egy valódi napon belül 4-nél többször vált napot a játék (szabályosan 1, költözéssel, két géppel legfeljebb 2-3),
--   2) a játszott napok száma több, mint ahány nap 2026. október 1. óta eltelt,
--   3) 100. szint fölött egy valódi nap alatt 60-nál több szintet lép.
create table if not exists public.ej_day_watch (
  char_id text primary key, day date not null, lvl0 int not null, flips int not null default 0
);
alter table public.ej_day_watch enable row level security;          -- csak innen, a Supabase felületéről látható
revoke all on public.ej_day_watch from anon, authenticated;

create or replace function public.ej_day_watch_check() returns trigger
language plpgsql security definer set search_path = public as $$
declare w public.ej_day_watch; d date := (now() at time zone 'Europe/Budapest')::date; why text[] := '{}'; days numeric; oldmax int;
begin
  select * into w from public.ej_day_watch where char_id = new.id for update;
  if not found or w.day <> d then w := row(new.id, d, coalesce(old.level, new.level), 0)::public.ej_day_watch; end if;
  if coalesce(new.data->>'energyDay', '') is distinct from coalesce(old.data->>'energyDay', '') and old.data->>'energyDay' is not null then w.flips := w.flips + 1; end if;
  insert into public.ej_day_watch values (w.char_id, w.day, w.lvl0, w.flips)
    on conflict (char_id) do update set day = excluded.day, lvl0 = excluded.lvl0, flips = excluded.flips;
  if not coalesce(new.suspect, false) then
    days := public.ej_num(new.data #> '{life,days}'); oldmax := d - date '2026-10-01' + 5;
    if w.flips > 4 then why := why || format('túl sok napváltás egy nap alatt: %s', w.flips); end if;
    if days > oldmax then why := why || format('lehetetlen sok játszott nap: %s', days); end if;
    if w.lvl0 >= 100 and new.level - w.lvl0 > 60 then why := why || format('túl sok szint egy nap alatt: %s -> %s', w.lvl0, new.level); end if;
    if array_length(why, 1) > 0 then
      new.suspect := true;
      new.flags := coalesce(new.flags, '[]'::jsonb) || jsonb_build_array(jsonb_build_object('at', now(), 'why', to_jsonb(why)));
    end if;
  end if;
  return new;
end $$;
drop trigger if exists ej_zy_day_watch on public.characters;        -- az ej_check_character után fut (betűrendben)
create trigger ej_zy_day_watch before update of data, level on public.characters
  for each row execute function public.ej_day_watch_check();

-- az eredmény: akiknél már most lehetetlenül sok a játszott nap (ők a következő mentésükkor kerülnek felülvizsgálat alá)
select name, level, suspect, (data #>> '{life,days}') as jatszott_napok, data->>'energyDay' as jatek_szerinti_nap
from public.characters
where public.ej_num(data #> '{life,days}') > (now() at time zone 'Europe/Budapest')::date - date '2026-10-01' + 5
order by public.ej_num(data #> '{life,days}') desc;
