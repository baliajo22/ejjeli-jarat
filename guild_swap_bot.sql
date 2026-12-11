-- Teli céhben az újonnan belépő valódi játékos kiszorít egy gépi tagot (és a 40 fős maximum). Csak a belépést kezelő függvényt cseréli, adatot nem töröl, újra futtatható.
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
