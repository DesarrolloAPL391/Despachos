-- 176: PORTERÍA. El VIGILANTE del patio registra qué conductor sale en qué carro y con eso ABRE el
-- Resumen del día (fecha, ruta, móvil y conductor). Después el despachador del punto solo lo cierra
-- con los viajes, como hoy.
--
-- Lo que decidió el usuario (09/11/2026):
--   * Lo hace el vigilante con SU cuenta: un rol nuevo, 'vigilante'. El conductor no toca nada.
--   * El conductor se identifica por CÉDULA digitada o de una LISTA, y el vigilante le toma una FOTO
--     en el momento (cámara en vivo, sin galería): es la constancia de quién se llevó el carro.
--   * El registro ABRE el Resumen.
--   * El vigilante está en el PATIO y registra carros de TODAS las rutas. La ruta la propone la app
--     (la del último Resumen del bus: acierta 1.266 de 1.376 = 92 % en 7 días; si no tiene, la del
--     parque) y el vigilante la confirma o la cambia.
--
-- Cómo se llega al conductor del Resumen: el Resumen guarda el conductor por su NOMBRE DE SONAR
-- (tabla conductores, ver el campo 'sonardrv' de app.js). conductores_sonar trae la cédula, así que
-- cédula → SONAR → nombre → conductores. Medido el 09/11: de 308 conductores ACTIVOS en Gestión
-- Humana, 306 están en SONAR por cédula; de 245 conductores con Resumen en 7 días, 243 cruzan.
-- Si la cédula está en SONAR pero no figura como conductor ACTIVO en Gestión Humana, SE REGISTRA
-- igual (el carro ya va saliendo) pero queda marcado (perfil_activo = false) y la pantalla lo avisa.
--
-- A la cuenta del vigilante no le llega ninguna cédula: la lista de conductores viaja con el id del
-- perfil, y la cédula digitada solo devuelve el nombre.
--
-- En local y SOLO para administración hasta que el usuario diga (regla del 22/10/2026). Las cuentas
-- de vigilante las crea solo el administrador.

-- ---------------------------------------------------------------- 1) El rol
alter table public.perfiles drop constraint if exists perfiles_rol_check;
alter table public.perfiles add constraint perfiles_rol_check
  check (rol in ('admin', 'despachador', 'auditor', 'afiliado', 'gestion_humana', 'vigilante'));

create or replace function public.es_vigilante()
returns boolean language sql stable security definer set search_path to 'public'
as $$ select exists(select 1 from public.perfiles where id = auth.uid() and rol = 'vigilante' and activo); $$;
revoke all on function public.es_vigilante() from public, anon;
grant execute on function public.es_vigilante() to authenticated;

-- Quién usa la portería: el vigilante y el administrador, con la sesión vigente (sesión única)
create or replace function public._porteria_ok()
returns boolean language sql stable security definer set search_path to 'public'
as $$ select (public.es_vigilante() or public.es_admin()) and public.es_sesion_vigente(); $$;
revoke all on function public._porteria_ok() from public, anon, authenticated;

-- ---------------------------------------------------------------- 2) El Resumen dice quién lo abrió en portería
alter table public.resumen add column if not exists abierto_por text;
comment on column public.resumen.abierto_por is 'Si lo abrió el vigilante en portería: "Portería · nombre" (sql/176).';

-- ---------------------------------------------------------------- 3) Los registros de portería
create table if not exists public.porteria_ingresos (
  id                bigint generated always as identity primary key,
  fecha             date not null,
  registrado_en     timestamptz not null default now(),
  vehiculo_id       bigint not null references public.vehiculos (id),
  movil             text not null,
  conductor_id      bigint not null references public.conductores (id),
  conductor_nombre  text not null,
  identificado_por  text not null check (identificado_por in ('CEDULA', 'LISTA')),
  perfil_activo     boolean not null,          -- figura como CONDUCTOR ACTIVO en Gestión Humana
  ruta_id           bigint not null references public.rutas (id),
  ruta_sugerida_id  bigint references public.rutas (id),   -- la que propuso la app (mide la sugerencia)
  resumen_id        text references public.resumen (id) on delete set null,
  foto_path         text not null,
  lat               double precision,
  lon               double precision,
  precision_m       double precision,
  vigilante_uid     uuid not null,
  vigilante_email   text not null,
  vigilante_nombre  text,
  anulado_en        timestamptz,
  anulado_por       text,
  anulado_motivo    text
);
create index if not exists porteria_ingresos_fecha on public.porteria_ingresos (fecha);
create index if not exists porteria_ingresos_veh on public.porteria_ingresos (vehiculo_id, fecha);
alter table public.porteria_ingresos enable row level security;
revoke all on public.porteria_ingresos from anon, authenticated;
-- Se escribe y se lee por las funciones de abajo; nadie la toca directo.

-- ---------------------------------------------------------------- 4) Las fotos: bucket privado
-- Son fotos de personas identificadas: nunca públicas, se ven con URL firmada. Cada vigilante sube
-- solo dentro de su carpeta (<uid>/...); las ve él mismo y el administrador.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('porteria', 'porteria', false, 1048576, array['image/jpeg'])
on conflict (id) do update
  set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists porteria_fotos_ins on storage.objects;
create policy porteria_fotos_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'porteria' and (public.es_vigilante() or public.es_admin())
              and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists porteria_fotos_sel on storage.objects;
create policy porteria_fotos_sel on storage.objects for select to authenticated
  using (bucket_id = 'porteria' and (public.es_admin() or owner = auth.uid()));

-- ---------------------------------------------------------------- 5) El conductor por cédula
-- Devuelve el nombre (el de SONAR, que es el que usa el Resumen) y si está activo en Gestión
-- Humana. Nada más del conductor.
create or replace function public._porteria_por_cedula(p_ced text)
returns table (nombre text, perfil_activo boolean, perfil_id bigint)
language sql stable security definer set search_path to 'public'
as $$
  with s as (
    select btrim(c.nombre) nombre from public.conductores_sonar c
     where regexp_replace(coalesce(c.cedula, ''), '\D', '', 'g') = p_ced and nullif(btrim(c.nombre), '') is not null
     order by (c.status = 'ENABLED') desc, c.sincronizado_en desc nulls last limit 1),
  p as (
    select pf.id, btrim(pf.nombre) nombre from public.perfilsociodemografico pf
     where regexp_replace(coalesce(pf.cedula, ''), '\D', '', 'g') = p_ced and pf.estado = 'ACTIVO' and pf.cargo = 'CONDUCTOR'
     limit 1)
  select coalesce((select nombre from s), (select nombre from p)), exists (select 1 from p), (select id from p)
   where exists (select 1 from s) or exists (select 1 from p);
$$;
revoke all on function public._porteria_por_cedula(text) from public, anon, authenticated;

create or replace function public.porteria_conductor(p_cedula text)
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $$
declare
  v_ced text := regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g');
  r record;
begin
  if not public._porteria_ok() then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede registrar en portería.');
  end if;
  if length(v_ced) < 5 then
    return jsonb_build_object('ok', false, 'error', 'Escribe la cédula completa.');
  end if;
  select * into r from public._porteria_por_cedula(v_ced);
  if r.nombre is null then
    return jsonb_build_object('ok', false, 'error', 'No encontramos esa cédula entre los conductores. Revísala o búscalo en la lista.');
  end if;
  return jsonb_build_object('ok', true, 'nombre', r.nombre, 'perfil_activo', r.perfil_activo);
end $$;
revoke all on function public.porteria_conductor(text) from public, anon;
grant execute on function public.porteria_conductor(text) to authenticated;

-- ---------------------------------------------------------------- 6) Lo que necesita la pantalla
create or replace function public.porteria_datos()
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  if not public._porteria_ok() then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede registrar en portería.');
  end if;
  return jsonb_build_object('ok', true, 'hoy', v_hoy,
    'ahora', to_char(now() at time zone 'America/Bogota', 'HH24:MI'),
    -- los carros ACTIVOS del parque, con la ruta sugerida y si ya tienen Resumen abierto hoy
    'buses', (select coalesce(jsonb_agg(jsonb_build_object(
                 'id', v.id, 'numero', btrim(v.numero), 'placa', coalesce(nullif(btrim(pa.placa), ''), v.placa),
                 'ruta_id', coalesce(ult.ruta_id, pr.id),
                 'abierto', (select jsonb_build_object('ruta', ru.nombre, 'conductor', k.nombre, 'por', coalesce(r.abierto_por, 'Despachador'),
                                                       'hora', to_char(r.created_at at time zone 'America/Bogota', 'HH24:MI'))
                               from public.resumen r
                               left join public.rutas ru on ru.id = r.ruta_id
                               left join public.conductores k on k.id = r.conductor_id
                              where r.vehiculo_id = v.id and r.fecha = v_hoy and r.estado = 'Abierto'
                              order by r.created_at desc limit 1))
               order by btrim(v.numero)), '[]'::jsonb)
                from public.parque_automotor pa
                join public.vehiculos v on btrim(v.numero) = btrim(pa.numero_interno)
                left join lateral (select r.ruta_id from public.resumen r
                                    where r.vehiculo_id = v.id and r.fecha between v_hoy - 30 and v_hoy and r.ruta_id is not null
                                    order by r.fecha desc, r.created_at desc limit 1) ult on true
                -- hay rutas con el nombre repetido: una sola, o el carro sale dos veces en la lista
                left join lateral (select x.id from public.rutas x where lower(btrim(x.nombre)) = lower(btrim(pa.ruta))
                                    order by x.id limit 1) pr on true
               where pa.estado = 'Activo'),
    -- los conductores ACTIVOS de Gestión Humana, con el nombre de SONAR (el del Resumen). Sin cédula.
    'conductores', (select coalesce(jsonb_agg(jsonb_build_object('k', x.id, 'n', x.nombre) order by x.nombre), '[]'::jsonb)
                      from (select pf.id,
                                   coalesce((select btrim(c.nombre) from public.conductores_sonar c
                                              where regexp_replace(coalesce(c.cedula, ''), '\D', '', 'g') = regexp_replace(pf.cedula, '\D', '', 'g')
                                                and nullif(btrim(c.nombre), '') is not null
                                              order by (c.status = 'ENABLED') desc, c.sincronizado_en desc nulls last limit 1),
                                            btrim(pf.nombre)) nombre
                              from public.perfilsociodemografico pf
                             where pf.estado = 'ACTIVO' and pf.cargo = 'CONDUCTOR') x),
    'rutas', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'nombre', nombre) order by nombre), '[]'::jsonb) from public.rutas),
    'hoy_registros', public._porteria_registros(v_hoy, false));
end $$;
revoke all on function public.porteria_datos() from public, anon;
grant execute on function public.porteria_datos() to authenticated;

-- Los registros de un día (la lista de "hoy" del vigilante y la vista de control del admin)
create or replace function public._porteria_registros(p_fecha date, p_completo boolean)
returns jsonb language sql stable security definer set search_path to 'public'
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', i.id, 'hora', to_char(i.registrado_en at time zone 'America/Bogota', 'HH24:MI'),
           'movil', i.movil, 'conductor', i.conductor_nombre, 'ruta', ru.nombre, 'perfil_activo', i.perfil_activo,
           'identificado_por', i.identificado_por, 'vigilante', coalesce(i.vigilante_nombre, i.vigilante_email),
           'mio', i.vigilante_uid = auth.uid(),
           'anulado', i.anulado_en is not null, 'anulado_motivo', i.anulado_motivo,
           'resumen_estado', r.estado, 'viajes', r.viajes)
           || case when p_completo then jsonb_build_object(
                'foto_path', i.foto_path, 'lat', i.lat, 'lon', i.lon, 'precision_m', round(i.precision_m),
                'ruta_sugerida', rs.nombre, 'cambio_ruta', i.ruta_sugerida_id is distinct from i.ruta_id,
                'resumen_id', i.resumen_id, 'anulado_por', i.anulado_por,
                'conductor_resumen', kr.nombre, 'cambio_conductor', r.conductor_id is distinct from i.conductor_id)
              else '{}'::jsonb end
           order by i.registrado_en desc), '[]'::jsonb)
    from public.porteria_ingresos i
    left join public.rutas ru on ru.id = i.ruta_id
    left join public.rutas rs on rs.id = i.ruta_sugerida_id
    left join public.resumen r on r.id = i.resumen_id
    left join public.conductores kr on kr.id = r.conductor_id
   where i.fecha = p_fecha;
$$;
revoke all on function public._porteria_registros(date, boolean) from public, anon, authenticated;

-- ---------------------------------------------------------------- 7) Registrar: abre el Resumen
create or replace function public.porteria_registrar(
  p_vehiculo_id bigint, p_cedula text, p_perfil_id bigint, p_ruta_id bigint, p_ruta_sugerida_id bigint,
  p_foto_path text, p_lat double precision default null, p_lon double precision default null,
  p_precision double precision default null)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_uid uuid := auth.uid();
  v_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
  v_vig text; v_movil text; v_ced text; v_como text;
  v_nombre text; v_activo boolean; v_cond bigint; v_ruta text;
  v_abierto record; v_dup record; v_res text; v_ing bigint; v_puesto text;
begin
  if not public._porteria_ok() then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede registrar en portería.');
  end if;
  select nombre into v_vig from public.perfiles where id = v_uid;

  -- el carro: activo en el parque
  select btrim(v.numero) into v_movil
    from public.vehiculos v join public.parque_automotor pa on btrim(pa.numero_interno) = btrim(v.numero)
   where v.id = p_vehiculo_id and pa.estado = 'Activo';
  if v_movil is null then
    return jsonb_build_object('ok', false, 'error', 'Ese carro no está activo en el parque automotor.');
  end if;

  -- el conductor: por cédula o de la lista (id del perfil). La cédula nunca vuelve a la pantalla.
  if nullif(regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g'), '') is not null then
    v_ced := regexp_replace(p_cedula, '\D', '', 'g'); v_como := 'CEDULA';
  elsif p_perfil_id is not null then
    select regexp_replace(pf.cedula, '\D', '', 'g') into v_ced from public.perfilsociodemografico pf
     where pf.id = p_perfil_id and pf.estado = 'ACTIVO' and pf.cargo = 'CONDUCTOR';
    v_como := 'LISTA';
  end if;
  if v_ced is null then
    return jsonb_build_object('ok', false, 'error', 'Falta el conductor: escribe la cédula o elígelo de la lista.');
  end if;
  select c.nombre, c.perfil_activo into v_nombre, v_activo from public._porteria_por_cedula(v_ced) c;
  if v_nombre is null then
    return jsonb_build_object('ok', false, 'error', 'No encontramos esa cédula entre los conductores.');
  end if;

  select nombre into v_ruta from public.rutas where id = p_ruta_id;
  if v_ruta is null then
    return jsonb_build_object('ok', false, 'error', 'Elige la ruta.');
  end if;

  -- la foto: tiene que estar subida por esta misma cuenta, en su carpeta
  if coalesce(p_foto_path, '') = '' or split_part(p_foto_path, '/', 1) <> v_uid::text
     or not exists (select 1 from storage.objects o where o.bucket_id = 'porteria' and o.name = p_foto_path and o.owner = v_uid) then
    return jsonb_build_object('ok', false, 'error', 'Falta la foto del conductor.');
  end if;

  -- doble toque: el mismo carro con el mismo conductor hace menos de 10 min → ya quedó
  select i.id, i.resumen_id into v_dup from public.porteria_ingresos i
   where i.vehiculo_id = p_vehiculo_id and i.fecha = v_hoy and i.anulado_en is null
     and public._nom_cmp(i.conductor_nombre) = public._nom_cmp(v_nombre)
     and i.registrado_en > now() - interval '10 minutes'
   order by i.registrado_en desc limit 1;
  if v_dup.id is not null then
    return jsonb_build_object('ok', true, 'repetido', true, 'id', v_dup.id, 'resumen_id', v_dup.resumen_id,
                              'movil', v_movil, 'conductor', v_nombre, 'ruta', v_ruta, 'perfil_activo', v_activo);
  end if;

  -- un carro no puede tener dos Resumen abiertos el mismo día
  select ru.nombre ruta, k.nombre conductor, coalesce(r.abierto_por, 'el despachador') por,
         to_char(r.created_at at time zone 'America/Bogota', 'HH24:MI') hora
    into v_abierto
    from public.resumen r left join public.rutas ru on ru.id = r.ruta_id left join public.conductores k on k.id = r.conductor_id
   where r.vehiculo_id = p_vehiculo_id and r.fecha = v_hoy and r.estado = 'Abierto'
   order by r.created_at desc limit 1;
  if found then
    return jsonb_build_object('ok', false, 'ya_abierto', true,
      'error', format('El carro %s ya tiene el Resumen abierto hoy (ruta %s, %s), lo abrió %s a las %s.',
                      v_movil, coalesce(v_abierto.ruta, '—'), coalesce(v_abierto.conductor, 'sin conductor'), v_abierto.por, v_abierto.hora));
  end if;

  -- el conductor en la tabla que usa el Resumen (por nombre de SONAR)
  select id into v_cond from public.conductores where public._nom_cmp(nombre) = public._nom_cmp(v_nombre) order by id limit 1;
  if v_cond is null then
    insert into public.conductores (nombre) values (v_nombre)
      on conflict (nombre) do update set nombre = excluded.nombre returning id into v_cond;
  end if;

  -- el puesto: el (o los) puestos activos que tienen esa ruta, como lo pone el despachador
  select string_agg(p.nombre, ', ' order by p.nombre) into v_puesto
    from public.puestos p
   where p.activo and exists (select 1 from unnest(string_to_array(coalesce(p.rutas, ''), ',')) s(r)
                               where lower(btrim(s.r)) = lower(btrim(v_ruta)));

  v_res := 'R' || upper(to_hex((extract(epoch from clock_timestamp()) * 1000)::bigint)) || upper(substr(md5(random()::text), 1, 4));
  insert into public.resumen (id, fecha, ruta_id, vehiculo_id, conductor_id, puesto, estado, ubicacion, abierto_por, created_at, updated_at)
  values (v_res, v_hoy, p_ruta_id, p_vehiculo_id, v_cond, v_puesto, 'Abierto',
          case when p_lat is not null and p_lon is not null then round(p_lat::numeric, 6) || ', ' || round(p_lon::numeric, 6) end,
          'Portería · ' || coalesce(nullif(btrim(v_vig), ''), v_email), now(), now());

  insert into public.porteria_ingresos (fecha, vehiculo_id, movil, conductor_id, conductor_nombre, identificado_por, perfil_activo,
                                        ruta_id, ruta_sugerida_id, resumen_id, foto_path, lat, lon, precision_m,
                                        vigilante_uid, vigilante_email, vigilante_nombre)
  values (v_hoy, p_vehiculo_id, v_movil, v_cond, v_nombre, v_como, v_activo, p_ruta_id, p_ruta_sugerida_id, v_res, p_foto_path,
          p_lat, p_lon, p_precision, v_uid, v_email, v_vig)
  returning id into v_ing;

  return jsonb_build_object('ok', true, 'id', v_ing, 'resumen_id', v_res, 'movil', v_movil, 'conductor', v_nombre,
                            'ruta', v_ruta, 'perfil_activo', v_activo, 'puesto', v_puesto);
end $$;
revoke all on function public.porteria_registrar(bigint, text, bigint, bigint, bigint, text, double precision, double precision, double precision) from public, anon;
grant execute on function public.porteria_registrar(bigint, text, bigint, bigint, bigint, text, double precision, double precision, double precision) to authenticated;

-- ---------------------------------------------------------------- 8) Anular un registro equivocado
-- El vigilante anula lo SUYO del día mientras el Resumen siga abierto y sin viajes (todavía nadie lo
-- trabajó): se borra ese Resumen y el registro queda anulado con el motivo. El admin, cualquiera.
create or replace function public.porteria_anular(p_id bigint, p_motivo text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare
  i record; r record;
  v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  if not public._porteria_ok() then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede registrar en portería.');
  end if;
  if length(btrim(coalesce(p_motivo, ''))) < 4 then
    return jsonb_build_object('ok', false, 'error', 'Escribe por qué se anula.');
  end if;
  select * into i from public.porteria_ingresos where id = p_id for update;
  if not found or i.anulado_en is not null then
    return jsonb_build_object('ok', false, 'error', 'Ese registro no existe o ya está anulado.');
  end if;
  if not public.es_admin() and (i.vigilante_uid <> auth.uid() or i.fecha <> v_hoy) then
    return jsonb_build_object('ok', false, 'error', 'Solo puedes anular tus registros de hoy.');
  end if;
  select * into r from public.resumen where id = i.resumen_id;
  if found and (r.estado <> 'Abierto' or r.viajes is not null or r.conductor_id is distinct from i.conductor_id
                or r.vehiculo_id is distinct from i.vehiculo_id) then
    return jsonb_build_object('ok', false, 'error', 'El despachador ya trabajó ese Resumen: pídele que lo corrija él.');
  end if;
  update public.porteria_ingresos
     set anulado_en = now(), anulado_por = lower(coalesce(auth.jwt() ->> 'email', '')), anulado_motivo = btrim(p_motivo)
   where id = p_id;
  if found then delete from public.resumen where id = i.resumen_id; end if;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.porteria_anular(bigint, text) from public, anon;
grant execute on function public.porteria_anular(bigint, text) to authenticated;

-- ---------------------------------------------------------------- 9) Control (administración)
create or replace function public.porteria_listar(p_fecha date)
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $$
begin
  if not public.es_admin() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración.');
  end if;
  return jsonb_build_object('ok', true, 'fecha', p_fecha, 'registros', public._porteria_registros(p_fecha, true),
    -- cuántos Resumen se abrieron ese día y cuántos por portería
    'resumen_dia', (select count(*) from public.resumen where fecha = p_fecha),
    'resumen_porteria', (select count(*) from public.resumen where fecha = p_fecha and abierto_por like 'Portería%'));
end $$;
revoke all on function public.porteria_listar(date) from public, anon;
grant execute on function public.porteria_listar(date) to authenticated;

-- ---------------------------------------------------------------- 10) El rol en el acceso
-- Las cuatro funciones son las que estaban en la base el 09/11/2026 (pg_get_functiondef), con el
-- rol 'vigilante' agregado: entra sin horario de puesto, su contexto no trae rutas ni tablas, y
-- solo el administrador crea esas cuentas.
CREATE OR REPLACE FUNCTION public.en_horario()
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_rol text; v_now time := (now() at time zone 'America/Bogota')::time;
  v_today date := (now() at time zone 'America/Bogota')::date;
  v_email text := auth.jwt() ->> 'email'; r record;
begin
  select rol into v_rol from public.perfiles where id = auth.uid();
  if v_rol in ('admin','auditor','afiliado','gestion_humana','vigilante') then return true; end if;   -- vigilante: turnos del patio, sin horario de puesto (sql/176)
  -- operaciones y seguridad vial (gestión): entran sin turno del día
  if v_rol = 'despachador' and public._correo_operaciones(v_email) then return true; end if;
  for r in select hora_inicio, hora_fin from public.horarios
           where lower(email)=lower(v_email) and fecha=v_today loop
    if r.hora_inicio is null or r.hora_fin is null then continue; end if;
    if r.hora_fin >= r.hora_inicio then
      if v_now between r.hora_inicio and r.hora_fin then return true; end if;
    else
      if v_now >= r.hora_inicio or v_now <= r.hora_fin then return true; end if;
    end if;
  end loop;
  return false;
end; $function$;

CREATE OR REPLACE FUNCTION public.mi_acceso_horario()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_rol text; v_email text := auth.jwt() ->> 'email';
  v_today date := (now() at time zone 'America/Bogota')::date;
  v_hi text; v_hf text; v_c int;
begin
  select rol into v_rol from public.perfiles where id = auth.uid();
  if v_rol in ('admin','auditor','gestion_humana','vigilante')
     or (v_rol = 'despachador' and public._correo_operaciones(v_email)) then
    return jsonb_build_object('permitido', true, 'rol', v_rol);
  end if;
  select to_char(min(hora_inicio),'HH24:MI'), to_char(max(hora_fin),'HH24:MI'), count(*)
    into v_hi, v_hf, v_c
  from public.horarios where lower(email)=lower(v_email) and fecha=v_today;
  return jsonb_build_object('permitido', public.en_horario(),
    'tiene_turno', coalesce(v_c,0) > 0, 'hora_inicio', v_hi, 'hora_fin', v_hf);
end; $function$;

CREATE OR REPLACE FUNCTION public.mi_contexto()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_email text := auth.email();
  v_rol text; v_nombre text; v_obs text; v_rutas_txt text;
  v_names text[]; v_ids bigint[]; v_tablas jsonb; v_desp_id bigint; v_aud_id bigint;
  v_hoy date := (now() at time zone 'America/Bogota')::date; v_tipo text;
  v_h_ini text; v_h_fin text; v_grupos text[];
begin
  select rol, nombre into v_rol, v_nombre from public.perfiles where lower(email)=lower(v_email) and activo;
  if v_rol is null then
    return jsonb_build_object('email',v_email,'rol','sin_acceso','rutas','[]'::jsonb,'ids','[]'::jsonb,'tablas','[]'::jsonb);
  end if;
  select id into v_desp_id from public.despachadores where lower(trim(nombre))=lower(trim(v_nombre)) limit 1;
  select id into v_aud_id from public.auditores where lower(trim(email))=lower(trim(v_email)) limit 1;
  if v_rol = 'admin' then
    return jsonb_build_object('email',v_email,'rol','admin','nombre',v_nombre,'rutas',null,'ids',null,'tablas',null,
      'despachador_id',v_desp_id,'auditor_id',v_aud_id);
  end if;
  -- GESTIÓN HUMANA: solo Talento humano (perfil sociodemográfico + aspirantes).
  -- Sin rutas, sin tablas de despacho y sin control de horario.
  if v_rol = 'gestion_humana' then
    return jsonb_build_object('email',v_email,'rol','gestion_humana','nombre',v_nombre,
      'rutas','[]'::jsonb,'ids','[]'::jsonb,'tablas','[]'::jsonb,'grupos','[]'::jsonb);
  end if;
  -- VIGILANTE (portería, sql/176): solo registra carro + conductor en el patio. Sin rutas ni tablas.
  if v_rol = 'vigilante' then
    return jsonb_build_object('email',v_email,'rol','vigilante','nombre',v_nombre,
      'rutas','[]'::jsonb,'ids','[]'::jsonb,'tablas','[]'::jsonb,'grupos','[]'::jsonb);
  end if;
  if v_rol = 'auditor' then
    select rutas into v_rutas_txt from public.auditores where lower(trim(email))=lower(trim(v_email)) limit 1;
    if v_rutas_txt is not null then
      select array_agg(distinct r.nombre), array_agg(distinct r.id) into v_names, v_ids
      from unnest(string_to_array(v_rutas_txt, ',')) as s(name)
      join public.rutas r on lower(trim(r.nombre)) = lower(trim(s.name));
      select array_agg(distinct rg.grupo) into v_grupos
      from unnest(string_to_array(v_rutas_txt, ',')) as s(name)
      join public.ruta_grupos rg on lower(trim(rg.ruta_sonar)) = lower(trim(s.name));
    end if;
    return jsonb_build_object('email',v_email,'rol','auditor','nombre',v_nombre,'tablas','[]'::jsonb,
      'grupos',coalesce(to_jsonb(v_grupos),'[]'::jsonb),
      'rutas',coalesce(to_jsonb(v_names),'[]'::jsonb),'ids',coalesce(to_jsonb(v_ids),'[]'::jsonb),
      'despachador_id',v_desp_id,'auditor_id',v_aud_id);
  end if;
  -- AFILIADO: rol de solo lectura. Ve el mapa + pasajeros y las TABLAS de despacho donde
  -- están SUS carros (por vehiculo real o programado, en los últimos 90 días). La RLS
  -- (pp_sel_afil, sql/46) limita las filas a sus vehículos; aquí solo decidimos qué pestañas
  -- mostrarle. 'ver_despachos' = si alguno de sus carros aparece en la vista general Despachos.
  if v_rol = 'afiliado' then
    select coalesce(array_agg(distinct av.vehiculo_id), array[]::bigint[]) into v_ids
      from public.afiliado_vehiculos av where lower(trim(av.afiliado_email)) = lower(trim(v_email));
    declare
      rec record; hit int; v_ver_desp boolean := false;
    begin
      v_tablas := '[]'::jsonb;
      if array_length(v_ids, 1) is not null then
        for rec in select tabla, label from public.tablas_despacho where activo order by label loop
          execute format('select 1 from public.%I where (vehiculo_id = any($1) or vehiculo_programado_id = any($1)) and fecha >= (current_date - 90) limit 1', rec.tabla)
            using v_ids into hit;
          if hit is not null then v_tablas := v_tablas || jsonb_build_object('tabla', rec.tabla, 'label', rec.label); end if;
        end loop;
        execute 'select 1 from public.despachos where (vehiculo_id = any($1) or vehiculo_programado_id = any($1)) and fecha >= (current_date - 90) limit 1'
          using v_ids into hit;
        v_ver_desp := hit is not null;
      end if;
      return jsonb_build_object('email',v_email,'rol','afiliado','nombre',v_nombre,
        'tablas', coalesce(v_tablas,'[]'::jsonb), 'ver_despachos', v_ver_desp,
        'rutas','[]'::jsonb,'ids','[]'::jsonb,'grupos','[]'::jsonb,
        'moviles', coalesce((select to_jsonb(array_agg(distinct trim(v.numero)))
                             from public.afiliado_vehiculos av
                             join public.vehiculos v on v.id = av.vehiculo_id
                             where lower(trim(av.afiliado_email)) = lower(trim(v_email))), '[]'::jsonb),
        'despachador_id',null,'auditor_id',null);
    end;
  end if;
  v_tipo := public.tipo_dia(v_hoy);
  select trim(observacion), to_char(hora_inicio,'HH24:MI'), to_char(hora_fin,'HH24:MI'), grupos
    into v_obs, v_h_ini, v_h_fin, v_grupos
  from public.horarios where lower(email)=lower(v_email) and fecha=v_hoy order by hora_inicio asc nulls last limit 1;
  if v_obs is null or v_obs = '' then
    if v_tipo in ('domingo','festivo') then
      select nullif(trim(puesto_domingo),'') into v_obs from public.perfiles where lower(email)=lower(v_email);
    else
      select nullif(trim(puesto_fijo),'') into v_obs from public.perfiles where lower(email)=lower(v_email);
    end if;
  end if;
  if v_obs is not null and v_obs <> '' then
    select coalesce(jsonb_agg(jsonb_build_object('tabla',tabla,'label',label) order by label),'[]'::jsonb)
      into v_tablas
    from (
      select distinct td.tabla, td.label
      from public.tablas_despacho td
      where td.activo
        and lower(td.puesto) = any(
          select lower(trim(x)) from unnest(string_to_array(v_obs, ',')) x where nullif(trim(x),'') is not null)
    ) q;
  end if;
  if v_tipo in ('domingo','festivo') then
    if v_grupos is not null and array_length(v_grupos,1) > 0 then
      select array_agg(distinct rg.ruta_sonar) into v_names
        from public.ruta_grupos rg where rg.grupo = any(v_grupos);
      select array_agg(distinct r.id) into v_ids
        from public.ruta_grupos rg
        join public.rutas r on lower(trim(r.nombre)) = lower(trim(rg.ruta_sonar))
        where rg.grupo = any(v_grupos);
    else
      select array_agg(distinct u.nombre), array_agg(distinct u.id) into v_names, v_ids from (
        select r.nombre, r.id
        from unnest(string_to_array(coalesce(v_obs,''), ',')) as pn(pname)
        join public.puestos p on lower(trim(p.nombre))=lower(trim(pn.pname)) and p.activo
        cross join lateral unnest(string_to_array(coalesce(p.rutas,''), ',')) as s(rname)
        join public.rutas r on lower(trim(r.nombre))=lower(trim(s.rname))
        where nullif(trim(pn.pname),'') is not null
      ) u;
      select array_agg(distinct rg.grupo) into v_grupos
        from unnest(string_to_array(coalesce(v_obs,''), ',')) as pn(pname)
        join public.puestos p on lower(trim(p.nombre))=lower(trim(pn.pname)) and p.activo
        cross join lateral unnest(string_to_array(coalesce(p.rutas,''), ',')) as s(rname)
        join public.ruta_grupos rg on lower(trim(rg.ruta_sonar))=lower(trim(s.rname));
    end if;
  else
    select array_agg(distinct u.nombre), array_agg(distinct u.id) into v_names, v_ids from (
      select r.nombre, r.id
      from unnest(string_to_array(coalesce(v_obs,''), ',')) as pn(pname)
      join public.puestos p on lower(trim(p.nombre))=lower(trim(pn.pname)) and p.activo
      cross join lateral unnest(string_to_array(coalesce(p.rutas,''), ',')) as s(rname)
      join public.rutas r on lower(trim(r.nombre))=lower(trim(s.rname))
      where nullif(trim(pn.pname),'') is not null
      union
      select r.nombre, r.id
      from unnest(coalesce(v_grupos, array[]::text[])) as g(gname)
      join public.ruta_grupos rg on lower(trim(rg.grupo))=lower(trim(g.gname))
      join public.rutas r on lower(trim(r.nombre))=lower(trim(rg.ruta_sonar))
    ) u;
  end if;
  return jsonb_build_object('email',v_email,'rol',v_rol,'nombre',v_nombre,'puesto',v_obs,'dia_tipo',v_tipo,
    'hora_inicio',v_h_ini,'hora_fin',v_h_fin,
    'grupos',coalesce(to_jsonb(v_grupos),'[]'::jsonb),
    'tablas',coalesce(v_tablas,'[]'::jsonb),
    'rutas',coalesce(to_jsonb(v_names),'[]'::jsonb),'ids',coalesce(to_jsonb(v_ids),'[]'::jsonb),
    'despachador_id',v_desp_id,'auditor_id',v_aud_id);
end $function$;

CREATE OR REPLACE FUNCTION public.admin_crear_usuario(p_email text, p_nombre text, p_pass text, p_rol text DEFAULT 'despachador'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'extensions'
AS $function$
declare v_id uuid; v_rol text := lower(trim(coalesce(p_rol,'despachador')));
begin
  if not public.es_subadmin() then return jsonb_build_object('ok',false,'error','No autorizado'); end if;
  if v_rol not in ('admin','despachador','auditor','afiliado','gestion_humana','vigilante') then
    return jsonb_build_object('ok',false,'error','Rol invalido (admin/despachador/auditor/afiliado/gestion_humana/vigilante)'); end if;
  if v_rol in ('admin','gestion_humana','vigilante') and not public.es_admin() then
    return jsonb_build_object('ok',false,'error','Solo un administrador puede crear ese tipo de acceso'); end if;
  if coalesce(trim(p_email),'')='' or coalesce(p_pass,'')='' then
    return jsonb_build_object('ok',false,'error','Correo y contrasena requeridos'); end if;
  v_id := public._crear_login(lower(trim(p_email)), p_pass, p_nombre);
  insert into public.perfiles(id,email,nombre,rol,activo)
    values (v_id, lower(trim(p_email)), p_nombre, v_rol, true)
    on conflict (id) do update set nombre=coalesce(excluded.nombre,perfiles.nombre), rol=v_rol, activo=true;
  if v_rol = 'auditor' then
    insert into public.auditores(nombre)
      select lower(trim(p_email))
      where not exists (select 1 from public.auditores where lower(trim(nombre))=lower(trim(p_email)));
  end if;
  return jsonb_build_object('ok',true,'id',v_id,'rol',v_rol);
end $function$;

-- ---------------------------------------------------------------- 11) En los archivos, solo su bucket
-- El vigilante solo toca el bucket de portería (el bucket 'adjuntos', por ejemplo, se deja leer por
-- cualquier autenticado). Las TABLAS se le cierran en sql/177.
drop policy if exists porteria_solo_su_bucket on storage.objects;
create policy porteria_solo_su_bucket on storage.objects as restrictive for all to authenticated
  using (not (select public.es_vigilante()) or bucket_id = 'porteria')
  with check (not (select public.es_vigilante()) or bucket_id = 'porteria');
