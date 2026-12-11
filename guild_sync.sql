-- Éjjeli Járat – céhtagság azonnal (nem kell megvárni, hogy a vezető belépjen)
-- Supabase: SQL Editor -> New query -> illeszd be az egészet -> Run (egyszer kell)
--
-- A céh taglistája a vezető mentésében van. Eddig csak a vezető játéka tudta módosítani, ezért
-- a belépés és a kilépés csak akkor látszott, amikor a vezető legközelebb belépett.
-- Mostantól a szerver tartja karban: a valódi tagok listája mindig a meghívók táblájából jön
-- (elfogadott vagy bent lévő tag), így belépéskor, kilépéskor és kirúgáskor azonnal frissül.

-- 1) a vezető mentésében a valódi tagok listáját a szerver igazítja a meghívókhoz
create or replace function public.ej_guild_sync() returns trigger
language plpgsql security definer set search_path = public as $$
declare g jsonb; keep jsonb := '[]'::jsonb; m jsonb; r record; cap int; offs jsonb; idx int;
begin
  g := new.data->'guild';
  if g is null or jsonb_typeof(g->'members') is distinct from 'array' then return new; end if;
  for m in select value from jsonb_array_elements(g->'members') loop
    if coalesce(m->>'real','false') = 'true' then
      if m->>'cid' is null or m->>'cid' = new.id then continue; end if;
      select c.name, c.cls, c.level into r from public.guild_invites i join public.characters c on c.id = i.to_char
        where i.from_char = new.id and i.to_char = m->>'cid' and i.status in ('accepted','joined') limit 1;
      if not found then continue; end if;                              -- kilépett / kirúgták / másik céhbe ment
      if exists (select 1 from jsonb_array_elements(keep) e where e->>'cid' = m->>'cid') then continue; end if;
      m := m || jsonb_build_object('name', r.name, 'cls', r.cls, 'lvl', r.level);
    end if;
    keep := keep || jsonb_build_array(m);
  end loop;
  cap := least(40, 5 + 2 * coalesce(nullif(g->'upg'->>'klub','')::int, 0));   -- legfeljebb 40 fős céh
  for r in select i.to_char, c.name, c.cls, c.level from public.guild_invites i join public.characters c on c.id = i.to_char
           where i.from_char = new.id and i.status in ('accepted','joined') and i.to_char <> new.id order by i.created_at loop
    if not exists (select 1 from jsonb_array_elements(keep) e where e->>'cid' = r.to_char) and jsonb_array_length(keep) + 1 >= cap then
      -- tele a céh: a legutóbb érkezett gépi tag átadja a helyét az újonnan belépő valódi játékosnak
      idx := (select (t.ord - 1)::int from jsonb_array_elements(keep) with ordinality t(v, ord)
              where coalesce(t.v->>'real','false') <> 'true' order by t.ord desc limit 1);
      if idx is not null then keep := keep - idx; end if;
    end if;
    if not exists (select 1 from jsonb_array_elements(keep) e where e->>'cid' = r.to_char) and jsonb_array_length(keep) + 1 < cap then
      keep := keep || jsonb_build_array(jsonb_build_object('id', 'gm' || substr(md5(r.to_char), 1, 10), 'real', true, 'cid', r.to_char,
        'name', r.name, 'cls', r.cls, 'lvl', r.level, 'since', (extract(epoch from now()) * 1000)::bigint));
    end if;
  end loop;
  offs := coalesce((select jsonb_agg(o.value) from jsonb_array_elements(case when jsonb_typeof(g->'officers') = 'array' then g->'officers' else '[]'::jsonb end) o
           where exists (select 1 from jsonb_array_elements(keep) e where e->>'cid' = o.value #>> '{}')), '[]'::jsonb);
  if keep is distinct from g->'members' then new.data := jsonb_set(new.data, '{guild,members}', keep); end if;
  if g ? 'officers' and offs is distinct from g->'officers' then new.data := jsonb_set(new.data, '{guild,officers}', offs); end if;
  return new;
end $$;
drop trigger if exists ej_guild_sync on public.characters;
create trigger ej_guild_sync before insert or update of data on public.characters
  for each row execute function public.ej_guild_sync();

-- 2) ha egy meghívó állapota változik (elfogad, kilép, kirúgják), a vezető mentése azonnal frissül
create or replace function public.ej_guild_touch() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  perform set_config('ej.gtouch', '1', true);
  update public.characters set data = data where id = coalesce(new.from_char, old.from_char) and data ? 'guild';
  perform set_config('ej.gtouch', '', true);
  return null;
end $$;
drop trigger if exists ej_guild_touch on public.guild_invites;
create trigger ej_guild_touch after insert or update of status or delete on public.guild_invites
  for each row execute function public.ej_guild_touch();

-- 3) a mentés-ellenőrzés ezt a szerveres frissítést ne számolja játékos-mentésnek (különben a következő
--    valódi mentésnél túl rövidnek látná az időt, és gyorsnak jelölné a fejlődést)
create or replace function public.ej_check_character() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  probs text[]; dt numeric; lv int; od jsonb; gp numeric := 0; gg numeric := 0;
begin
  if tg_op = 'UPDATE' and coalesce(current_setting('ej.gtouch', true), '') = '1' then
    new.suspect := old.suspect; new.flags := old.flags; new.checked_at := old.checked_at; new.level := old.level;
    return new;
  end if;
  lv := coalesce(public.ej_num(new.data->'level'), new.level)::int;
  new.level := lv;
  if tg_op = 'INSERT' then
    new.suspect := false; new.flags := '[]'::jsonb;
    probs := public.ej_char_problems(new.data, lv, null, null, 0);
  else
    new.suspect := old.suspect; new.flags := old.flags;
    dt := greatest(1, extract(epoch from (now() - old.checked_at)));
    od := old.data;
    if to_regclass('public.gifts') is not null then
      execute 'select coalesce(sum(pog),0), coalesce(sum(gold),0) from public.gifts where char_id = $1 and claimed_at >= $2 - interval ''10 minutes'''
        into gp, gg using new.id, old.checked_at;
      if gp > 0 or gg > 0 then
        od := jsonb_set(jsonb_set(od, '{pog}', to_jsonb(coalesce(public.ej_num(od->'pog'), 0) + gp)), '{gold}', to_jsonb(coalesce(public.ej_num(od->'gold'), 0) + gg));
      end if;
    end if;
    probs := public.ej_char_problems(new.data, lv, od, old.level, dt);
  end if;
  new.checked_at := now();
  if array_length(probs, 1) > 0 then
    new.suspect := true;
    new.flags := (select coalesce(jsonb_agg(e), '[]'::jsonb) from (
      select e from jsonb_array_elements(coalesce(new.flags, '[]'::jsonb) || jsonb_build_array(jsonb_build_object('at', now(), 'why', to_jsonb(probs)))) e
      offset greatest(0, jsonb_array_length(coalesce(new.flags, '[]'::jsonb)) + 1 - 20)) x);
  end if;
  return new;
end $$;

-- 4) egyszeri rendrakás: akik most is bent vannak (a saját mentésük szerint ennél a vezetőnél),
--    de elveszett a meghívójuk, kapnak egyet; utána minden céh taglistája frissül.
--    Aki már kilépett vagy másik céhben van, kikerül.
insert into public.guild_invites (from_char, from_user, to_char, to_user, guild_name, guild_emblem, leader_name, to_name, status)
select l.id, l.user_id, mc.id, mc.user_id, coalesce(l.data->'guild'->>'name', 'Céh'), l.data->'guild'->>'emblem', l.name, mc.name, 'joined'
from public.characters l
cross join lateral jsonb_array_elements(l.data->'guild'->'members') m
join public.characters mc on mc.id = m.value->>'cid'
where l.data ? 'guild' and coalesce(m.value->>'real','false') = 'true' and mc.id <> l.id
  and mc.data->'memberOf'->>'leaderCid' = l.id
  and not (mc.data ? 'guild' and mc.data->'guild' is not null and jsonb_typeof(mc.data->'guild') = 'object')
on conflict (from_char, to_char) do update set status = 'joined' where public.guild_invites.status not in ('accepted','joined');

select set_config('ej.gtouch', '1', false);
update public.characters set data = data where data ? 'guild' and jsonb_typeof(data->'guild') = 'object';
select set_config('ej.gtouch', '', false);

-- ellenőrzés: céhek és a valódi tagok száma
select name as vezeto, data->'guild'->>'name' as ceh,
  (select count(*) from jsonb_array_elements(data->'guild'->'members') m where m->>'real' = 'true') as valodi_tagok
from public.characters where data ? 'guild' and jsonb_typeof(data->'guild') = 'object' order by 3 desc;
