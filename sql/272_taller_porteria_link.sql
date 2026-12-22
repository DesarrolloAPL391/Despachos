-- 272: LINK DE PORTERÍA DEL TALLER (22/12/2026).
--
-- Pedido (22/12): «la portería es la que hace el primer registro inicial de toda la información del vehículo, del
-- conductor, a qué hora, qué fecha y qué horas entró. Eso es súper importante porque ellos por un link tienen que hacer
-- eso para que eso quede dentro de la bitácora».
--
-- Portería del taller NO tiene cuenta del ERP: entra a taller-porteria.html con el usuario y la clave que le crea
-- administración (igual que los proveedores, sql/247): clave con bcrypt, freno de intentos, y la base entrega un código
-- de sesión (30 días, se renueva con el uso; en la base solo queda su huella sha256) que viaja en cada llamada.
-- Todo pasa por las funciones tport_*, que validan ese código por dentro; ninguna tabla se lee directo.
--
--   LLEGADA: el bus (número o placa → la placa y la marca salen del parque automotor), el conductor (cédula → el nombre
--            sale de Gestión Humana o de SONAR; si no está, se escribe), el kilometraje, lo que cuenta el conductor y
--            fotos tomadas en el momento. LA FECHA Y LA HORA LAS PONE EL SERVIDOR (no se pueden escribir).
--   SALIDA:  solo de un bus que el jefe de mantenimiento dejó «listo para salir»: quién se lo lleva, el kilometraje, una
--            observación y fotos. También con la hora del servidor.
--
-- El caso queda en taller_casos (sql/271) con origen PORTERIA y sigue en 🔧 Casos del taller (diagnóstico, orden de
-- trabajo, compras...). Si la hoja de AppSheet trae después ese mismo ingreso, se AMARRA al caso en vez de duplicarlo.
-- Las fotos van al depósito privado 'taller-casos' con un código de un solo uso; solo administración las ve.
-- Las cuentas de portería las crea, les cambia la clave y las desactiva solo administración (tport_admin_*).

set lock_timeout = '5s';

-- ---------------------------------------------------------------------------
-- 1) Tablas
-- ---------------------------------------------------------------------------
alter table public.taller_casos drop constraint if exists taller_casos_origen_check;
alter table public.taller_casos add constraint taller_casos_origen_check check (origen in ('HOJA', 'ERP', 'PORTERIA'));
alter table public.taller_casos add column if not exists conductor_cedula text;   -- quién lo trae (si dio la cédula)
alter table public.taller_casos add column if not exists salida_cedula text;      -- quién se lo lleva

create table if not exists public.taller_porteros (
  id                bigint generated always as identity primary key,
  usuario           text not null,
  clave_hash        text not null,
  nombre            text not null,
  activo            boolean not null default true,
  debe_cambiar      boolean not null default true,
  creado_en         timestamptz not null default now(),
  creado_por        text,
  clave_cambiada_en timestamptz,
  ultimo_ingreso    timestamptz
);
create unique index if not exists taller_porteros_usuario on public.taller_porteros (lower(usuario));

create table if not exists public.taller_porteria_sesiones (
  token_hash  text primary key,
  portero_id  bigint not null references public.taller_porteros (id),
  creada_en   timestamptz not null default now(),
  ultima_en   timestamptz not null default now(),
  vence_en    timestamptz not null,
  ip          text,
  ua          text,
  cerrada_en  timestamptz
);
create index if not exists taller_porteria_sesiones_portero on public.taller_porteria_sesiones (portero_id);

-- Cada intento de ingreso (bien o mal) y cada consulta de cédula: auditoría y freno.
create table if not exists public.taller_porteria_accesos (
  id          bigint generated always as identity primary key,
  en          timestamptz not null default now(),
  usuario     text,
  portero_id  bigint,
  ok          boolean not null,
  motivo      text,                 -- INGRESO | CLAVE | NO_EXISTE | INACTIVO | CEDULA
  ip          text,
  ua          text
);
create index if not exists taller_porteria_accesos_usuario on public.taller_porteria_accesos (lower(usuario), en desc);
create index if not exists taller_porteria_accesos_ip on public.taller_porteria_accesos (ip, en desc);
create index if not exists taller_porteria_accesos_portero on public.taller_porteria_accesos (portero_id, motivo, en desc);

-- Cada foto: primero es un código de un solo uso para subirla (vence en 2 horas); al registrar la llegada o la salida
-- queda amarrada al caso (caso_id + usado_en). Una foto subida que nunca se registra no queda en ningún caso.
create table if not exists public.taller_casos_fotos (
  id          uuid primary key default gen_random_uuid(),
  etapa       text not null check (etapa in ('LLEGADA', 'SALIDA')),
  path        text not null,
  portero_id  bigint references public.taller_porteros (id),
  caso_id     bigint references public.taller_casos (id) on delete cascade,
  ip          text,
  creado_en   timestamptz not null default now(),
  vence_en    timestamptz not null default now() + interval '2 hours',
  usado_en    timestamptz
);
create index if not exists taller_casos_fotos_caso on public.taller_casos_fotos (caso_id);
create index if not exists taller_casos_fotos_portero on public.taller_casos_fotos (portero_id, creado_en desc);

alter table public.taller_porteros enable row level security;
alter table public.taller_porteria_sesiones enable row level security;
alter table public.taller_porteria_accesos enable row level security;
alter table public.taller_casos_fotos enable row level security;
revoke all on public.taller_porteros, public.taller_porteria_sesiones, public.taller_porteria_accesos, public.taller_casos_fotos
  from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2) El depósito de fotos
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('taller-casos', 'taller-casos', false, 2097152, array['image/jpeg'])
on conflict (id) do nothing;

-- ¿El código de subida sirve? (la regla del almacenamiento lo pregunta como anon: solo responde sí o no)
create or replace function public.tport_foto_ok(p_etapa text, p_id text)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (select 1 from public.taller_casos_fotos f
                  where f.id::text = p_id and lower(f.etapa) = p_etapa and f.usado_en is null and f.vence_en > now());
$$;
revoke all on function public.tport_foto_ok(text, text) from public;
grant execute on function public.tport_foto_ok(text, text) to anon, authenticated;

-- Quién VE las fotos en el ERP: quien trabaja los casos del taller (hoy administración, _tcaso_puede de sql/271).
create or replace function public.es_tcaso_ve()
returns boolean language sql stable security definer set search_path to 'public'
as $$ select public._tcaso_puede() $$;
revoke all on function public.es_tcaso_ve() from public, anon;
grant execute on function public.es_tcaso_ve() to authenticated;

-- Subir: solo con un código vigente, un archivo por código, nombre fijo (no se puede reemplazar: no hay regla de update).
drop policy if exists tport_fotos_ins on storage.objects;
create policy tport_fotos_ins on storage.objects for insert to anon
  with check (bucket_id = 'taller-casos'
              and name ~ '^(llegada|salida)/[0-9a-f-]{36}\.jpg$'
              and public.tport_foto_ok(split_part(name, '/', 1), split_part(split_part(name, '/', 2), '.', 1)));
drop policy if exists tport_fotos_sel on storage.objects;
create policy tport_fotos_sel on storage.objects for select to authenticated
  using (bucket_id = 'taller-casos' and (select public.es_tcaso_ve()));

-- ---------------------------------------------------------------------------
-- 3) Ayudas internas (nadie las llama desde afuera)
-- ---------------------------------------------------------------------------
-- La sesión de portería: devuelve la cuenta o nada. Renueva el vencimiento (30 días sin uso).
create or replace function public._tport_sesion(p_token text, out s_id bigint, out s_nombre text, out s_debe boolean)
language plpgsql volatile security definer set search_path to 'public'
as $$
begin
  if coalesce(length(p_token), 0) <> 64 then return; end if;
  update public.taller_porteria_sesiones s
     set ultima_en = now(), vence_en = now() + interval '30 days'
    from public.taller_porteros u
   where s.token_hash = public._prov_hash(p_token) and s.cerrada_en is null and s.vence_en > now()
     and u.id = s.portero_id and u.activo
  returning u.id, u.nombre, u.debe_cambiar into s_id, s_nombre, s_debe;
end $$;

-- El nombre del conductor por la cédula: primero Gestión Humana (conductor ACTIVO), si no, SONAR (habilitado). Solo el nombre.
create or replace function public._tport_por_cedula(p_ced text)
returns text language sql stable security definer set search_path to 'public'
as $$
  select coalesce(
    (select btrim(pf.nombre) from public.perfilsociodemografico pf
      where regexp_replace(coalesce(pf.cedula, ''), '\D', '', 'g') = p_ced and pf.estado = 'ACTIVO' and pf.cargo = 'CONDUCTOR'
        and nullif(btrim(pf.nombre), '') is not null
      limit 1),
    (select btrim(c.nombre) from public.conductores_sonar c
      where regexp_replace(coalesce(c.cedula, ''), '\D', '', 'g') = p_ced and c.status = 'ENABLED' and nullif(btrim(c.nombre), '') is not null
      order by c.sincronizado_en desc nulls last limit 1));
$$;

-- Quién anotó (va en llegada / salida del caso, como la firma del ERP)
create or replace function public._tport_firma(p_id bigint, p_nombre text)
returns jsonb language sql stable as $$
  select jsonb_build_object('portero', p_id, 'nombre', 'Portería · ' || coalesce(p_nombre, ''), 'en', now());
$$;

-- El bus por número o placa: exacto. Si no, los que terminan en esos números (para que escoja).
create or replace function public._tport_bus(p_txt text, out o_movil text, out o_placa text, out o_marca text, out o_estado text)
language plpgsql stable security definer set search_path to 'public'
as $$
declare t text := regexp_replace(upper(coalesce(p_txt, '')), '[^A-Z0-9]', '', 'g');
begin
  if t = '' then return; end if;
  select btrim(p.numero_interno), nullif(btrim(p.placa), ''), nullif(btrim(p.marca), ''), coalesce(p.estado, 'Activo')
    into o_movil, o_placa, o_marca, o_estado
    from public.parque_automotor p
   where regexp_replace(upper(coalesce(p.numero_interno, '')), '[^A-Z0-9]', '', 'g') = t
      or regexp_replace(upper(coalesce(p.placa, '')), '[^A-Z0-9]', '', 'g') = t
   order by (coalesce(p.estado, 'Activo') <> 'Desvinculado') desc,
            (regexp_replace(upper(coalesce(p.numero_interno, '')), '[^A-Z0-9]', '', 'g') = t) desc, p.id
   limit 1;
end $$;

-- Las fotos que portería manda con el registro: deben ser códigos suyos, de esa etapa, sin usar y ya subidas.
-- Devuelve cuántas son, o -1 si alguna no sirve.
create or replace function public._tport_fotos_validas(p_portero bigint, p_etapa text, p_fotos jsonb)
returns int language plpgsql stable security definer set search_path to 'public'
as $$
declare n int; v_ok int;
begin
  if p_fotos is null or jsonb_typeof(p_fotos) = 'null' then return 0; end if;
  if jsonb_typeof(p_fotos) <> 'array' then return -1; end if;
  select count(distinct x) into n from jsonb_array_elements_text(p_fotos) x;
  if n = 0 then return 0; end if;
  if n > 8 or exists (select 1 from jsonb_array_elements_text(p_fotos) x where x !~ '^[0-9a-f-]{36}$') then return -1; end if;
  select count(1) into v_ok
    from public.taller_casos_fotos f
   where f.id::text in (select distinct x from jsonb_array_elements_text(p_fotos) x)
     and f.portero_id = p_portero and f.etapa = p_etapa and f.usado_en is null
     and exists (select 1 from storage.objects o where o.bucket_id = 'taller-casos' and o.name = f.path);
  return case when v_ok = n then n else -1 end;
end $$;

do $do$
declare f text;
begin
  foreach f in array array['public._tport_sesion(text)', 'public._tport_por_cedula(text)', 'public._tport_firma(bigint,text)',
    'public._tport_bus(text)', 'public._tport_fotos_validas(bigint,text,jsonb)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $do$;

-- ---------------------------------------------------------------------------
-- 4) Entrar, cambiar la clave y salir
-- ---------------------------------------------------------------------------
create or replace function public.tport_login(p_usuario text, p_clave text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare
  v_usr text := lower(btrim(coalesce(p_usuario, '')));
  v_ip text := public._prov_ip(); v_ua text := public._prov_ua();
  u record; v_tok text;
begin
  if v_usr = '' or coalesce(p_clave, '') = '' or length(v_usr) > 80 or length(p_clave) > 100 then
    return jsonb_build_object('ok', false, 'error', 'Escriba el usuario y la clave.');
  end if;
  -- Freno: 5 fallos del mismo usuario en 15 minutos, o 20 de la misma conexión en una hora.
  if (select count(1) from public.taller_porteria_accesos where lower(usuario) = v_usr and not ok and en > now() - interval '15 minutes') >= 5 then
    return jsonb_build_object('ok', false, 'error', 'Demasiados intentos fallidos. Espere 15 minutos e inténtelo otra vez.');
  end if;
  if v_ip is not null and (select count(1) from public.taller_porteria_accesos where ip = v_ip and not ok and en > now() - interval '1 hour') >= 20 then
    return jsonb_build_object('ok', false, 'error', 'Demasiados intentos fallidos desde esta conexión. Espere una hora.');
  end if;
  select id, clave_hash, activo, debe_cambiar, nombre into u from public.taller_porteros where lower(usuario) = v_usr;
  if not found then
    perform extensions.crypt(p_clave, extensions.gen_salt('bf', 10));   -- tarda lo mismo: no delata qué usuarios existen
    insert into public.taller_porteria_accesos (usuario, ok, motivo, ip, ua) values (v_usr, false, 'NO_EXISTE', v_ip, v_ua);
    return jsonb_build_object('ok', false, 'error', 'Usuario o clave incorrectos.');
  end if;
  if u.clave_hash <> extensions.crypt(p_clave, u.clave_hash) then
    insert into public.taller_porteria_accesos (usuario, portero_id, ok, motivo, ip, ua) values (v_usr, u.id, false, 'CLAVE', v_ip, v_ua);
    return jsonb_build_object('ok', false, 'error', 'Usuario o clave incorrectos.');
  end if;
  if not u.activo then
    insert into public.taller_porteria_accesos (usuario, portero_id, ok, motivo, ip, ua) values (v_usr, u.id, false, 'INACTIVO', v_ip, v_ua);
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no está activa. Comuníquese con administración.');
  end if;
  v_tok := encode(extensions.gen_random_bytes(32), 'hex');
  insert into public.taller_porteria_sesiones (token_hash, portero_id, vence_en, ip, ua)
  values (public._prov_hash(v_tok), u.id, now() + interval '30 days', v_ip, v_ua);
  update public.taller_porteros set ultimo_ingreso = now() where id = u.id;
  insert into public.taller_porteria_accesos (usuario, portero_id, ok, motivo, ip, ua) values (v_usr, u.id, true, 'INGRESO', v_ip, v_ua);
  return jsonb_build_object('ok', true, 'token', v_tok, 'debe_cambiar', u.debe_cambiar, 'nombre', u.nombre);
end $$;

-- La clave nueva: 8 a 72 caracteres, con letras y números, distinta del usuario y de la actual.
create or replace function public.tport_cambiar_clave(p_token text, p_actual text, p_nueva text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare s record; v_hash text; v_usr text;
begin
  select * into s from public._tport_sesion(p_token);
  if s.s_id is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Su sesión terminó. Vuelva a ingresar.'); end if;
  select clave_hash, lower(usuario) into v_hash, v_usr from public.taller_porteros where id = s.s_id;
  if v_hash <> extensions.crypt(coalesce(p_actual, ''), v_hash) then
    return jsonb_build_object('ok', false, 'error', 'La clave actual no es correcta.');
  end if;
  if length(coalesce(p_nueva, '')) not between 8 and 72 or p_nueva !~ '[A-Za-z]' or p_nueva !~ '[0-9]' then
    return jsonb_build_object('ok', false, 'error', 'La clave nueva debe tener al menos 8 caracteres, con letras y números.');
  end if;
  if lower(p_nueva) = v_usr or p_nueva = p_actual then
    return jsonb_build_object('ok', false, 'error', 'La clave nueva debe ser distinta del usuario y de la clave actual.');
  end if;
  update public.taller_porteros
     set clave_hash = extensions.crypt(p_nueva, extensions.gen_salt('bf', 10)), debe_cambiar = false, clave_cambiada_en = now()
   where id = s.s_id;
  update public.taller_porteria_sesiones set cerrada_en = now()
   where portero_id = s.s_id and cerrada_en is null and token_hash <> public._prov_hash(p_token);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.tport_salir(p_token text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
begin
  if coalesce(length(p_token), 0) = 64 then
    update public.taller_porteria_sesiones set cerrada_en = now() where token_hash = public._prov_hash(p_token) and cerrada_en is null;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 5) Lo que hace portería
-- ---------------------------------------------------------------------------
-- Inicio: quién es, la hora del servidor, los buses que están en el taller y lo de hoy. Antes trae las llegadas nuevas
-- de la hoja (si el taller todavía la usa), para que portería vea todo lo que hay adentro.
create or replace function public.tport_inicio(p_token text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare s record; v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  select * into s from public._tport_sesion(p_token);
  if s.s_id is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Su sesión terminó. Vuelva a ingresar.'); end if;
  perform public._tcaso_desde_hoja();
  return jsonb_build_object('ok', true, 'debe_cambiar', s.s_debe, 'nombre', s.s_nombre, 'ahora', now(), 'hoy', v_hoy,
    'usuario', (select usuario from public.taller_porteros where id = s.s_id),
    'adentro', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'movil', c.movil, 'placa', c.placa, 'llegada_en', c.llegada_en,
                   'etapa', public._tcaso_etapa(c), 'estimada', c.salida_estimada, 'origen', c.origen)
                   order by (c.listo is not null) desc, c.llegada_en)
                 from public.taller_casos c where c.salida_en is null), '[]'::jsonb),
    'hoy_mov', coalesce((select jsonb_agg(m order by (m->>'en')::timestamptz desc) from (
                   select jsonb_build_object('id', c.id, 'movil', c.movil, 'placa', c.placa, 'que', 'LLEGADA', 'en', c.llegada_en,
                          'por', coalesce(c.llegada->>'nombre', ''), 'mio', (c.llegada->>'portero') = s.s_id::text) m
                     from public.taller_casos c where (c.llegada_en at time zone 'America/Bogota')::date = v_hoy
                   union all
                   select jsonb_build_object('id', c.id, 'movil', c.movil, 'placa', c.placa, 'que', 'SALIDA', 'en', c.salida_en,
                          'por', coalesce(c.salida->>'nombre', ''), 'mio', (c.salida->>'portero') = s.s_id::text)
                     from public.taller_casos c where c.salida_en is not null and (c.salida_en at time zone 'America/Bogota')::date = v_hoy
                   limit 200) z), '[]'::jsonb));
end $$;

-- El bus que escriben (número o placa): la placa y la marca del parque, si ya está en el taller y, si no lo encuentra,
-- los buses cuyo número termina en lo que escribió (para que escoja).
create or replace function public.tport_bus(p_token text, p_texto text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare s record; b record; c public.taller_casos; t text := regexp_replace(upper(coalesce(p_texto, '')), '[^A-Z0-9]', '', 'g');
begin
  select * into s from public._tport_sesion(p_token);
  if s.s_id is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Su sesión terminó. Vuelva a ingresar.'); end if;
  if length(t) < 1 or length(t) > 10 then return jsonb_build_object('ok', false, 'error', 'Escriba el número del bus o la placa.'); end if;
  select * into b from public._tport_bus(t);
  if b.o_movil is null then
    return jsonb_build_object('ok', false, 'error', 'Ese bus no está en el parque automotor. Revise el número o escriba la placa.',
      'parecidos', coalesce((select jsonb_agg(jsonb_build_array(btrim(p.numero_interno), p.placa) order by p.numero_interno)
                               from (select numero_interno, placa from public.parque_automotor
                                      where coalesce(estado, 'Activo') <> 'Desvinculado' and t ~ '^\d{2,}$'
                                        and regexp_replace(upper(coalesce(numero_interno, '')), '[^A-Z0-9]', '', 'g') like '%' || t
                                      order by numero_interno limit 6) p), '[]'::jsonb));
  end if;
  if b.o_estado = 'Desvinculado' then
    return jsonb_build_object('ok', false, 'error', format('El bus %s está desvinculado en el parque automotor. Avísele a administración.', b.o_movil));
  end if;
  select * into c from public.taller_casos where movil = b.o_movil and salida_en is null order by id limit 1;
  return jsonb_build_object('ok', true, 'movil', b.o_movil, 'placa', b.o_placa, 'marca', b.o_marca,
    'km_ultimo', (select greatest(max(km), max(salida_km)) from public.taller_casos where movil = b.o_movil),
    'adentro', case when c.id is not null then jsonb_build_object('id', c.id, 'llegada_en', c.llegada_en, 'etapa', public._tcaso_etapa(c),
                    'origen', c.origen, 'km', c.km, 'listo', c.listo is not null) end);
end $$;

-- El nombre del conductor por la cédula (solo el nombre). Freno: 60 consultas por hora por cuenta.
create or replace function public.tport_conductor(p_token text, p_cedula text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare s record; v_ced text := regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g'); v_nom text;
begin
  select * into s from public._tport_sesion(p_token);
  if s.s_id is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Su sesión terminó. Vuelva a ingresar.'); end if;
  if length(v_ced) not between 5 and 12 then return jsonb_build_object('ok', false, 'error', 'Escriba la cédula completa (solo números).'); end if;
  if (select count(1) from public.taller_porteria_accesos where portero_id = s.s_id and motivo = 'CEDULA' and en > now() - interval '1 hour') >= 60 then
    return jsonb_build_object('ok', false, 'error', 'Demasiadas consultas de cédula en una hora. Escriba el nombre a mano.');
  end if;
  insert into public.taller_porteria_accesos (usuario, portero_id, ok, motivo, ip, ua)
  values ((select usuario from public.taller_porteros where id = s.s_id), s.s_id, true, 'CEDULA', public._prov_ip(), null);
  v_nom := public._tport_por_cedula(v_ced);
  if v_nom is null then
    return jsonb_build_object('ok', false, 'no_esta', true, 'error', 'Esa cédula no está entre los conductores activos. Revísela o escriba el nombre.');
  end if;
  return jsonb_build_object('ok', true, 'nombre', v_nom);
end $$;

-- El código para subir UNA foto. Freno: 40 por hora por cuenta.
create or replace function public.tport_foto(p_token text, p_etapa text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare s record; v_et text := upper(btrim(coalesce(p_etapa, ''))); v_id uuid := gen_random_uuid(); v_path text;
begin
  select * into s from public._tport_sesion(p_token);
  if s.s_id is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Su sesión terminó. Vuelva a ingresar.'); end if;
  if v_et not in ('LLEGADA', 'SALIDA') then return jsonb_build_object('ok', false, 'error', 'Foto inválida.'); end if;
  if (select count(1) from public.taller_casos_fotos where portero_id = s.s_id and creado_en > now() - interval '1 hour') >= 40 then
    return jsonb_build_object('ok', false, 'error', 'Demasiadas fotos en una hora. Espere un momento.');
  end if;
  v_path := lower(v_et) || '/' || v_id || '.jpg';
  insert into public.taller_casos_fotos (id, etapa, path, portero_id, ip) values (v_id, v_et, v_path, s.s_id, public._prov_ip());
  return jsonb_build_object('ok', true, 'id', v_id, 'path', v_path);
end $$;

-- REGISTRAR LA LLEGADA. p: {movil, cedula, conductor, km, km_ok, relato, hace_min, fotos: [id...]}.
-- La hora la pone el servidor: now(). Si el bus entró hace un rato y portería lo registra después, escoge «hace N minutos»
-- (máximo 120): la llegada queda a esa hora y la hora real del registro queda aparte (llegada.en), a la vista en el ERP.
create or replace function public.tport_llegada(p_token text, p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare
  s record; b record; c public.taller_casos; d jsonb := coalesce(p, '{}'::jsonb);
  v_ced text; v_nom text; v_km bigint; v_ult bigint; v_rel text; n_fotos int; v_hace int := 0;
begin
  select * into s from public._tport_sesion(p_token);
  if s.s_id is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Su sesión terminó. Vuelva a ingresar.'); end if;
  if s.s_debe then return jsonb_build_object('ok', false, 'error', 'Primero cambie la clave temporal.'); end if;
  if jsonb_typeof(d) <> 'object' then return jsonb_build_object('ok', false, 'error', 'Datos inválidos.'); end if;

  select * into b from public._tport_bus(d->>'movil');
  if b.o_movil is null then return jsonb_build_object('ok', false, 'error', 'Ese bus no está en el parque automotor.'); end if;
  if b.o_estado = 'Desvinculado' then return jsonb_build_object('ok', false, 'error', 'Ese bus está desvinculado en el parque automotor.'); end if;

  v_ced := nullif(regexp_replace(coalesce(d->>'cedula', ''), '\D', '', 'g'), '');
  if v_ced is not null and length(v_ced) not between 5 and 12 then
    return jsonb_build_object('ok', false, 'error', 'La cédula del conductor no está completa.');
  end if;
  if v_ced is not null then v_nom := public._tport_por_cedula(v_ced); end if;   -- si está en la base, manda ese nombre
  v_nom := coalesce(v_nom, nullif(regexp_replace(btrim(coalesce(d->>'conductor', '')), '\s+', ' ', 'g'), ''));
  if v_nom is null or length(v_nom) < 3 or length(v_nom) > 120 then
    return jsonb_build_object('ok', false, 'error', 'Escriba quién trae el bus (la cédula o el nombre).');
  end if;

  v_km := public._tcaso_num(d->>'km');
  if v_km is null or v_km < 1 or v_km > 2000000 then return jsonb_build_object('ok', false, 'error', 'Escriba el kilometraje del bus.'); end if;
  v_rel := btrim(coalesce(d->>'relato', ''));
  if length(v_rel) < 3 or length(v_rel) > 1000 then return jsonb_build_object('ok', false, 'error', 'Escriba qué cuenta el conductor (qué le pasa al bus).'); end if;
  if coalesce(d->>'hace_min', '') <> '' then
    if d->>'hace_min' !~ '^\d{1,3}$' or (d->>'hace_min')::int > 120 then
      return jsonb_build_object('ok', false, 'error', 'La hora de entrada puede ser máximo 2 horas antes de registrarla.');
    end if;
    v_hace := (d->>'hace_min')::int;
  end if;
  n_fotos := public._tport_fotos_validas(s.s_id, 'LLEGADA', d->'fotos');
  if n_fotos < 0 then return jsonb_build_object('ok', false, 'error', 'Una de las fotos no terminó de subir. Quítela y tómela otra vez.'); end if;

  perform pg_advisory_xact_lock(hashtext('taller_casos_bus:' || b.o_movil));
  select * into c from public.taller_casos where movil = b.o_movil and salida_en is null order by id limit 1;
  if c.id is not null then
    -- la misma cuenta lo acaba de registrar (se fue la señal y lo mandó otra vez): se devuelve ese mismo
    if c.origen = 'PORTERIA' and (c.llegada->>'portero') = s.s_id::text and (c.llegada->>'en')::timestamptz > now() - interval '5 minutes' then
      return jsonb_build_object('ok', true, 'repetido', true, 'id', c.id, 'movil', c.movil, 'placa', c.placa, 'en', c.llegada_en, 'fotos', c.fotos);
    end if;
    return jsonb_build_object('ok', false, 'error', format('El bus %s ya está en el taller (entró el %s). Para registrar otra llegada, primero se registra su salida.',
      c.movil, to_char(c.llegada_en at time zone 'America/Bogota', 'DD/MM/YYYY "a las" FMHH12:MI ')
               || case when extract(hour from c.llegada_en at time zone 'America/Bogota') < 12 then 'a. m.' else 'p. m.' end));
  end if;

  -- el kilometraje no debería bajar: si es menor que el último que se anotó del bus, se pide confirmar
  select greatest(max(km), max(salida_km)) into v_ult from public.taller_casos where movil = b.o_movil;
  if v_ult is not null and v_km < v_ult and coalesce(d->>'km_ok', '') <> 'true' then
    return jsonb_build_object('ok', false, 'km_bajo', v_ult,
      'error', format('El kilometraje (%s) es menor que el último que se anotó de este bus (%s). Revíselo.',
                      replace(to_char(v_km, 'FM999,999,999'), ',', '.'), replace(to_char(v_ult, 'FM999,999,999'), ',', '.')));
  end if;

  insert into public.taller_casos (origen, movil, placa, conductor, conductor_cedula, km, relato, fotos, llegada_en, llegada)
  values ('PORTERIA', b.o_movil, b.o_placa, v_nom, v_ced, v_km, v_rel, n_fotos, now() - make_interval(mins => v_hace),
          public._tport_firma(s.s_id, s.s_nombre))
  returning * into c;
  if n_fotos > 0 then
    update public.taller_casos_fotos set caso_id = c.id, usado_en = now()
     where id::text in (select distinct x from jsonb_array_elements_text(d->'fotos') x) and portero_id = s.s_id and usado_en is null;
  end if;
  return jsonb_build_object('ok', true, 'id', c.id, 'movil', c.movil, 'placa', c.placa, 'conductor', c.conductor, 'en', c.llegada_en,
    'registrado', c.llegada->'en', 'fotos', n_fotos);
exception when invalid_text_representation then
  return jsonb_build_object('ok', false, 'error', 'Datos inválidos.');
end $$;

-- REGISTRAR LA SALIDA (solo si el jefe lo dejó listo). p: {caso, cedula, conductor, km, obs, fotos: [id...]}. Hora = now().
create or replace function public.tport_salida(p_token text, p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare
  s record; c public.taller_casos; d jsonb := coalesce(p, '{}'::jsonb);
  v_id bigint; v_ced text; v_nom text; v_km bigint; v_obs text; n_fotos int;
begin
  select * into s from public._tport_sesion(p_token);
  if s.s_id is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Su sesión terminó. Vuelva a ingresar.'); end if;
  if s.s_debe then return jsonb_build_object('ok', false, 'error', 'Primero cambie la clave temporal.'); end if;
  if jsonb_typeof(d) <> 'object' then return jsonb_build_object('ok', false, 'error', 'Datos inválidos.'); end if;
  if coalesce(d->>'caso', '') !~ '^\d{1,15}$' then return jsonb_build_object('ok', false, 'error', 'Escoja el bus que sale.'); end if;
  v_id := (d->>'caso')::bigint;

  select * into c from public.taller_casos where id = v_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'No se encontró ese bus en el taller.'); end if;
  if c.salida_en is not null then
    if (c.salida->>'portero') = s.s_id::text and c.salida_en > now() - interval '5 minutes' then
      return jsonb_build_object('ok', true, 'repetido', true, 'id', c.id, 'movil', c.movil, 'placa', c.placa, 'en', c.salida_en);
    end if;
    return jsonb_build_object('ok', false, 'error', format('El bus %s ya tiene registrada la salida.', c.movil));
  end if;
  if c.listo is null then
    return jsonb_build_object('ok', false, 'no_listo', true,
      'error', format('El bus %s todavía no está listo para salir: el jefe de mantenimiento no lo ha entregado. Llámelo antes de dejarlo salir.', c.movil));
  end if;

  v_ced := nullif(regexp_replace(coalesce(d->>'cedula', ''), '\D', '', 'g'), '');
  if v_ced is not null and length(v_ced) not between 5 and 12 then
    return jsonb_build_object('ok', false, 'error', 'La cédula del conductor no está completa.');
  end if;
  if v_ced is not null then v_nom := public._tport_por_cedula(v_ced); end if;
  v_nom := coalesce(v_nom, nullif(regexp_replace(btrim(coalesce(d->>'conductor', '')), '\s+', ' ', 'g'), ''));
  if v_nom is null or length(v_nom) < 3 or length(v_nom) > 120 then
    return jsonb_build_object('ok', false, 'error', 'Escriba quién se lleva el bus (la cédula o el nombre).');
  end if;
  v_km := public._tcaso_num(d->>'km');
  if v_km is null or v_km < 1 or v_km > 2000000 then return jsonb_build_object('ok', false, 'error', 'Escriba el kilometraje del bus.'); end if;
  if c.km is not null and v_km < c.km then
    return jsonb_build_object('ok', false, 'error', format('El kilometraje no puede ser menor que el de la llegada (%s).',
      replace(to_char(c.km, 'FM999,999,999'), ',', '.')));
  end if;
  v_obs := nullif(btrim(coalesce(d->>'obs', '')), '');
  if length(v_obs) > 500 then return jsonb_build_object('ok', false, 'error', 'La observación es muy larga (máximo 500 letras).'); end if;
  n_fotos := public._tport_fotos_validas(s.s_id, 'SALIDA', d->'fotos');
  if n_fotos < 0 then return jsonb_build_object('ok', false, 'error', 'Una de las fotos no terminó de subir. Quítela y tómela otra vez.'); end if;

  update public.taller_casos
     set salida_en = now(), salida_conductor = v_nom, salida_cedula = v_ced, salida_km = v_km, salida_obs = v_obs,
         salida = public._tport_firma(s.s_id, s.s_nombre), actualizado_en = now()
   where id = c.id returning * into c;
  if n_fotos > 0 then
    update public.taller_casos_fotos set caso_id = c.id, usado_en = now()
     where id::text in (select distinct x from jsonb_array_elements_text(d->'fotos') x) and portero_id = s.s_id and usado_en is null;
  end if;
  return jsonb_build_object('ok', true, 'id', c.id, 'movil', c.movil, 'placa', c.placa, 'conductor', v_nom, 'en', c.salida_en, 'fotos', n_fotos);
end $$;

-- ---------------------------------------------------------------------------
-- 6) Administración: las cuentas de portería (solo administración)
-- ---------------------------------------------------------------------------
create or replace function public.tport_admin_listar()
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $$
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  return jsonb_build_object('ok', true,
    'porteros', coalesce((select jsonb_agg(jsonb_build_object('id', u.id, 'usuario', u.usuario, 'nombre', u.nombre, 'activo', u.activo,
                   'debe_cambiar', u.debe_cambiar, 'creado_en', u.creado_en, 'ultimo_ingreso', u.ultimo_ingreso,
                   'llegadas_30', (select count(1) from public.taller_casos c where c.llegada->>'portero' = u.id::text and c.llegada_en > now() - interval '30 days'),
                   'salidas_30', (select count(1) from public.taller_casos c where c.salida->>'portero' = u.id::text and c.salida_en > now() - interval '30 days'))
                   order by u.activo desc, u.nombre) from public.taller_porteros u), '[]'::jsonb),
    'accesos', coalesce((select jsonb_agg(jsonb_build_object('en', a.en, 'usuario', a.usuario, 'ok', a.ok, 'motivo', a.motivo) order by a.en desc)
                 from (select * from public.taller_porteria_accesos where motivo <> 'CEDULA' order by en desc limit 30) a), '[]'::jsonb));
end $$;

create or replace function public.tport_admin_crear(p_usuario text, p_nombre text, p_clave text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare v_usr text := lower(btrim(coalesce(p_usuario, ''))); v_nom text := regexp_replace(btrim(coalesce(p_nombre, '')), '\s+', ' ', 'g');
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  if v_usr !~ '^[a-z0-9._@-]{4,60}$' then
    return jsonb_build_object('ok', false, 'error', 'El usuario: de 4 a 60 letras sin tildes, números, punto, guion o @, sin espacios.');
  end if;
  if length(v_nom) not between 3 and 80 then return jsonb_build_object('ok', false, 'error', 'Escriba el nombre de quien está en portería.'); end if;
  if length(coalesce(p_clave, '')) not between 8 and 72 or p_clave !~ '[A-Za-z]' or p_clave !~ '[0-9]' then
    return jsonb_build_object('ok', false, 'error', 'La clave temporal: al menos 8 caracteres, con letras y números.');
  end if;
  if exists (select 1 from public.taller_porteros where lower(usuario) = v_usr) then
    return jsonb_build_object('ok', false, 'error', 'Ese usuario ya existe.');
  end if;
  insert into public.taller_porteros (usuario, clave_hash, nombre, creado_por)
  values (v_usr, extensions.crypt(p_clave, extensions.gen_salt('bf', 10)), v_nom, lower(coalesce(auth.email(), '')));
  return jsonb_build_object('ok', true, 'usuario', v_usr);
end $$;

create or replace function public.tport_admin_clave(p_id bigint, p_clave text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  if length(coalesce(p_clave, '')) not between 8 and 72 or p_clave !~ '[A-Za-z]' or p_clave !~ '[0-9]' then
    return jsonb_build_object('ok', false, 'error', 'La clave temporal: al menos 8 caracteres, con letras y números.');
  end if;
  update public.taller_porteros
     set clave_hash = extensions.crypt(p_clave, extensions.gen_salt('bf', 10)), debe_cambiar = true, clave_cambiada_en = now()
   where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe.'); end if;
  update public.taller_porteria_sesiones set cerrada_en = now() where portero_id = p_id and cerrada_en is null;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.tport_admin_activo(p_id bigint, p_activo boolean)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  update public.taller_porteros set activo = coalesce(p_activo, false) where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe.'); end if;
  if not coalesce(p_activo, false) then
    update public.taller_porteria_sesiones set cerrada_en = now() where portero_id = p_id and cerrada_en is null;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 7) Lo de sql/271 que cambia: el caso trae la cédula y las fotos, y la hoja se amarra también a lo de portería
-- ---------------------------------------------------------------------------
create or replace function public._tcaso_json(c public.taller_casos)
returns jsonb language sql stable set search_path to 'public' as $function$
  select jsonb_build_object(
    'id', c.id, 'origen', c.origen, 'bit_key', c.bit_key,
    'en_hoja', case when c.bit_key is null then null
                    else coalesce((select b.en_hoja from public.bitacora_taller b where b.key = c.bit_key), false) end,
    'movil', c.movil, 'placa', c.placa, 'conductor', c.conductor, 'cedula', c.conductor_cedula, 'km', c.km, 'relato', c.relato, 'fotos', c.fotos,
    'fotos_lista', (select coalesce(jsonb_agg(jsonb_build_object('path', f.path, 'etapa', f.etapa, 'en', f.creado_en) order by f.creado_en), '[]'::jsonb)
                      from public.taller_casos_fotos f where f.caso_id = c.id and f.usado_en is not null),
    'llegada', jsonb_build_object('en', c.llegada_en, 'por', coalesce(c.llegada->>'nombre', ''), 'anotado', c.llegada->'en'),
    'diag', case when c.diag is not null then jsonb_build_object(
        'revision', c.revision, 'tipo', c.tipo, 'sistemas', to_jsonb(coalesce(c.sistemas, '{}'::text[])),
        'diagnostico', c.diagnostico, 'estimada', c.salida_estimada, 'por', c.diag->>'nombre', 'en', c.diag->'en') end,
    'ot', case when c.ot is not null then jsonb_build_object(
        'numero', c.ot_numero, 'mecanico', c.ot_mecanico, 'obs', c.ot_obs, 'por', c.ot->>'nombre', 'en', c.ot->'en',
        'trabajos', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'texto', t.texto, 'sistema', t.sistema,
                        'hecho', case when t.hecho_en is not null then jsonb_build_object(
                          'por', coalesce(t.hecho->>'mecanico', t.hecho->>'nombre'), 'anoto', t.hecho->>'nombre', 'en', t.hecho_en) end)
                        order by t.orden, t.id), '[]'::jsonb)
                       from public.taller_casos_trabajos t where t.caso_id = c.id),
        'repuestos', (select coalesce(jsonb_agg(jsonb_build_object('texto', r.texto, 'cant', r.cantidad) order by r.orden, r.id), '[]'::jsonb)
                        from public.taller_casos_repuestos r where r.caso_id = c.id),
        'pedido', case when c.pedido is not null then jsonb_build_object('proveedor', c.proveedor, 'nit', c.nit,
                    'orden_tm', c.orden_tm, 'precio', c.precio, 'por', c.pedido->>'nombre', 'en', c.pedido->'en') end,
        'entrega', case when c.entrega is not null then jsonb_build_object('en', c.entrega_en, 'recibe', c.entrega_recibe,
                     'por', c.entrega->>'nombre', 'anotado', c.entrega->'en') end) end,
    'listo', case when c.listo is not null then jsonb_build_object('obs', c.listo_obs, 'por', c.listo->>'nombre', 'en', c.listo->'en') end,
    'salida', case when c.salida is not null then jsonb_build_object('conductor', c.salida_conductor, 'cedula', c.salida_cedula, 'km', c.salida_km,
                'obs', c.salida_obs, 'por', c.salida->>'nombre', 'en', c.salida_en) end,
    'correcciones', jsonb_array_length(c.historial),
    'etapa', public._tcaso_etapa(c));
$function$;
revoke all on function public._tcaso_json(public.taller_casos) from public, anon, authenticated;

-- Igual que en sql/271, con dos cambios: (1) también se amarran los casos de PORTERÍA (no solo los del ERP); (2) además
-- de ±6 horas, se amarra a un caso del mismo bus que sigue ADENTRO y llegó antes (un bus no entra dos veces sin salir:
-- es el mismo ingreso anotado tarde en la hoja).
create or replace function public._tcaso_desde_hoja()
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  v_desde date; r record; v_ing timestamptz; v_id bigint;
  n_new int := 0; n_enl int := 0; n_act int := 0;
begin
  select desde_hoja into v_desde from public.taller_casos_config where id;
  if v_desde is null then return jsonb_build_object('nuevos', 0, 'enlazados', 0, 'actualizados', 0); end if;
  perform pg_advisory_xact_lock(hashtext('taller_casos_desde_hoja'));

  update public.taller_casos c
     set movil = nullif(btrim(b.movil), ''), placa = nullif(btrim(b.placa), ''), conductor = nullif(btrim(b.conductor), ''),
         km = b.kilometraje, relato = b.version_conductor,
         llegada_en = (b.fecha + coalesce(b.hora_ingreso, '00:00'::time)) at time zone 'America/Bogota',
         fotos = case when jsonb_typeof(b.adjuntos->'fotos') = 'array' then jsonb_array_length(b.adjuntos->'fotos') else 0 end,
         actualizado_en = now()
    from public.bitacora_taller b
   where c.origen = 'HOJA' and b.key = c.bit_key and b.en_hoja
     and (c.movil, c.placa, c.conductor, c.km, c.relato, c.llegada_en) is distinct from
         (nullif(btrim(b.movil), ''), nullif(btrim(b.placa), ''), nullif(btrim(b.conductor), ''), b.kilometraje, b.version_conductor,
          (b.fecha + coalesce(b.hora_ingreso, '00:00'::time)) at time zone 'America/Bogota');
  get diagnostics n_act = row_count;

  for r in select b.* from public.bitacora_taller b
            where b.en_hoja and b.fecha >= v_desde
              and not exists (select 1 from public.taller_casos c where c.bit_key = b.key)
            order by b.fecha, b.hora_ingreso, b.key
            limit 500 loop
    v_ing := (r.fecha + coalesce(r.hora_ingreso, '00:00'::time)) at time zone 'America/Bogota';
    v_id := null;
    select c.id into v_id from public.taller_casos c
     where c.origen in ('ERP', 'PORTERIA') and c.bit_key is null and c.movil = nullif(btrim(r.movil), '')
       and (abs(extract(epoch from c.llegada_en - v_ing)) <= 6 * 3600
            or (c.salida_en is null and c.llegada_en <= v_ing + interval '6 hours'))
     order by abs(extract(epoch from c.llegada_en - v_ing)), (c.salida_en is null) desc, c.id desc limit 1;
    if v_id is not null then
      update public.taller_casos set bit_key = r.key, actualizado_en = now() where id = v_id;
      n_enl := n_enl + 1;
    else
      insert into public.taller_casos (origen, bit_key, movil, placa, conductor, km, relato, fotos, llegada_en, llegada)
      values ('HOJA', r.key, nullif(btrim(r.movil), ''), nullif(btrim(r.placa), ''), nullif(btrim(r.conductor), ''),
              r.kilometraje, r.version_conductor,
              case when jsonb_typeof(r.adjuntos->'fotos') = 'array' then jsonb_array_length(r.adjuntos->'fotos') else 0 end,
              v_ing, jsonb_build_object('nombre', 'Hoja del taller', 'en', r.registrado_en))
      on conflict (bit_key) do nothing;
      n_new := n_new + 1;
    end if;
  end loop;
  return jsonb_build_object('nuevos', n_new, 'enlazados', n_enl, 'actualizados', n_act);
end $function$;
revoke all on function public._tcaso_desde_hoja() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 8) Permisos de las funciones
-- ---------------------------------------------------------------------------
do $do$
declare f text;
begin
  -- Las de portería: son la «puerta» del link (anon); validan la sesión por dentro.
  foreach f in array array['public.tport_login(text,text)', 'public.tport_cambiar_clave(text,text,text)', 'public.tport_salir(text)',
    'public.tport_inicio(text)', 'public.tport_bus(text,text)', 'public.tport_conductor(text,text)', 'public.tport_foto(text,text)',
    'public.tport_llegada(text,jsonb)', 'public.tport_salida(text,jsonb)'] loop
    execute format('revoke all on function %s from public', f);
    execute format('grant execute on function %s to anon, authenticated', f);
  end loop;
  -- Las de administración: solo cuentas con sesión; adentro piden administración.
  foreach f in array array['public.tport_admin_listar()', 'public.tport_admin_crear(text,text,text)',
    'public.tport_admin_clave(bigint,text)', 'public.tport_admin_activo(bigint,boolean)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $do$;

notify pgrst, 'reload schema';

-- ---------------------------------------------------------------------------
-- 9) Comprobación (solo lee)
-- ---------------------------------------------------------------------------
select jsonb_build_object(
  'tablas_rls', (select count(1) from pg_class c join pg_namespace n on n.oid = c.relnamespace
              where n.nspname = 'public' and c.relname in ('taller_porteros', 'taller_porteria_sesiones', 'taller_porteria_accesos', 'taller_casos_fotos')
                and c.relkind = 'r' and c.relrowsecurity),
  'tablas_con_permiso_directo', (select count(1) from pg_class c join pg_namespace n on n.oid = c.relnamespace
              where n.nspname = 'public' and c.relname in ('taller_porteros', 'taller_porteria_sesiones', 'taller_porteria_accesos', 'taller_casos_fotos', 'taller_casos')
                and (has_table_privilege('anon', c.oid, 'select') or has_table_privilege('authenticated', c.oid, 'select'))),
  'deposito_privado', (select count(1) from storage.buckets where id = 'taller-casos' and not public),
  'reglas_almacenamiento', (select count(1) from pg_policies where schemaname = 'storage' and policyname in ('tport_fotos_ins', 'tport_fotos_sel')),
  'internas_para_anon', (select count(1) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and (p.proname like '\_tport\_%' or p.proname like '\_tcaso\_%') and has_function_privilege('anon', p.oid, 'execute')),
  'internas_para_auth', (select count(1) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and (p.proname like '\_tport\_%' or p.proname like '\_tcaso\_%') and has_function_privilege('authenticated', p.oid, 'execute')),
  'admin_para_anon', (select count(1) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname like 'tport\_admin\_%' and has_function_privilege('anon', p.oid, 'execute')),
  'puerta_para_anon', (select count(1) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname like 'tport\_%' and p.proname not like 'tport\_admin\_%' and has_function_privilege('anon', p.oid, 'execute')),
  'origen_check', (select pg_get_constraintdef(oid) from pg_constraint where conname = 'taller_casos_origen_check')) as comprobacion;
