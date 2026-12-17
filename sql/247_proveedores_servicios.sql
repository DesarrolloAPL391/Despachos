-- 247: PROVEEDORES DE SERVICIOS AUTOMOTRICES (lavaderos, talleres, llanterías… a los que van los buses afiliados).
--
-- Pedido (17/12/2026): trazabilidad de las visitas de los buses a los proveedores: quién, dónde, cuánto tiempo, qué
-- servicio y la foto de la factura, en la base del ERP. Propuesta aprobada por el usuario el mismo día («si hazlo»),
-- con las propuestas del documento en lo que APL todavía no ha decidido (se cambian sin tocar el código):
--   * Si el bus llega a otro proveedor con un ingreso abierto: ese ingreso se cierra como SIN_SALIDA y queda marcado.
--   * La factura: solo foto (tomada en el momento), número opcional, sin valor.
--   * Alerta de ingreso sin cerrar: 24 horas (proveedor_config).
--   * Quién consulta en APL: por ahora SOLO administración (regla del 22/10/2026); se amplía en es_prov_ve().
--
-- DISEÑO DE SEGURIDAD (importante): el proveedor es una persona EXTERNA, así que NO tiene cuenta del ERP.
-- En el ERP toda cuenta con sesión es el rol «authenticated» de la base, y hay funciones que cualquier cuenta con sesión
-- puede llamar sin revisar el rol (por ejemplo despachar_sonar e importar_*: revisado el 17/12/2026). Si el proveedor
-- tuviera una cuenta así, podría llamarlas. Por eso el proveedor entra con SU usuario y clave del módulo (clave cifrada
-- con bcrypt, freno de intentos, sesión de 30 días que se renueva con el uso) y SOLO puede usar las funciones prov_*,
-- que piden el código de su sesión y lo validan por dentro. Para la base es «anon», igual que los links públicos
-- (permisos, PQRSF, aspirantes). Las fotos (fachada y factura) suben al depósito privado 'proveedores' con un código de
-- un solo uso que entrega la base (el mismo mecanismo de los aspirantes). Así no se toca ninguna tabla ni función del ERP.
--
-- Todo es NUEVO: 8 tablas, 1 depósito, 3 reglas del almacenamiento y funciones. Las tablas tienen RLS y NINGÚN permiso
-- directo (ni anon ni authenticated): solo se usan por las funciones. Se aplica de una vez (una transacción).

-- @@ 1) Tablas ------------------------------------------------------------------------------------------------------
create table if not exists public.proveedores (
  id               bigint generated always as identity primary key,
  nombre           text not null,
  nit              text,
  direccion        text not null,
  telefono         text not null,
  contacto         text,
  correo           text,
  lat              double precision not null,
  lng              double precision not null,
  gps_precision_m  integer,
  fachada_path     text,
  estado           text not null default 'SOLICITUD' check (estado in ('SOLICITUD', 'ACTIVO', 'RECHAZADO', 'INACTIVO')),
  nota             text,
  autoriza_datos_en timestamptz not null,
  solicitud_ip     text,
  solicitud_ua     text,
  creado_en        timestamptz not null default now(),
  decidido_en      timestamptz,
  decidido_por     text,
  editado_en       timestamptz,
  editado_por      text
);

create table if not exists public.proveedor_usuarios (
  id                bigint generated always as identity primary key,
  proveedor_id      bigint not null references public.proveedores(id),
  usuario           text not null,
  clave_hash        text not null,
  nombre            text,
  activo            boolean not null default true,
  debe_cambiar      boolean not null default true,
  creado_en         timestamptz not null default now(),
  creado_por        text,
  clave_cambiada_en timestamptz,
  ultimo_ingreso    timestamptz
);
create unique index if not exists proveedor_usuarios_usuario on public.proveedor_usuarios (lower(usuario));

create table if not exists public.proveedor_sesiones (
  token_hash  text primary key,
  usuario_id  bigint not null references public.proveedor_usuarios(id),
  creada_en   timestamptz not null default now(),
  ultima_en   timestamptz not null default now(),
  vence_en    timestamptz not null,
  ip          text,
  ua          text,
  cerrada_en  timestamptz
);
create index if not exists proveedor_sesiones_usuario on public.proveedor_sesiones (usuario_id);

-- Cada intento de ingreso (bien o mal): sirve de auditoría y de freno.
create table if not exists public.proveedor_accesos (
  id          bigint generated always as identity primary key,
  en          timestamptz not null default now(),
  usuario     text,
  usuario_id  bigint,
  ok          boolean not null,
  motivo      text,
  ip          text,
  ua          text
);
create index if not exists proveedor_accesos_usuario on public.proveedor_accesos (lower(usuario), en desc);
create index if not exists proveedor_accesos_ip on public.proveedor_accesos (ip, en desc);

-- Código de un solo uso para subir una foto (la fachada en el registro, la factura al cerrar).
create table if not exists public.proveedor_tickets (
  id          uuid primary key default gen_random_uuid(),
  tipo        text not null check (tipo in ('fachada', 'factura')),
  usuario_id  bigint references public.proveedor_usuarios(id),
  visita_id   bigint,
  ip          text,
  creado_en   timestamptz not null default now(),
  vence_en    timestamptz not null default now() + interval '30 minutes',
  usado_en    timestamptz
);
create index if not exists proveedor_tickets_ip on public.proveedor_tickets (ip, creado_en desc);

-- El listado de servicios que el proveedor elige al cerrar. APL lo ajusta (pantalla 🏪 Proveedores).
create table if not exists public.proveedor_servicio_tipos (
  id      bigint generated always as identity primary key,
  nombre  text not null unique,
  orden   integer not null default 100,
  activo  boolean not null default true
);
insert into public.proveedor_servicio_tipos (nombre, orden) values
  ('Lavado', 10), ('Mecánica general', 20), ('Cambio de aceite', 30), ('Llantas', 40), ('Alineación y balanceo', 50),
  ('Frenos', 60), ('Eléctrico', 70), ('Aire acondicionado', 80), ('Latonería y pintura', 90), ('Tapicería', 100),
  ('Otro', 999)
on conflict (nombre) do nothing;

create table if not exists public.proveedor_config (
  id            integer primary key default 1 check (id = 1),
  horas_alerta  integer not null default 24 check (horas_alerta between 1 and 720),
  metros_lejos  integer not null default 300 check (metros_lejos between 50 and 5000)
);
insert into public.proveedor_config (id) values (1) on conflict (id) do nothing;

create table if not exists public.proveedor_visitas (
  id                   bigint generated always as identity primary key,
  proveedor_id         bigint not null references public.proveedores(id),
  vehiculo_id          bigint,                 -- sin llave foránea a propósito: el parque nunca se borra por esto
  movil                text not null,
  placa                text,
  marca                text,
  conductor_nombre     text,
  conductor_fuente     text not null check (conductor_fuente in ('SUGERIDO', 'CARNET', 'ESCRITO', 'NINGUNO')),
  conductor_qr         text,
  ident_modo           text not null check (ident_modo in ('QR', 'MANUAL')),
  qr_texto             text,
  motivo_manual        text,
  estado               text not null default 'ABIERTA' check (estado in ('ABIERTA', 'CERRADA', 'SIN_SALIDA', 'ANULADA')),
  ingreso_en           timestamptz not null default now(),
  ingreso_usuario_id   bigint not null references public.proveedor_usuarios(id),
  ingreso_lat          double precision not null,
  ingreso_lng          double precision not null,
  ingreso_precision_m  integer,
  ingreso_dist_prov_m  integer,
  ingreso_bus_dist_m   integer,
  ingreso_bus_gps_en   timestamptz,
  ingreso_bus_estado   text,
  salida_en            timestamptz,
  salida_usuario_id    bigint references public.proveedor_usuarios(id),
  salida_ident_modo    text check (salida_ident_modo in ('QR', 'MANUAL')),
  salida_qr_texto      text,
  salida_motivo_manual text,
  salida_lat           double precision,
  salida_lng           double precision,
  salida_precision_m   integer,
  salida_dist_prov_m   integer,
  salida_bus_dist_m    integer,
  salida_bus_gps_en    timestamptz,
  salida_bus_estado    text,
  servicios            text[],
  servicio_otro        text,
  factura_path         text,
  factura_numero       text,
  sin_salida_en        timestamptz,            -- SIN_SALIDA: cuándo la cerró el ingreso en otro establecimiento
  cerrada_por_visita_id bigint,
  anulada_en           timestamptz,
  anulada_por          text,
  anulada_motivo       text,
  minutos              integer generated always as (
                         case when salida_en is not null
                              then greatest(0, round(extract(epoch from (salida_en - ingreso_en)) / 60))::integer end) stored
);
-- Un solo ingreso abierto por bus (lo frena la base, no solo la pantalla).
create unique index if not exists proveedor_visitas_abierta on public.proveedor_visitas (movil) where estado = 'ABIERTA';
create index if not exists proveedor_visitas_prov on public.proveedor_visitas (proveedor_id, ingreso_en desc);
create index if not exists proveedor_visitas_fecha on public.proveedor_visitas (ingreso_en desc);
create index if not exists proveedor_visitas_movil on public.proveedor_visitas (movil, ingreso_en desc);

-- Sin permisos directos para nadie: todo va por las funciones.
do $do$
declare t text;
begin
  foreach t in array array['proveedores', 'proveedor_usuarios', 'proveedor_sesiones', 'proveedor_accesos', 'proveedor_tickets',
                           'proveedor_servicio_tipos', 'proveedor_config', 'proveedor_visitas'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon, authenticated', t);
  end loop;
end $do$;

-- @@ 2) El depósito de fotos ------------------------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('proveedores', 'proveedores', false, 2097152, array['image/jpeg'])
on conflict (id) do nothing;

-- ¿El código de subida sirve? (la regla del almacenamiento lo pregunta como anon: solo responde sí o no)
create or replace function public.prov_ticket_ok(p_tipo text, p_id text)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (select 1 from public.proveedor_tickets t
                  where t.id::text = p_id and t.tipo = p_tipo and t.usado_en is null and t.vence_en > now());
$$;
revoke all on function public.prov_ticket_ok(text, text) from public;
grant execute on function public.prov_ticket_ok(text, text) to anon, authenticated;

-- Quién CONSULTA el módulo en APL. Por ahora solo administración; las áreas que APL autorice se agregan aquí.
create or replace function public.es_prov_ve()
returns boolean language sql stable security definer set search_path to 'public'
as $$ select public.es_admin() $$;
revoke all on function public.es_prov_ve() from public, anon;
grant execute on function public.es_prov_ve() to authenticated;

-- Subir: solo con un código vigente, un archivo por código, nombre fijo.
drop policy if exists prov_fotos_ins on storage.objects;
create policy prov_fotos_ins on storage.objects for insert to anon
  with check (bucket_id = 'proveedores'
              and name ~ '^(fachada|factura)/[0-9a-f-]{36}\.jpg$'
              and public.prov_ticket_ok(split_part(name, '/', 1), split_part(split_part(name, '/', 2), '.', 1)));
-- Ver: quien consulta el módulo en APL.
drop policy if exists prov_fotos_sel on storage.objects;
create policy prov_fotos_sel on storage.objects for select to authenticated
  using (bucket_id = 'proveedores' and (select public.es_prov_ve()));

-- @@ 3) Ayudantes internos -----------------------------------------------------------------------------------------------
-- La IP: primero la que pone Cloudflare (el cliente no la puede inventar), si no, la primera de x-forwarded-for.
create or replace function public._prov_ip()
returns text language plpgsql stable
as $$
declare h json;
begin
  begin h := nullif(current_setting('request.headers', true), '')::json; exception when others then h := null; end;
  return nullif(left(coalesce(h ->> 'cf-connecting-ip', split_part(coalesce(h ->> 'x-forwarded-for', ''), ',', 1)), 60), '');
end $$;
create or replace function public._prov_ua()
returns text language plpgsql stable
as $$
declare h json;
begin
  begin h := nullif(current_setting('request.headers', true), '')::json; exception when others then h := null; end;
  return nullif(left(coalesce(h ->> 'user-agent', ''), 300), '');
end $$;
create or replace function public._prov_hash(p text)
returns text language sql immutable
as $$ select encode(extensions.digest(p, 'sha256'), 'hex') $$;

-- La sesión del proveedor: devuelve la cuenta y el establecimiento, o nada. Renueva el vencimiento (30 días sin uso).
create or replace function public._prov_sesion(p_token text,
  out s_usuario bigint, out s_proveedor bigint, out s_debe boolean)
language plpgsql volatile security definer set search_path to 'public'
as $$
begin
  if coalesce(length(p_token), 0) <> 64 then return; end if;
  update public.proveedor_sesiones s
     set ultima_en = now(), vence_en = now() + interval '30 days'
    from public.proveedor_usuarios u
    join public.proveedores p on p.id = u.proveedor_id
   where s.token_hash = public._prov_hash(p_token) and s.cerrada_en is null and s.vence_en > now()
     and u.id = s.usuario_id and u.activo and p.estado = 'ACTIVO'
  returning u.id, u.proveedor_id, u.debe_cambiar into s_usuario, s_proveedor, s_debe;
end $$;

-- Dónde está el bus según SONAR, comparado con el celular. Un bus parqueado deja de reportar: se toma su última
-- posición de las últimas 24 horas (la hora queda guardada). Lejos = más de N metros + la precisión del celular (hasta 200).
create or replace function public._prov_bus_gps(p_movil text, p_lat double precision, p_lng double precision, p_prec integer,
  out o_dist integer, out o_en timestamptz, out o_estado text)
language plpgsql stable security definer set search_path to 'public'
as $$
declare b_lat double precision; b_lon double precision; v_m integer;
begin
  select metros_lejos into v_m from public.proveedor_config where id = 1;
  select u.latitude, u.longitude, (u.gps_gmt at time zone 'UTC') into b_lat, b_lon, o_en
    from public.ubicaciones u where btrim(u.movil) = btrim(p_movil)
   order by u.gps_gmt desc nulls last limit 1;
  if b_lat is null or o_en is null or o_en < now() - interval '24 hours' then
    o_estado := 'BUS_SIN_GPS'; o_en := null; return;
  end if;
  o_dist := public._dist_m(p_lat, p_lng, b_lat, b_lon);
  o_estado := case when o_dist > coalesce(v_m, 300) + least(greatest(coalesce(p_prec, 0), 0), 200) then 'LEJOS' else 'CERCA' end;
end $$;

-- El bus a partir del QR (la placa del sticker; también el número, o la placa dentro de una URL o un JSON) o del número.
create or replace function public._prov_vehiculo(p_qr text, p_movil text,
  out o_id bigint, out o_movil text, out o_placa text, out o_marca text)
language plpgsql stable security definer set search_path to 'public'
as $$
declare t text := regexp_replace(upper(coalesce(p_qr, '')), '[^A-Z0-9]', '', 'g');
begin
  if t <> '' then
    select v.id, btrim(v.numero), btrim(v.placa) into o_id, o_movil, o_placa
      from public.vehiculos v
     cross join lateral (select regexp_replace(upper(coalesce(v.placa, '')), '[^A-Z0-9]', '', 'g') p,
                                regexp_replace(upper(coalesce(v.numero, '')), '[^A-Z0-9]', '', 'g') n) x
     where (x.p <> '' and x.p = t) or (x.n <> '' and x.n = t) or (length(x.p) >= 5 and position(x.p in t) > 0)
     order by (x.p = t) desc, (x.n = t) desc, v.id
     limit 1;
  elsif coalesce(btrim(p_movil), '') <> '' then
    select v.id, btrim(v.numero), btrim(v.placa) into o_id, o_movil, o_placa
      from public.vehiculos v where btrim(v.numero) = btrim(p_movil) order by v.id limit 1;
  end if;
  if o_id is not null then
    select nullif(btrim(pa.marca), '') into o_marca from public.parque_automotor pa
     where btrim(pa.numero_interno) = o_movil order by pa.id limit 1;
  end if;
end $$;

do $do$
declare f text;
begin
  foreach f in array array['public._prov_ip()', 'public._prov_ua()', 'public._prov_hash(text)', 'public._prov_sesion(text)',
    'public._prov_bus_gps(text,double precision,double precision,integer)', 'public._prov_vehiculo(text,text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $do$;

-- @@ 4) El registro del establecimiento (link público, sin cuenta) ------------------------------------------------------
-- Pide el código para subir la foto de la fachada. Freno: 5 por conexión en una hora y 30 en total por hora.
create or replace function public.prov_registro_ticket()
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare v_ip text := public._prov_ip(); v_id uuid;
begin
  if (select count(1) from public.proveedor_tickets where tipo = 'fachada' and creado_en > now() - interval '1 hour') >= 30
     or (v_ip is not null and (select count(1) from public.proveedor_tickets
                                 where tipo = 'fachada' and ip = v_ip and creado_en > now() - interval '1 hour') >= 5) then
    return jsonb_build_object('ok', false, 'error', 'Hay demasiadas solicitudes en este momento. Intenta en una hora.');
  end if;
  insert into public.proveedor_tickets (tipo, ip, vence_en) values ('fachada', v_ip, now() + interval '1 hour') returning id into v_id;
  return jsonb_build_object('ok', true, 'ticket', v_id, 'path', 'fachada/' || v_id || '.jpg');
end $$;

create or replace function public.proveedor_solicitar(p jsonb, p_ticket uuid)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare
  v_ip text := public._prov_ip(); v_ua text := public._prov_ua();
  v_nombre text := left(btrim(coalesce(p ->> 'nombre', '')), 120);
  v_nit text := nullif(left(regexp_replace(coalesce(p ->> 'nit', ''), '[^0-9-]', '', 'g'), 20), '');
  v_dir text := left(btrim(coalesce(p ->> 'direccion', '')), 200);
  v_tel text := regexp_replace(coalesce(p ->> 'telefono', ''), '\D', '', 'g');
  v_contacto text := nullif(left(btrim(coalesce(p ->> 'contacto', '')), 100), '');
  v_correo text := nullif(lower(left(btrim(coalesce(p ->> 'correo', '')), 120)), '');
  v_lat double precision; v_lng double precision; v_prec integer; v_id bigint; v_path text;
begin
  -- casilla trampa: un robot la llena, una persona no la ve
  if coalesce(p ->> 'web', '') <> '' then
    return jsonb_build_object('ok', true, 'radicado', 0);
  end if;
  if v_ip is not null and (select count(1) from public.proveedores where solicitud_ip = v_ip and creado_en > now() - interval '1 day') >= 3 then
    return jsonb_build_object('ok', false, 'error', 'Ya se enviaron varias solicitudes desde esta conexión hoy. Intenta mañana.');
  end if;
  begin
    v_lat := (p ->> 'lat')::double precision; v_lng := (p ->> 'lng')::double precision;
    v_prec := least(greatest(round((p ->> 'precision')::numeric)::integer, 0), 99999);
  exception when others then v_lat := null;
  end;
  if length(v_nombre) < 3 then return jsonb_build_object('ok', false, 'error', 'Escribe el nombre o la razón social.'); end if;
  if length(v_dir) < 5 then return jsonb_build_object('ok', false, 'error', 'Escribe la dirección.'); end if;
  if length(v_tel) not between 7 and 10 then return jsonb_build_object('ok', false, 'error', 'El teléfono debe tener entre 7 y 10 números.'); end if;
  if v_correo is not null and v_correo !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' then
    return jsonb_build_object('ok', false, 'error', 'El correo no es válido.');
  end if;
  if v_lat is null or v_lng is null or v_lat not between -4.3 and 13.5 or v_lng not between -79.1 and -66.8 then
    return jsonb_build_object('ok', false, 'error', 'Falta la ubicación: toca «Estoy en el establecimiento».');
  end if;
  if coalesce(p ->> 'autoriza', '') <> 'true' then
    return jsonb_build_object('ok', false, 'error', 'Falta aceptar la autorización de tratamiento de datos.');
  end if;
  if exists (select 1 from public.proveedores where estado in ('SOLICITUD', 'ACTIVO')
              and (telefono = v_tel or (v_nit is not null and nit = v_nit))) then
    return jsonb_build_object('ok', false, 'error', 'Ya hay una solicitud o un proveedor con ese teléfono o NIT. Comunícate con APL.');
  end if;
  v_path := 'fachada/' || p_ticket || '.jpg';
  if p_ticket is null
     or not exists (select 1 from public.proveedor_tickets t where t.id = p_ticket and t.tipo = 'fachada' and t.usado_en is null
                     and t.creado_en > now() - interval '2 hours')
     or not exists (select 1 from storage.objects o where o.bucket_id = 'proveedores' and o.name = v_path) then
    return jsonb_build_object('ok', false, 'error', 'Falta la foto de la fachada.');
  end if;
  update public.proveedor_tickets set usado_en = now() where id = p_ticket;
  insert into public.proveedores (nombre, nit, direccion, telefono, contacto, correo, lat, lng, gps_precision_m, fachada_path,
                                  autoriza_datos_en, solicitud_ip, solicitud_ua)
  values (v_nombre, v_nit, v_dir, v_tel, v_contacto, v_correo, v_lat, v_lng, v_prec, v_path, now(), v_ip, v_ua)
  returning id into v_id;
  return jsonb_build_object('ok', true, 'radicado', v_id);
end $$;

-- @@ 5) Ingreso y sesión del proveedor ----------------------------------------------------------------------------------
create or replace function public.prov_login(p_usuario text, p_clave text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare
  v_usr text := lower(btrim(coalesce(p_usuario, '')));
  v_ip text := public._prov_ip(); v_ua text := public._prov_ua();
  u record; v_tok text;
begin
  if v_usr = '' or coalesce(p_clave, '') = '' or length(v_usr) > 80 or length(p_clave) > 100 then
    return jsonb_build_object('ok', false, 'error', 'Escribe el usuario y la clave.');
  end if;
  -- Freno: 5 fallos del mismo usuario en 15 minutos, o 20 de la misma conexión en una hora (no se anotan más).
  if (select count(1) from public.proveedor_accesos where lower(usuario) = v_usr and not ok and en > now() - interval '15 minutes') >= 5 then
    return jsonb_build_object('ok', false, 'error', 'Demasiados intentos fallidos. Espera 15 minutos e inténtalo otra vez.');
  end if;
  if v_ip is not null and (select count(1) from public.proveedor_accesos where ip = v_ip and not ok and en > now() - interval '1 hour') >= 20 then
    return jsonb_build_object('ok', false, 'error', 'Demasiados intentos fallidos desde esta conexión. Espera una hora.');
  end if;
  select pu.id, pu.clave_hash, pu.activo, pu.debe_cambiar, p.estado prov_estado, p.nombre prov_nombre into u
    from public.proveedor_usuarios pu join public.proveedores p on p.id = pu.proveedor_id
   where lower(pu.usuario) = v_usr;
  if not found then
    perform extensions.crypt(p_clave, extensions.gen_salt('bf', 10));   -- tarda lo mismo: no delata qué usuarios existen
    insert into public.proveedor_accesos (usuario, ok, motivo, ip, ua) values (v_usr, false, 'NO_EXISTE', v_ip, v_ua);
    return jsonb_build_object('ok', false, 'error', 'Usuario o clave incorrectos.');
  end if;
  if u.clave_hash <> extensions.crypt(p_clave, u.clave_hash) then
    insert into public.proveedor_accesos (usuario, usuario_id, ok, motivo, ip, ua) values (v_usr, u.id, false, 'CLAVE', v_ip, v_ua);
    return jsonb_build_object('ok', false, 'error', 'Usuario o clave incorrectos.');
  end if;
  if not u.activo or u.prov_estado <> 'ACTIVO' then
    insert into public.proveedor_accesos (usuario, usuario_id, ok, motivo, ip, ua) values (v_usr, u.id, false, 'INACTIVO', v_ip, v_ua);
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no está activa. Comunícate con APL.');
  end if;
  v_tok := encode(extensions.gen_random_bytes(32), 'hex');
  insert into public.proveedor_sesiones (token_hash, usuario_id, vence_en, ip, ua)
  values (public._prov_hash(v_tok), u.id, now() + interval '30 days', v_ip, v_ua);
  update public.proveedor_usuarios set ultimo_ingreso = now() where id = u.id;
  insert into public.proveedor_accesos (usuario, usuario_id, ok, motivo, ip, ua) values (v_usr, u.id, true, 'INGRESO', v_ip, v_ua);
  return jsonb_build_object('ok', true, 'token', v_tok, 'debe_cambiar', u.debe_cambiar, 'proveedor', u.prov_nombre);
end $$;

-- La clave nueva: 8 a 72 caracteres, con letras y números, distinta del usuario.
create or replace function public.prov_cambiar_clave(p_token text, p_actual text, p_nueva text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare s record; v_hash text; v_usr text;
begin
  select * into s from public._prov_sesion(p_token);
  if s.s_usuario is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Tu sesión terminó. Vuelve a ingresar.'); end if;
  select clave_hash, lower(usuario) into v_hash, v_usr from public.proveedor_usuarios where id = s.s_usuario;
  if v_hash <> extensions.crypt(coalesce(p_actual, ''), v_hash) then
    return jsonb_build_object('ok', false, 'error', 'La clave actual no es correcta.');
  end if;
  if length(coalesce(p_nueva, '')) not between 8 and 72 or p_nueva !~ '[A-Za-z]' or p_nueva !~ '[0-9]' then
    return jsonb_build_object('ok', false, 'error', 'La clave nueva debe tener al menos 8 caracteres, con letras y números.');
  end if;
  if lower(p_nueva) = v_usr or p_nueva = p_actual then
    return jsonb_build_object('ok', false, 'error', 'La clave nueva debe ser distinta del usuario y de la clave actual.');
  end if;
  update public.proveedor_usuarios
     set clave_hash = extensions.crypt(p_nueva, extensions.gen_salt('bf', 10)), debe_cambiar = false, clave_cambiada_en = now()
   where id = s.s_usuario;
  -- las demás sesiones de esta cuenta se cierran; la actual sigue
  update public.proveedor_sesiones set cerrada_en = now()
   where usuario_id = s.s_usuario and cerrada_en is null and token_hash <> public._prov_hash(p_token);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.prov_salir(p_token text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
begin
  if coalesce(length(p_token), 0) = 64 then
    update public.proveedor_sesiones set cerrada_en = now() where token_hash = public._prov_hash(p_token) and cerrada_en is null;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- @@ 6) La operación del proveedor ----------------------------------------------------------------------------------------
-- La pantalla de inicio: el establecimiento, los buses que están ahí y lo de hoy.
create or replace function public.prov_inicio(p_token text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare s record; v_hoy date := (now() at time zone 'America/Bogota')::date; v_horas integer;
begin
  select * into s from public._prov_sesion(p_token);
  if s.s_usuario is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Tu sesión terminó. Vuelve a ingresar.'); end if;
  select horas_alerta into v_horas from public.proveedor_config where id = 1;
  return jsonb_build_object('ok', true, 'debe_cambiar', s.s_debe, 'horas_alerta', coalesce(v_horas, 24),
    'proveedor', (select jsonb_build_object('nombre', p.nombre, 'direccion', p.direccion) from public.proveedores p where p.id = s.s_proveedor),
    'usuario', (select usuario from public.proveedor_usuarios where id = s.s_usuario),
    'servicios', coalesce((select jsonb_agg(nombre order by orden, nombre) from public.proveedor_servicio_tipos where activo), '[]'::jsonb),
    'motivos', to_jsonb(public._qr_motivos()),
    'abiertas', coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'movil', v.movil, 'placa', v.placa, 'marca', v.marca,
                   'conductor', v.conductor_nombre, 'ingreso_en', v.ingreso_en,
                   'min', greatest(0, round(extract(epoch from (now() - v.ingreso_en)) / 60))::integer) order by v.ingreso_en)
                 from public.proveedor_visitas v where v.proveedor_id = s.s_proveedor and v.estado = 'ABIERTA'), '[]'::jsonb),
    'hoy', coalesce((select jsonb_agg(jsonb_build_object('id', v.id, 'movil', v.movil, 'placa', v.placa, 'estado', v.estado,
                   'ingreso_en', v.ingreso_en, 'salida_en', v.salida_en, 'min', v.minutos, 'servicios', v.servicios) order by v.ingreso_en desc)
                 from public.proveedor_visitas v where v.proveedor_id = s.s_proveedor and v.estado <> 'ABIERTA'
                  and (coalesce(v.salida_en, v.sin_salida_en, v.anulada_en, v.ingreso_en) at time zone 'America/Bogota')::date = v_hoy), '[]'::jsonb));
end $$;

-- El bus escaneado (o digitado): quién es, si tiene un ingreso abierto y el conductor que se sugiere.
-- Del otro establecimiento NO se dice el nombre (es información de otro proveedor).
create or replace function public.prov_bus(p_token text, p_qr text, p_movil text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare
  s record; b record; a record; v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_cond text; v_recien integer;
begin
  select * into s from public._prov_sesion(p_token);
  if s.s_usuario is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Tu sesión terminó. Vuelve a ingresar.'); end if;
  if length(coalesce(p_qr, '')) > 500 or length(coalesce(p_movil, '')) > 20 then
    return jsonb_build_object('ok', false, 'error', 'Lectura no válida.');
  end if;
  select * into b from public._prov_vehiculo(p_qr, p_movil);
  if b.o_id is null then
    return jsonb_build_object('ok', false, 'error',
      case when coalesce(p_qr, '') <> '' then 'Ese QR no es de un bus de APL.' else 'No hay un bus de APL con ese número.' end,
      'leido', left(coalesce(p_qr, ''), 80));
  end if;
  select v.id, v.proveedor_id, v.ingreso_en, v.conductor_nombre into a
    from public.proveedor_visitas v where v.movil = b.o_movil and v.estado = 'ABIERTA';
  select greatest(0, round(extract(epoch from (now() - max(v.salida_en))) / 60))::integer into v_recien
    from public.proveedor_visitas v
   where v.movil = b.o_movil and v.proveedor_id = s.s_proveedor and v.estado = 'CERRADA' and v.salida_en > now() - interval '15 minutes';
  -- Conductor del día: el del Resumen, si no el del último despacho, si no el que reporta SONAR (últimas 2 horas).
  select c.nombre into v_cond from public.resumen r join public.conductores c on c.id = r.conductor_id
   where r.vehiculo_id = b.o_id and r.fecha = v_hoy order by r.updated_at desc nulls last limit 1;
  if v_cond is null then
    select c.nombre into v_cond from public.despachos d join public.conductores c on c.id = d.conductor_id
     where d.vehiculo_id = b.o_id and d.fecha = v_hoy order by d.hora desc nulls last limit 1;
  end if;
  if v_cond is null then
    select nullif(btrim(u.driver_name), '') into v_cond from public.ubicaciones u
     where btrim(u.movil) = b.o_movil and u.gps_gmt > (now() at time zone 'UTC') - interval '2 hours'
     order by u.gps_gmt desc limit 1;
  end if;
  return jsonb_build_object('ok', true, 'movil', b.o_movil, 'placa', b.o_placa, 'marca', b.o_marca,
    'conductor_sugerido', v_cond,
    'abierta_aqui', case when a.id is not null and a.proveedor_id = s.s_proveedor then
        jsonb_build_object('id', a.id, 'ingreso_en', a.ingreso_en, 'conductor', a.conductor_nombre,
                           'min', greatest(0, round(extract(epoch from (now() - a.ingreso_en)) / 60))::integer) end,
    'abierta_otro', case when a.id is not null and a.proveedor_id <> s.s_proveedor then jsonb_build_object('desde', a.ingreso_en) end,
    'recien_min', v_recien);
end $$;

-- El carnet del conductor: el QR trae el nombre (también se acepta la cédula o un JSON). Devuelve solo el nombre.
create or replace function public.prov_carnet(p_token text, p_texto text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare s record; v_j jsonb; v_txt text := btrim(coalesce(p_texto, '')); v_ced text; v_nom text;
begin
  select * into s from public._prov_sesion(p_token);
  if s.s_usuario is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Tu sesión terminó. Vuelve a ingresar.'); end if;
  if v_txt = '' or length(v_txt) > 500 then return jsonb_build_object('ok', false, 'error', 'Ese QR no es de un carnet.'); end if;
  begin v_j := v_txt::jsonb; exception when others then v_j := null; end;
  if v_j is not null and jsonb_typeof(v_j) = 'object' then
    v_nom := coalesce(v_j ->> 'nombre', v_j ->> 'name', v_j ->> 'conductor');
    v_ced := coalesce(v_j ->> 'cedula', v_j ->> 'documento', v_j ->> 'doc');
  elsif v_txt ~ '^[0-9 .]{6,15}$' then
    v_ced := v_txt;
  else
    v_nom := v_txt;
  end if;
  v_ced := nullif(regexp_replace(coalesce(v_ced, ''), '\D', '', 'g'), '');
  if v_nom is null and v_ced is not null and length(v_ced) >= 6 then
    select nombre into v_nom from public.conductores_sonar where regexp_replace(coalesce(cedula, ''), '\D', '', 'g') = v_ced limit 1;
  end if;
  if v_nom is not null then
    -- el nombre como está escrito en SONAR, si coincide; si no, el del carnet
    select coalesce((select cs.nombre from public.conductores_sonar cs where public._norm_alnum(cs.nombre) = public._norm_alnum(v_nom) limit 1), v_nom)
      into v_nom;
  end if;
  v_nom := nullif(left(btrim(v_nom), 80), '');
  if v_nom is null or v_nom !~ '[A-Za-zÁÉÍÓÚÑáéíóúñ]{3}' then
    return jsonb_build_object('ok', false, 'error', 'No se reconoce el carnet. Escribe el nombre del conductor.');
  end if;
  return jsonb_build_object('ok', true, 'nombre', v_nom);
end $$;

-- Registrar el INGRESO. Fecha y hora las pone el servidor. El GPS es obligatorio.
create or replace function public.prov_ingreso(
  p_token text, p_movil text, p_modo text, p_qr text, p_motivo text,
  p_conductor text, p_cond_fuente text, p_cond_qr text,
  p_lat double precision, p_lng double precision, p_prec integer, p_confirmar boolean default false)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare
  s record; b record; a record; g record; pr record; v_recien boolean; v_id bigint; v_otro bigint;
  v_cond text := nullif(left(btrim(coalesce(p_conductor, '')), 80), '');
begin
  select * into s from public._prov_sesion(p_token);
  if s.s_usuario is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Tu sesión terminó. Vuelve a ingresar.'); end if;
  if s.s_debe then return jsonb_build_object('ok', false, 'error', 'Primero cambia la clave.'); end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
    return jsonb_build_object('ok', false, 'error', 'Falta la ubicación del celular. Activa el GPS y dale permiso.');
  end if;
  if coalesce(p_modo, '') not in ('QR', 'MANUAL') then return jsonb_build_object('ok', false, 'error', 'Lectura no válida.'); end if;
  select * into b from public._prov_vehiculo(null, p_movil);
  if b.o_id is null then return jsonb_build_object('ok', false, 'error', 'No hay un bus de APL con ese número.'); end if;
  if p_modo = 'QR' and not coalesce(public._qr_es_del_bus(p_qr, b.o_id), false) then
    return jsonb_build_object('ok', false, 'error', 'El QR leído no es de ese bus.');
  end if;
  if p_modo = 'MANUAL' and not coalesce(p_motivo = any (public._qr_motivos()), false) then
    return jsonb_build_object('ok', false, 'error', 'Escoge por qué no se leyó el QR.');
  end if;
  if coalesce(p_cond_fuente, '') not in ('SUGERIDO', 'CARNET', 'ESCRITO', 'NINGUNO') then
    return jsonb_build_object('ok', false, 'error', 'Conductor no válido.');
  end if;
  if p_cond_fuente <> 'NINGUNO' and (v_cond is null or v_cond !~ '[A-Za-zÁÉÍÓÚÑáéíóúñ]{3}') then
    return jsonb_build_object('ok', false, 'error', 'Escribe el nombre del conductor.');
  end if;
  select v.id, v.proveedor_id, v.ingreso_en into a
    from public.proveedor_visitas v where v.movil = b.o_movil and v.estado = 'ABIERTA' for update;
  if a.id is not null and a.proveedor_id = s.s_proveedor then
    return jsonb_build_object('ok', false, 'abierta_aqui', a.id,
      'error', 'Este bus ya tiene un ingreso abierto aquí. Escanéalo para registrar la salida.');
  end if;
  v_recien := exists (select 1 from public.proveedor_visitas v where v.movil = b.o_movil and v.proveedor_id = s.s_proveedor
                        and v.estado = 'CERRADA' and v.salida_en > now() - interval '15 minutes');
  if (a.id is not null or v_recien) and not coalesce(p_confirmar, false) then
    return jsonb_build_object('ok', false, 'confirmar', true, 'abierta_otro', a.id is not null, 'recien', v_recien,
      'error', 'Confirma el ingreso.');
  end if;
  if a.id is not null then
    update public.proveedor_visitas set estado = 'SIN_SALIDA', sin_salida_en = now() where id = a.id;
    v_otro := a.id;
  end if;
  select lat, lng into pr from public.proveedores where id = s.s_proveedor;
  select * into g from public._prov_bus_gps(b.o_movil, p_lat, p_lng, p_prec);
  begin
    insert into public.proveedor_visitas (proveedor_id, vehiculo_id, movil, placa, marca,
      conductor_nombre, conductor_fuente, conductor_qr, ident_modo, qr_texto, motivo_manual,
      ingreso_usuario_id, ingreso_lat, ingreso_lng, ingreso_precision_m, ingreso_dist_prov_m,
      ingreso_bus_dist_m, ingreso_bus_gps_en, ingreso_bus_estado)
    values (s.s_proveedor, b.o_id, b.o_movil, b.o_placa, b.o_marca,
      case when p_cond_fuente = 'NINGUNO' then null else v_cond end, p_cond_fuente, nullif(left(coalesce(p_cond_qr, ''), 300), ''),
      p_modo, case when p_modo = 'QR' then left(p_qr, 300) end, case when p_modo = 'MANUAL' then p_motivo end,
      s.s_usuario, p_lat, p_lng, case when p_prec >= 0 then least(p_prec, 99999) end, public._dist_m(p_lat, p_lng, pr.lat, pr.lng),
      g.o_dist, g.o_en, g.o_estado)
    returning id into v_id;
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'error', 'Este bus ya tiene un ingreso abierto. Vuelve a escanearlo.');
  end;
  if v_otro is not null then
    update public.proveedor_visitas set cerrada_por_visita_id = v_id where id = v_otro;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id, 'movil', b.o_movil,
    'ingreso_en', (select ingreso_en from public.proveedor_visitas where id = v_id));
end $$;

-- Código para subir la foto de la factura de una visita abierta de este establecimiento.
create or replace function public.prov_ticket_factura(p_token text, p_visita bigint)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare s record; v_id uuid;
begin
  select * into s from public._prov_sesion(p_token);
  if s.s_usuario is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Tu sesión terminó. Vuelve a ingresar.'); end if;
  if not exists (select 1 from public.proveedor_visitas where id = p_visita and proveedor_id = s.s_proveedor and estado = 'ABIERTA') then
    return jsonb_build_object('ok', false, 'error', 'Esa visita ya no está abierta.');
  end if;
  if (select count(1) from public.proveedor_tickets where visita_id = p_visita) >= 10 then
    return jsonb_build_object('ok', false, 'error', 'Demasiados intentos de foto para esta visita. Comunícate con APL.');
  end if;
  insert into public.proveedor_tickets (tipo, usuario_id, visita_id, ip)
  values ('factura', s.s_usuario, p_visita, public._prov_ip()) returning id into v_id;
  return jsonb_build_object('ok', true, 'ticket', v_id, 'path', 'factura/' || v_id || '.jpg');
end $$;

-- Registrar la SALIDA: se vuelve a escanear el QR del bus (o se digita con un motivo de la lista), servicio(s),
-- foto de la factura (obligatoria) y GPS. Una visita se cierra una sola vez.
create or replace function public.prov_salida(
  p_token text, p_visita bigint, p_modo text, p_qr text, p_motivo text,
  p_servicios text[], p_otro text, p_ticket uuid, p_factura_num text,
  p_lat double precision, p_lng double precision, p_prec integer)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare
  s record; v record; g record; pr record; v_srv text[]; v_path text; t record;
  v_otro text := nullif(left(btrim(coalesce(p_otro, '')), 120), '');
begin
  select * into s from public._prov_sesion(p_token);
  if s.s_usuario is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Tu sesión terminó. Vuelve a ingresar.'); end if;
  if s.s_debe then return jsonb_build_object('ok', false, 'error', 'Primero cambia la clave.'); end if;
  select * into v from public.proveedor_visitas where id = p_visita and proveedor_id = s.s_proveedor for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'No se encontró esa visita.'); end if;
  if v.estado = 'CERRADA' then
    return jsonb_build_object('ok', true, 'ya', true, 'min', v.minutos, 'salida_en', v.salida_en);   -- doble toque: no se cierra dos veces
  end if;
  if v.estado <> 'ABIERTA' then return jsonb_build_object('ok', false, 'error', 'Esta visita ya no está abierta.'); end if;
  if coalesce(p_modo, '') not in ('QR', 'MANUAL') then return jsonb_build_object('ok', false, 'error', 'Lectura no válida.'); end if;
  if p_modo = 'QR' and not coalesce(public._qr_es_del_bus(p_qr, v.vehiculo_id), false) then
    return jsonb_build_object('ok', false, 'error', 'El QR leído no es de ese bus.');
  end if;
  if p_modo = 'MANUAL' and not coalesce(p_motivo = any (public._qr_motivos()), false) then
    return jsonb_build_object('ok', false, 'error', 'Escoge por qué no se leyó el QR.');
  end if;
  if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
    return jsonb_build_object('ok', false, 'error', 'Falta la ubicación del celular. Activa el GPS y dale permiso.');
  end if;
  select coalesce(array_agg(distinct x), array[]::text[]) into v_srv from unnest(coalesce(p_servicios, array[]::text[])) x;
  if cardinality(v_srv) = 0 then return jsonb_build_object('ok', false, 'error', 'Escoge el servicio realizado.'); end if;
  if exists (select 1 from unnest(v_srv) x where not exists (select 1 from public.proveedor_servicio_tipos st where st.nombre = x and st.activo)) then
    return jsonb_build_object('ok', false, 'error', 'Servicio no válido. Recarga la página.');
  end if;
  if 'Otro' = any (v_srv) and (v_otro is null or length(v_otro) < 3) then
    return jsonb_build_object('ok', false, 'error', 'Escribe cuál fue el otro servicio.');
  end if;
  select * into t from public.proveedor_tickets where id = p_ticket;
  v_path := 'factura/' || p_ticket || '.jpg';
  if p_ticket is null or t.id is null or t.tipo <> 'factura' or t.visita_id <> p_visita or t.usado_en is not null
     or t.creado_en < now() - interval '2 hours'
     or not exists (select 1 from storage.objects o where o.bucket_id = 'proveedores' and o.name = v_path and o.created_at >= t.creado_en) then
    return jsonb_build_object('ok', false, 'error', 'Falta la foto de la factura.');
  end if;
  update public.proveedor_tickets set usado_en = now() where id = p_ticket;
  select lat, lng into pr from public.proveedores where id = s.s_proveedor;
  select * into g from public._prov_bus_gps(v.movil, p_lat, p_lng, p_prec);
  update public.proveedor_visitas
     set estado = 'CERRADA', salida_en = now(), salida_usuario_id = s.s_usuario,
         salida_ident_modo = p_modo, salida_qr_texto = case when p_modo = 'QR' then left(p_qr, 300) end,
         salida_motivo_manual = case when p_modo = 'MANUAL' then p_motivo end,
         salida_lat = p_lat, salida_lng = p_lng, salida_precision_m = case when p_prec >= 0 then least(p_prec, 99999) end,
         salida_dist_prov_m = public._dist_m(p_lat, p_lng, pr.lat, pr.lng),
         salida_bus_dist_m = g.o_dist, salida_bus_gps_en = g.o_en, salida_bus_estado = g.o_estado,
         servicios = v_srv, servicio_otro = case when 'Otro' = any (v_srv) then v_otro end,
         factura_path = v_path, factura_numero = nullif(left(btrim(coalesce(p_factura_num, '')), 40), '')
   where id = p_visita;
  return (select jsonb_build_object('ok', true, 'min', minutos, 'salida_en', salida_en, 'movil', movil)
            from public.proveedor_visitas where id = p_visita);
end $$;

-- El historial del establecimiento (hasta 62 días por consulta).
create or replace function public.prov_historial(p_token text, p_desde date, p_hasta date)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare s record;
begin
  select * into s from public._prov_sesion(p_token);
  if s.s_usuario is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Tu sesión terminó. Vuelve a ingresar.'); end if;
  if p_desde is null or p_hasta is null or p_hasta < p_desde or p_hasta - p_desde > 62 then
    return jsonb_build_object('ok', false, 'error', 'Escoge un periodo de máximo dos meses.');
  end if;
  return jsonb_build_object('ok', true, 'filas', coalesce((
    select jsonb_agg(jsonb_build_object('id', v.id, 'movil', v.movil, 'placa', v.placa, 'conductor', v.conductor_nombre,
             'estado', v.estado, 'ingreso_en', v.ingreso_en, 'salida_en', v.salida_en, 'min', v.minutos,
             'servicios', v.servicios, 'otro', v.servicio_otro, 'factura', v.factura_path is not null) order by v.ingreso_en desc)
      from (select * from public.proveedor_visitas
             where proveedor_id = s.s_proveedor
               and (ingreso_en at time zone 'America/Bogota')::date between p_desde and p_hasta
             order by ingreso_en desc limit 1000) v), '[]'::jsonb));
end $$;

-- @@ 7) Las pantallas de APL (ERP) ------------------------------------------------------------------------------------
-- Consultar: es_prov_ve() (hoy administración). Cambiar: solo administración.
create or replace function public.prov_admin_listar()
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $$
begin
  if not (select public.es_prov_ve()) then return jsonb_build_object('ok', false, 'error', 'Sin permiso.'); end if;
  return jsonb_build_object('ok', true,
    'puede_editar', (select public.es_admin()),
    'config', (select to_jsonb(c) - 'id' from public.proveedor_config c where id = 1),
    'servicios', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nombre', nombre, 'orden', orden, 'activo', activo) order by orden, nombre)
                             from public.proveedor_servicio_tipos), '[]'::jsonb),
    'proveedores', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'nombre', p.nombre, 'nit', p.nit, 'direccion', p.direccion, 'telefono', p.telefono, 'contacto', p.contacto,
        'correo', p.correo, 'lat', p.lat, 'lng', p.lng, 'estado', p.estado, 'nota', p.nota, 'creado_en', p.creado_en,
        'decidido_en', p.decidido_en,
        'usuarios', (select count(1) from public.proveedor_usuarios u where u.proveedor_id = p.id and u.activo),
        'visitas_30', (select count(1) from public.proveedor_visitas v where v.proveedor_id = p.id and v.estado <> 'ANULADA'
                         and v.ingreso_en > now() - interval '30 days'),
        'abiertas', (select count(1) from public.proveedor_visitas v where v.proveedor_id = p.id and v.estado = 'ABIERTA'))
        order by case p.estado when 'SOLICITUD' then 0 when 'ACTIVO' then 1 when 'INACTIVO' then 2 else 3 end, p.nombre)
      from public.proveedores p), '[]'::jsonb));
end $$;

create or replace function public.prov_admin_ficha(p_id bigint)
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $$
begin
  if not (select public.es_prov_ve()) then return jsonb_build_object('ok', false, 'error', 'Sin permiso.'); end if;
  if not exists (select 1 from public.proveedores where id = p_id) then return jsonb_build_object('ok', false, 'error', 'No existe.'); end if;
  return jsonb_build_object('ok', true,
    'proveedor', (select to_jsonb(p) - 'solicitud_ip' - 'solicitud_ua' from public.proveedores p where p.id = p_id),
    'usuarios', coalesce((select jsonb_agg(jsonb_build_object('id', u.id, 'usuario', u.usuario, 'nombre', u.nombre, 'activo', u.activo,
                   'debe_cambiar', u.debe_cambiar, 'creado_en', u.creado_en, 'ultimo_ingreso', u.ultimo_ingreso) order by u.id)
                 from public.proveedor_usuarios u where u.proveedor_id = p_id), '[]'::jsonb),
    'accesos', coalesce((select jsonb_agg(jsonb_build_object('en', a.en, 'usuario', a.usuario, 'ok', a.ok, 'motivo', a.motivo) order by a.en desc)
                 from (select a.* from public.proveedor_accesos a
                        where a.usuario_id in (select id from public.proveedor_usuarios where proveedor_id = p_id)
                        order by a.en desc limit 15) a), '[]'::jsonb));
end $$;

create or replace function public.prov_admin_decidir(p_id bigint, p_estado text, p_nota text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare v_yo text := lower(coalesce(auth.email(), '')); v_nota text := nullif(left(btrim(coalesce(p_nota, '')), 300), '');
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  if coalesce(p_estado, '') not in ('ACTIVO', 'RECHAZADO', 'INACTIVO') then return jsonb_build_object('ok', false, 'error', 'Estado no válido.'); end if;
  if p_estado in ('RECHAZADO', 'INACTIVO') and v_nota is null then
    return jsonb_build_object('ok', false, 'error', 'Escribe el motivo.');
  end if;
  update public.proveedores set estado = p_estado, nota = coalesce(v_nota, nota), decidido_en = now(), decidido_por = v_yo where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe.'); end if;
  if p_estado <> 'ACTIVO' then   -- quien estaba adentro sale
    update public.proveedor_sesiones s set cerrada_en = now()
      from public.proveedor_usuarios u where u.id = s.usuario_id and u.proveedor_id = p_id and s.cerrada_en is null;
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.prov_admin_editar(p_id bigint, p jsonb)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare v_yo text := lower(coalesce(auth.email(), '')); v_tel text := regexp_replace(coalesce(p ->> 'telefono', ''), '\D', '', 'g');
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  if length(btrim(coalesce(p ->> 'nombre', ''))) < 3 or length(btrim(coalesce(p ->> 'direccion', ''))) < 5 or length(v_tel) not between 7 and 10 then
    return jsonb_build_object('ok', false, 'error', 'Nombre, dirección y teléfono (7 a 10 números) son obligatorios.');
  end if;
  update public.proveedores
     set nombre = left(btrim(p ->> 'nombre'), 120), nit = nullif(left(regexp_replace(coalesce(p ->> 'nit', ''), '[^0-9-]', '', 'g'), 20), ''),
         direccion = left(btrim(p ->> 'direccion'), 200), telefono = v_tel,
         contacto = nullif(left(btrim(coalesce(p ->> 'contacto', '')), 100), ''),
         correo = nullif(lower(left(btrim(coalesce(p ->> 'correo', '')), 120)), ''),
         editado_en = now(), editado_por = v_yo
   where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe.'); end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.prov_admin_usuario_crear(p_proveedor bigint, p_usuario text, p_clave text, p_nombre text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare v_usr text := lower(btrim(coalesce(p_usuario, ''))); v_yo text := lower(coalesce(auth.email(), ''));
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  if not exists (select 1 from public.proveedores where id = p_proveedor and estado = 'ACTIVO') then
    return jsonb_build_object('ok', false, 'error', 'Primero aprueba el proveedor.');
  end if;
  if v_usr !~ '^[a-z0-9._@-]{4,60}$' then
    return jsonb_build_object('ok', false, 'error', 'El usuario: de 4 a 60 letras sin tildes, números, punto, guion o @, sin espacios.');
  end if;
  if length(coalesce(p_clave, '')) not between 8 and 72 or p_clave !~ '[A-Za-z]' or p_clave !~ '[0-9]' then
    return jsonb_build_object('ok', false, 'error', 'La clave temporal: al menos 8 caracteres, con letras y números.');
  end if;
  if exists (select 1 from public.proveedor_usuarios where lower(usuario) = v_usr) then
    return jsonb_build_object('ok', false, 'error', 'Ese usuario ya existe.');
  end if;
  insert into public.proveedor_usuarios (proveedor_id, usuario, clave_hash, nombre, creado_por)
  values (p_proveedor, v_usr, extensions.crypt(p_clave, extensions.gen_salt('bf', 10)), nullif(left(btrim(coalesce(p_nombre, '')), 80), ''), v_yo);
  return jsonb_build_object('ok', true, 'usuario', v_usr);
end $$;

create or replace function public.prov_admin_usuario_clave(p_usuario_id bigint, p_clave text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  if length(coalesce(p_clave, '')) not between 8 and 72 or p_clave !~ '[A-Za-z]' or p_clave !~ '[0-9]' then
    return jsonb_build_object('ok', false, 'error', 'La clave temporal: al menos 8 caracteres, con letras y números.');
  end if;
  update public.proveedor_usuarios
     set clave_hash = extensions.crypt(p_clave, extensions.gen_salt('bf', 10)), debe_cambiar = true, clave_cambiada_en = now()
   where id = p_usuario_id;
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe.'); end if;
  update public.proveedor_sesiones set cerrada_en = now() where usuario_id = p_usuario_id and cerrada_en is null;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.prov_admin_usuario_activo(p_usuario_id bigint, p_activo boolean)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  update public.proveedor_usuarios set activo = coalesce(p_activo, false) where id = p_usuario_id;
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe.'); end if;
  if not coalesce(p_activo, false) then
    update public.proveedor_sesiones set cerrada_en = now() where usuario_id = p_usuario_id and cerrada_en is null;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- El listado de servicios: agregar (p_id null), renombrar, ordenar o apagar. Se apaga, no se borra (las visitas lo guardan).
create or replace function public.prov_admin_servicio_guardar(p_id bigint, p_nombre text, p_orden integer, p_activo boolean)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare v_nom text := left(btrim(coalesce(p_nombre, '')), 60);
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  if length(v_nom) < 3 then return jsonb_build_object('ok', false, 'error', 'Escribe el nombre del servicio.'); end if;
  begin
    if p_id is null then
      insert into public.proveedor_servicio_tipos (nombre, orden, activo) values (v_nom, coalesce(p_orden, 500), coalesce(p_activo, true));
    else
      if v_nom = 'Otro' or exists (select 1 from public.proveedor_servicio_tipos where id = p_id and nombre = 'Otro') then
        update public.proveedor_servicio_tipos set orden = coalesce(p_orden, orden), activo = coalesce(p_activo, activo) where id = p_id;
      else
        update public.proveedor_servicio_tipos set nombre = v_nom, orden = coalesce(p_orden, orden), activo = coalesce(p_activo, activo) where id = p_id;
      end if;
      if not found then return jsonb_build_object('ok', false, 'error', 'No existe.'); end if;
    end if;
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'error', 'Ya hay un servicio con ese nombre.');
  end;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.prov_admin_config_guardar(p_horas integer, p_metros integer)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  if p_horas is null or p_metros is null or p_horas not between 1 and 720 or p_metros not between 50 and 5000 then
    return jsonb_build_object('ok', false, 'error', 'Horas entre 1 y 720; metros entre 50 y 5.000.');
  end if;
  update public.proveedor_config set horas_alerta = p_horas, metros_lejos = p_metros where id = 1;
  return jsonb_build_object('ok', true);
end $$;

-- Las visitas con sus alertas y los indicadores del periodo (un solo jsonb: el API corta los conjuntos en 1.000 filas).
create or replace function public.prov_admin_visitas(p_desde date, p_hasta date, p_proveedor bigint, p_movil text, p_estado text)
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $$
declare c record;
begin
  if not (select public.es_prov_ve()) then return jsonb_build_object('ok', false, 'error', 'Sin permiso.'); end if;
  if p_desde is null or p_hasta is null or p_hasta < p_desde or p_hasta - p_desde > 366 then
    return jsonb_build_object('ok', false, 'error', 'Escoge un periodo de máximo un año.');
  end if;
  select * into c from public.proveedor_config where id = 1;
  return (
    with v as (
      select v.*, p.nombre prov_nombre, p.direccion prov_direccion, p.lat prov_lat, p.lng prov_lng,
             array_remove(array[
               case when v.ident_modo = 'MANUAL' or v.salida_ident_modo = 'MANUAL' then 'SIN_QR' end,
               case when v.ingreso_dist_prov_m > c.metros_lejos + least(coalesce(v.ingreso_precision_m, 0), 200)
                      or v.salida_dist_prov_m > c.metros_lejos + least(coalesce(v.salida_precision_m, 0), 200) then 'LEJOS_ESTAB' end,
               case when v.ingreso_bus_estado = 'LEJOS' or v.salida_bus_estado = 'LEJOS' then 'BUS_LEJOS' end,
               case when v.estado = 'ABIERTA' and v.ingreso_en < now() - make_interval(hours => c.horas_alerta) then 'ABIERTA_LARGA' end,
               case when v.estado = 'SIN_SALIDA' then 'SIN_SALIDA' end], null) alertas
        from public.proveedor_visitas v join public.proveedores p on p.id = v.proveedor_id
       where (v.ingreso_en at time zone 'America/Bogota')::date between p_desde and p_hasta
         and (p_proveedor is null or v.proveedor_id = p_proveedor)
         and (coalesce(btrim(p_movil), '') = '' or v.movil = btrim(p_movil))
         and (coalesce(p_estado, '') = '' or v.estado = p_estado)
    ), lim as (select * from v order by ingreso_en desc limit 5000)
    select jsonb_build_object('ok', true, 'config', jsonb_build_object('horas_alerta', c.horas_alerta, 'metros_lejos', c.metros_lejos),
      'total', (select count(1) from v), 'cortado', (select count(1) from v) > 5000,
      'resumen', (select jsonb_build_object(
          'visitas', count(1) filter (where estado <> 'ANULADA'),
          'abiertas', count(1) filter (where estado = 'ABIERTA'),
          'cerradas', count(1) filter (where estado = 'CERRADA'),
          'sin_salida', count(1) filter (where estado = 'SIN_SALIDA'),
          'anuladas', count(1) filter (where estado = 'ANULADA'),
          'con_alerta', count(1) filter (where estado <> 'ANULADA' and cardinality(alertas) > 0),
          'prom_min', round(avg(minutos) filter (where estado = 'CERRADA')),
          'buses', count(distinct movil) filter (where estado <> 'ANULADA')) from v),
      'por_proveedor', coalesce((select jsonb_agg(x order by x->>'visitas' desc) from (
          select jsonb_build_object('id', proveedor_id, 'nombre', max(prov_nombre), 'visitas', count(1),
                   'prom_min', round(avg(minutos) filter (where estado = 'CERRADA')),
                   'abiertas', count(1) filter (where estado = 'ABIERTA')) x
            from v where estado <> 'ANULADA' group by proveedor_id) y), '[]'::jsonb),
      'por_servicio', coalesce((select jsonb_agg(jsonb_build_object('servicio', s, 'visitas', n, 'prom_min', pm) order by n desc) from (
          select s, count(1) n, round(avg(minutos)) pm from v cross join lateral unnest(v.servicios) s
           where v.estado = 'CERRADA' group by s) z), '[]'::jsonb),
      'por_bus', coalesce((select jsonb_agg(jsonb_build_object('movil', movil, 'visitas', n, 'min', m) order by n desc, m desc) from (
          select movil, count(1) n, coalesce(sum(minutos), 0) m from v where estado <> 'ANULADA' group by movil order by count(1) desc limit 15) z), '[]'::jsonb),
      'filas', coalesce((select jsonb_agg(jsonb_build_object(
          'id', id, 'proveedor_id', proveedor_id, 'proveedor', prov_nombre, 'direccion', prov_direccion, 'prov_lat', prov_lat, 'prov_lng', prov_lng,
          'movil', movil, 'placa', placa, 'marca', marca, 'conductor', conductor_nombre, 'cond_fuente', conductor_fuente,
          'ident', ident_modo, 'motivo', motivo_manual, 'salida_ident', salida_ident_modo, 'salida_motivo', salida_motivo_manual, 'estado', estado,
          'ingreso_en', ingreso_en, 'ingreso_lat', ingreso_lat, 'ingreso_lng', ingreso_lng, 'ingreso_prec', ingreso_precision_m,
          'ingreso_dist', ingreso_dist_prov_m, 'ingreso_bus', ingreso_bus_estado, 'ingreso_bus_dist', ingreso_bus_dist_m,
          'salida_en', salida_en, 'salida_lat', salida_lat, 'salida_lng', salida_lng, 'salida_prec', salida_precision_m,
          'salida_dist', salida_dist_prov_m, 'salida_bus', salida_bus_estado, 'salida_bus_dist', salida_bus_dist_m,
          'min', minutos, 'servicios', servicios, 'otro', servicio_otro, 'factura', factura_path, 'factura_num', factura_numero,
          'sin_salida_en', sin_salida_en, 'anulada_motivo', anulada_motivo, 'alertas', to_jsonb(alertas)) order by ingreso_en desc)
        from lim), '[]'::jsonb))
  );
end $$;

create or replace function public.prov_admin_visita_anular(p_id bigint, p_motivo text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare v_m text := nullif(left(btrim(coalesce(p_motivo, '')), 300), '');
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  if v_m is null or length(v_m) < 5 then return jsonb_build_object('ok', false, 'error', 'Escribe el motivo.'); end if;
  update public.proveedor_visitas set estado = 'ANULADA', anulada_en = now(), anulada_por = lower(coalesce(auth.email(), '')), anulada_motivo = v_m
   where id = p_id and estado <> 'ANULADA';
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe o ya estaba anulada.'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- @@ 8) Permisos de las funciones ---------------------------------------------------------------------------------------
do $do$
declare f text;
begin
  -- Las del proveedor y el registro: cualquiera las puede llamar (son la «puerta»); validan la sesión por dentro.
  foreach f in array array['public.prov_registro_ticket()', 'public.proveedor_solicitar(jsonb,uuid)',
    'public.prov_login(text,text)', 'public.prov_cambiar_clave(text,text,text)', 'public.prov_salir(text)',
    'public.prov_inicio(text)', 'public.prov_bus(text,text,text)', 'public.prov_carnet(text,text)',
    'public.prov_ingreso(text,text,text,text,text,text,text,text,double precision,double precision,integer,boolean)',
    'public.prov_ticket_factura(text,bigint)',
    'public.prov_salida(text,bigint,text,text,text,text[],text,uuid,text,double precision,double precision,integer)',
    'public.prov_historial(text,date,date)'] loop
    execute format('revoke all on function %s from public', f);
    execute format('grant execute on function %s to anon, authenticated', f);
  end loop;
  -- Las de APL: solo cuentas con sesión; adentro piden administración (o es_prov_ve para consultar).
  foreach f in array array['public.prov_admin_listar()', 'public.prov_admin_ficha(bigint)', 'public.prov_admin_decidir(bigint,text,text)',
    'public.prov_admin_editar(bigint,jsonb)', 'public.prov_admin_usuario_crear(bigint,text,text,text)',
    'public.prov_admin_usuario_clave(bigint,text)', 'public.prov_admin_usuario_activo(bigint,boolean)',
    'public.prov_admin_servicio_guardar(bigint,text,integer,boolean)', 'public.prov_admin_config_guardar(integer,integer)',
    'public.prov_admin_visitas(date,date,bigint,text,text)', 'public.prov_admin_visita_anular(bigint,text)'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $do$;

-- @@ 9) Comprobación (solo lee) -----------------------------------------------------------------------------------------
select jsonb_build_object(
  'tablas', (select count(1) from pg_class c join pg_namespace n on n.oid = c.relnamespace
              where n.nspname = 'public' and c.relname like 'proveedor%' and c.relkind = 'r' and c.relrowsecurity),
  'tablas_con_permiso_directo', (select count(1) from pg_class c join pg_namespace n on n.oid = c.relnamespace
              where n.nspname = 'public' and c.relname like 'proveedor%' and c.relkind = 'r'
                and (has_table_privilege('anon', c.oid, 'select') or has_table_privilege('authenticated', c.oid, 'select'))),
  'deposito', (select count(1) from storage.buckets where id = 'proveedores' and not public),
  'reglas_almacenamiento', (select count(1) from pg_policies where schemaname = 'storage' and policyname in ('prov_fotos_ins', 'prov_fotos_sel')),
  'internas_para_anon', (select count(1) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname like '\_prov\_%' and has_function_privilege('anon', p.oid, 'execute')),
  'admin_para_anon', (select count(1) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname like 'prov\_admin\_%' and has_function_privilege('anon', p.oid, 'execute')),
  'servicios', (select count(1) from public.proveedor_servicio_tipos)) as comprobacion;
