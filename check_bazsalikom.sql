-- Bazsalikom: mikor milyen szinten járt (csak olvas, semmit nem módosít)
with c as (select id, name, level, data, updated_at from public.characters where name ilike '%bazsalikom%')
select * from (
  select 'MOST (szerver)' as honnan, c.name, c.level as szint,
         (c.data->>'xp') as xp, (c.data->>'rev') as rev,
         left(coalesce((c.data->'deep')::text,''),120) as megj, c.updated_at as ido
    from c
  union all
  select 'aréna (támadó)', c.name, (r.data->'a'->>'level')::int, null, null, null, r.created_at
    from public.arena_replay r join c on r.attacker_id = c.id
  union all
  select 'aréna (védő)', c.name, (r.data->'b'->>'level')::int, null, null, null, r.created_at
    from public.arena_replay r join c on r.defender_id = c.id
  union all
  select 'városi főgonosz', c.name, w.level, null, null, null, w.created_at
    from public.world_boss_hits w join c on w.char_id = c.id
  union all
  select 'csalásvédelem (szüneteltetve)', p.name, p.level, null, null, left(p.why::text,120), p.at
    from public.ac_pause_log p join c on p.char_id = c.id
) x
where ido > now() - interval '3 days'
order by ido desc
limit 80;
