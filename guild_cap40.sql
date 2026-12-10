-- Céhlétszám maximum: 40 fő (a Klubhelyiség 18. szintnél éri el). Csak két függvényt cserél, nem töröl és nem módosít adatot, újra is futtatható.
create or replace function public.ej_guild_sync() returns trigger
language plpgsql security definer set search_path = public as $$
declare g jsonb; keep jsonb := '[]'::jsonb; m jsonb; r record; cap int; offs jsonb;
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

create or replace function public.ej_guild_upgrade(leader text, upg text, by_char text) returns json
language plpgsql security definer set search_path = public as $$
#variable_conflict use_variable
declare d jsonb; g jsonb; l int; c numeric; p numeric; t numeric; gp numeric; nm text;
begin
  if upg not in ('kincstar','edzo','klub','fegyver') then raise exception 'EJ_UPG: ismeretlen fejlesztés'; end if;
  if not exists (select 1 from public.characters o where o.id = by_char and o.user_id = auth.uid()) then
    raise exception 'EJ_UPG: ez nem a te hősöd'; end if;
  select data into d from public.characters where id = leader for update;
  g := d->'guild';
  if g is null then raise exception 'EJ_UPG: nincs ilyen céh'; end if;
  if not (coalesce(g->'officers', '[]'::jsonb) ? by_char
          and coalesce(g->'members', '[]'::jsonb) @> jsonb_build_array(jsonb_build_object('cid', by_char))) then
    raise exception 'EJ_UPG: csak tiszt fejleszthet'; end if;
  l := coalesce(public.ej_num(g->'upg'->upg), 0)::int;
  if l >= 30 then raise exception 'EJ_UPG: ez már a legmagasabb szint'; end if;
  if upg = 'klub' and 5 + 2 * l >= 40 then raise exception 'EJ_UPG: a céh már elérte a 40 fős maximumot'; end if;
  c := round(250 * power(l + 1, 2) / 10.0) * 10;          -- ugyanaz, mint a játékban: upgCost
  p := case when l >= 10 then l - 9 else 0 end;            -- upgPog
  t := coalesce(public.ej_num(g->'treasury'), 0); gp := coalesce(public.ej_num(g->'pog'), 0);
  if t < c or gp < p then raise exception 'EJ_UPG: nincs rá elég a kasszában'; end if;
  select name into nm from public.characters where id = by_char;
  g := jsonb_set(g, '{upg}', coalesce(g->'upg', '{}'::jsonb) || jsonb_build_object(upg, l + 1));
  g := g || jsonb_build_object('treasury', t - c, 'pog', gp - p);
  perform set_config('ej.gtouch', '1', true);              -- szerveres frissítés, nem játékos-mentés
  update public.characters set data = jsonb_set(data, '{guild}', g) where id = leader;
  perform set_config('ej.gtouch', '', true);
  insert into public.guild_upg_log(leader_char, gname, upg, lvl, ft, pog, by_char, by_name)
    values (leader, g->>'name', upg, l + 1, c, p, by_char, nm);
  delete from public.guild_upg_log where created_at < now() - interval '3 days';
  return json_build_object('upg', upg, 'lvl', l + 1, 'ft', c, 'pog', p, 'treasury', t - c, 'gpog', gp - p);
end $$;
