-- Körlevél: hosszabb üzenetek (500 helyett legfeljebb 2000 karakter)
-- A sima üzenetek beviteli mezője továbbra is 500 karakter, ez csak a körlevelet érinti.
do $$
declare c record;
begin
  for c in select conname from pg_constraint
           where conrelid = 'public.messages'::regclass and contype = 'c'
             and pg_get_constraintdef(oid) ilike '%char_length(body)%'
  loop
    execute format('alter table public.messages drop constraint %I', c.conname);
  end loop;
end $$;
alter table public.messages add constraint messages_body_len check (char_length(body) between 1 and 2000);

-- ellenőrzés: ennek egy sort kell mutatnia (messages_body_len)
select conname, pg_get_constraintdef(oid) from pg_constraint
where conrelid = 'public.messages'::regclass and contype = 'c' and pg_get_constraintdef(oid) ilike '%body%';
