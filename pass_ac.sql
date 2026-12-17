-- Éjszakai bérlet + csalásvédelem (futtasd péntek 0:00 előtt, ekkor jár le a csalásvédelmi szünet)
-- A bérlet jutalmai egyszerre is átvehetők ("Minden elért jutalom átvétele"), ilyenkor sok forint és pogácsa jön egyszerre.
-- A csalásvédelem ezért annyi plusz forintot és pogácsát enged, amennyit a mentés óta frissen átvett megállók legfeljebb adhatnak.
-- Más szabály nem változik. Csak olvassa a hős adatait, semmit nem ír át bennük.

create or replace function public.ej_pass_new(d jsonb, old_d jsonb) returns int[]
language plpgsql immutable as $$
declare nc int := 0; oc int := 0; ne int := 0; oe int := 0; p jsonb := d->'pass'; op jsonb := old_d->'pass';
begin
  if p is null or jsonb_typeof(p) <> 'object' then return array[0, 0]; end if;
  if jsonb_typeof(p->'cf') = 'array' then nc := nc + least(jsonb_array_length(p->'cf'), 30); end if;
  if jsonb_typeof(p->'cp') = 'array' then nc := nc + least(jsonb_array_length(p->'cp'), 30); end if;
  ne := least(coalesce(public.ej_num(p->'ex'), 0), 1000)::int;
  if op is not null and jsonb_typeof(op) = 'object' and coalesce(op->>'m', '') = coalesce(p->>'m', '') then
    if jsonb_typeof(op->'cf') = 'array' then oc := oc + jsonb_array_length(op->'cf'); end if;
    if jsonb_typeof(op->'cp') = 'array' then oc := oc + jsonb_array_length(op->'cp'); end if;
    oe := coalesce(public.ej_num(op->'ex'), 0)::int;
  end if;
  return array[greatest(0, nc - oc), greatest(0, ne - oe)];
end $$;

do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public.ej_char_problems(jsonb,integer,jsonb,integer,numeric)'::regprocedure);
  if d like '%ej_pass_new%' then raise notice 'már be van építve'; return; end if;
  n := replace(d, 'if g - og > 25000 + 1600 * lvl + dt * (10 + 4 * lvl) then',
                  'if g - og > 25000 + 1600 * lvl + dt * (10 + 4 * lvl) + ((public.ej_pass_new(d, old_d))[1] * 4 + (public.ej_pass_new(d, old_d))[2] * 2) * (200 + 80 * lvl) then');
  if n = d then raise exception 'ej_char_problems: nem találom a forint-szabályt'; end if;
  d := n;
  n := replace(d, 'if pg - opg > 60 + dt / 45 then',
                  'if pg - opg > 60 + dt / 45 + (public.ej_pass_new(d, old_d))[1] * 10 then');
  if n = d then raise exception 'ej_char_problems: nem találom a pogácsa-szabályt'; end if;
  execute n;
end $$;

-- ellenőrzés: "true"-nak kell állnia
select 'bérlet a csalásvédelemben' as mi, pg_get_functiondef('public.ej_char_problems(jsonb,integer,jsonb,integer,numeric)'::regprocedure) like '%ej_pass_new(d, old_d))[1] * 10%' as rendben;
