-- Céhfejlesztések: legmagasabb szint 30 helyett 80
-- 1) a szerveres fejlesztés (tiszt/vezető) 80-ig enged
-- 2) a csalásvédelem csak 80 fölött jelez gyanúsat
-- A két függvény többi része változatlan marad: csak a határértéket cseréljük benne.
do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public.ej_guild_upgrade(text,text,text)'::regprocedure);
  n := replace(d, 'if l >= 30 then raise exception', 'if l >= 80 then raise exception');
  if n = d then raise exception 'ej_guild_upgrade: nem találom a 30-as határt'; end if;
  execute n;

  d := pg_get_functiondef('public.ej_char_problems(jsonb,integer,jsonb,integer,numeric)'::regprocedure);
  n := replace(d, 'public.ej_num(v) > 30 then out := out || format(''céhfejlesztés', 'public.ej_num(v) > 80 then out := out || format(''céhfejlesztés');
  if n = d then raise exception 'ej_char_problems: nem találom a 30-as határt'; end if;
  execute n;
end $$;

-- ellenőrzés: mindkét sornál "true"-nak kell állnia
select 'ej_guild_upgrade 80' as mi, pg_get_functiondef('public.ej_guild_upgrade(text,text,text)'::regprocedure) like '%if l >= 80 then%' as rendben
union all
select 'ej_char_problems 80', pg_get_functiondef('public.ej_char_problems(jsonb,integer,jsonb,integer,numeric)'::regprocedure) like '%ej_num(v) > 80 then out%';
