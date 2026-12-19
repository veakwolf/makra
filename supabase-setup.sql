-- Makrá: Supabase funkcie (stav z 10.11.2026)
-- Tabuľky (existujúce):
--   makra_steps:  id bigint, day date (unique), steps integer, updated_at timestamptz
--   makra_backup: id integer (pk), data jsonb, updated_at timestamptz
-- Tajný kód sa overuje proti SHA-256 hashu priamo vo funkciách.
-- Skratka "Makrá kroky" volá makra_put_steps s p_secret/p_day/p_steps,
-- appka volá makra_get_steps(secret, since), makra_backup_save(secret, data),
-- makra_backup_load(secret).

create unique index if not exists makra_steps_day_idx on makra_steps(day);

-- Kroky ukladá skratka (p_secret, p_day, p_steps)
create or replace function makra_put_steps(p_secret text, p_day text, p_steps integer)
returns void language plpgsql security definer as $$
begin
  if encode(digest(p_secret, 'sha256'), 'hex') <> 'f58ae899ef154c5cb80d46f976e3676e8137821e211216b1c3099ee4db4bf2f0' then
    raise exception 'zly kod';
  end if;
  insert into makra_steps(day, steps, updated_at) values (p_day::date, p_steps, now())
  on conflict (day) do update set steps = excluded.steps, updated_at = now();
end;
$$;

-- Kroky číta appka (secret, since)
create or replace function makra_get_steps(secret text, since text)
returns table(day text, steps integer) language plpgsql security definer as $$
begin
  if encode(digest(secret, 'sha256'), 'hex') <> 'f58ae899ef154c5cb80d46f976e3676e8137821e211216b1c3099ee4db4bf2f0' then
    raise exception 'zly kod';
  end if;
  return query select s.day::text, s.steps from makra_steps s
    where s.day >= since::date order by s.day;
end;
$$;

-- Zálohu ukladá appka (secret, data)
create or replace function makra_backup_save(secret text, data jsonb)
returns void language plpgsql security definer as $$
begin
  if encode(digest(secret, 'sha256'), 'hex') <> 'f58ae899ef154c5cb80d46f976e3676e8137821e211216b1c3099ee4db4bf2f0' then
    raise exception 'zly kod';
  end if;
  insert into makra_backup(id, data, updated_at) values (1, data, now())
  on conflict (id) do update set data = excluded.data, updated_at = now();
end;
$$;

-- Zálohu číta appka (secret)
create or replace function makra_backup_load(secret text)
returns json language plpgsql security definer as $$
declare rec makra_backup%rowtype;
begin
  if encode(digest(secret, 'sha256'), 'hex') <> 'f58ae899ef154c5cb80d46f976e3676e8137821e211216b1c3099ee4db4bf2f0' then
    raise exception 'zly kod';
  end if;
  select * into rec from makra_backup where id = 1;
  if not found then return null; end if;
  return json_build_object('data', rec.data, 'updated_at', rec.updated_at);
end;
$$;

-- Povoliť volanie cez REST API
grant execute on function makra_put_steps(text, text, integer) to anon;
grant execute on function makra_get_steps(text, text) to anon;
grant execute on function makra_backup_save(text, jsonb) to anon;
grant execute on function makra_backup_load(text) to anon;

-- Tabuľky sú prístupné len cez funkcie vyššie (security definer), nie priamo cez API
alter table makra_steps enable row level security;
alter table makra_backup enable row level security;

-- Pripomienka doplnkov: počet neodškrtnutých doplnkov v daný deň (zo zálohy), volá skratka o 20:00
create or replace function makra_supps_pending(secret text, day text)
returns integer language plpgsql security definer as $$
declare d jsonb; n integer;
begin
  if encode(digest(secret, 'sha256'), 'hex') <> 'f58ae899ef154c5cb80d46f976e3676e8137821e211216b1c3099ee4db4bf2f0' then raise exception 'zly kod'; end if;
  select b.data into d from makra_backup b order by b.updated_at desc limit 1;
  select count(*) into n from jsonb_array_elements(coalesce(d->'supps','[]'::jsonb)) with ordinality e(v,i)
    where coalesce(d->'suppLog'->day->>((i-1)::text),'false') <> 'true';
  return n;
end $$;
grant execute on function makra_supps_pending(text, text) to anon;

-- ===== Aktualizácia 7.12.2026: staršie zálohy (14 dní) + doplnky podľa id =====
create table if not exists makra_backup_hist(day date primary key, data jsonb, updated_at timestamptz default now());
alter table makra_backup_hist enable row level security;

create or replace function makra_backup_save(secret text, data jsonb)
returns void language plpgsql security definer as $$
begin
  if encode(digest(secret, 'sha256'), 'hex') <> 'f58ae899ef154c5cb80d46f976e3676e8137821e211216b1c3099ee4db4bf2f0' then
    raise exception 'zly kod';
  end if;
  insert into makra_backup(id, data, updated_at) values (1, data, now())
  on conflict (id) do update set data = excluded.data, updated_at = now();
  -- denná kópia, posledné uloženie dňa vyhráva; staršie ako 14 dní sa mažú
  insert into makra_backup_hist(day, data, updated_at) values ((now() at time zone 'Europe/Bratislava')::date, data, now())
  on conflict (day) do update set data = excluded.data, updated_at = now();
  delete from makra_backup_hist where day < (now() at time zone 'Europe/Bratislava')::date - 14;
end;
$$;

create or replace function makra_backup_list(secret text)
returns table(day text, updated_at timestamptz) language plpgsql security definer as $$
begin
  if encode(digest(secret, 'sha256'), 'hex') <> 'f58ae899ef154c5cb80d46f976e3676e8137821e211216b1c3099ee4db4bf2f0' then
    raise exception 'zly kod';
  end if;
  return query select h.day::text, h.updated_at from makra_backup_hist h order by h.day desc;
end;
$$;

create or replace function makra_backup_load_day(secret text, p_day text)
returns json language plpgsql security definer as $$
declare rec makra_backup_hist%rowtype;
begin
  if encode(digest(secret, 'sha256'), 'hex') <> 'f58ae899ef154c5cb80d46f976e3676e8137821e211216b1c3099ee4db4bf2f0' then
    raise exception 'zly kod';
  end if;
  select * into rec from makra_backup_hist where day = p_day::date;
  if not found then return null; end if;
  return json_build_object('data', rec.data, 'updated_at', rec.updated_at);
end;
$$;

-- doplnky sa odškrtávajú podľa id (staré dáta podľa poradia)
create or replace function makra_supps_pending(secret text, day text)
returns integer language plpgsql security definer as $$
declare d jsonb; n integer;
begin
  if encode(digest(secret, 'sha256'), 'hex') <> 'f58ae899ef154c5cb80d46f976e3676e8137821e211216b1c3099ee4db4bf2f0' then raise exception 'zly kod'; end if;
  select b.data into d from makra_backup b order by b.updated_at desc limit 1;
  select count(*) into n from jsonb_array_elements(coalesce(d->'supps','[]'::jsonb)) with ordinality e(v,i)
    where coalesce(d->'suppLog'->day->>(coalesce(v->>'id',(i-1)::text)),'false') <> 'true';
  return n;
end $$;

grant execute on function makra_backup_save(text, jsonb) to anon;
grant execute on function makra_backup_list(text) to anon;
grant execute on function makra_backup_load_day(text, text) to anon;
grant execute on function makra_supps_pending(text, text) to anon;

-- ===== Váha z Apple Health =====
create table if not exists makra_weights(day date primary key, kg numeric not null, updated_at timestamptz default now());
alter table makra_weights enable row level security;

-- Váhu ukladá skratka (p_secret, p_day, p_weight); p_weight môže byť aj text "85,9 kg"
create or replace function makra_put_weight(p_secret text, p_day text, p_weight text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare w numeric := round(substring(replace(p_weight, ',', '.') from '[0-9]+\.?[0-9]*')::numeric, 1);
begin
  if encode(digest(p_secret, 'sha256'), 'hex') <> 'f58ae899ef154c5cb80d46f976e3676e8137821e211216b1c3099ee4db4bf2f0' then
    raise exception 'zly kod';
  end if;
  if w is null or w not between 25 and 350 then raise exception 'zla vaha'; end if;
  insert into makra_weights(day, kg, updated_at) values (p_day::date, w, now())
  on conflict (day) do update set kg = excluded.kg, updated_at = now();
end;
$$;

-- Váhu číta appka (secret, since)
create or replace function makra_get_weights(secret text, since text)
returns table(day text, kg numeric) language plpgsql security definer set search_path = public, extensions as $$
begin
  if encode(digest(secret, 'sha256'), 'hex') <> 'f58ae899ef154c5cb80d46f976e3676e8137821e211216b1c3099ee4db4bf2f0' then
    raise exception 'zly kod';
  end if;
  return query select w.day::text, w.kg from makra_weights w where w.day >= since::date order by w.day;
end;
$$;

grant execute on function makra_put_weight(text, text, text) to anon;
grant execute on function makra_get_weights(text, text) to anon;
