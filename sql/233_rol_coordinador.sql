-- 233: ROL «COORDINADOR» (coordinador de rutas: supervisa a los despachadores).
--
-- Lo que pidió el usuario (07/12/2026): «el rol de coordinador tiene los siguientes módulos: los comunicados, las
-- restricciones con permiso de levantar las restricciones, ver los turnos de los despachadores y modificar horas en
-- las que ellos pueden trabajar, evaluación de desempeño, ver los despachos y tablas, ver los usuarios conectados».
-- Lo que aclaró el mismo día:
--   * «Los comunicados» = los de 📬 Correspondencia (consecutivo + los revisa el jefe inmediato, sql/204-205).
--   * «Evaluación de desempeño» = la 🎓 Evaluación de conocimiento de rutas (sql/232).
--   * Despachos y tablas de puesto: SOLO VER, de TODAS las rutas. No despacha, no edita, no cancela, no borra.
--   * Turnos: SOLO LAS HORAS de entrada y salida de un turno que ya existe (no crea ni borra turnos, no cambia el
--     puesto). Solo turnos de despachadores y de hoy en adelante; cada cambio queda en horarios_cambios.
--   * Restricciones: las ve todas y las LEVANTA (pasa a CANCELADA con el motivo, quién y cuándo). No las crea ni
--     las edita: eso sigue siendo del monitor y de administración.
--   * Usuarios conectados: la lista, SIN la ubicación (eso sigue siendo solo de administración: auditoria-accesos)
--     y sin el botón de cerrarle la sesión a alguien.
-- Las cuentas de coordinador las crea solo administración (👤 Usuarios). No tiene turno: entra a cualquier hora.
--
-- En local y SOLO para administración hasta que el usuario diga (regla del 22/10/2026).
-- Se aplica POR PARTES (cada «-- @@» es una petición aparte con lock_timeout): las tablas de la operación están en
-- uso todo el día y un ALTER sobre varias a la vez puede trabarse (ddl-masivo-tabla-por-tabla).
-- OJO si se crea una tabla de puesto nueva: hay que darle también pp_sel_coord y coord_no_* (bloque 5).

-- @@ 1) El rol ------------------------------------------------------------------------------------------------
alter table public.perfiles drop constraint if exists perfiles_rol_check;
alter table public.perfiles add constraint perfiles_rol_check
  check (rol in ('admin', 'despachador', 'auditor', 'afiliado', 'gestion_humana', 'vigilante', 'coordinador'));

-- @@ 2) Quién es coordinador, horario y contexto ---------------------------------------------------------------
create or replace function public.es_coordinador()
returns boolean language sql stable security definer set search_path to 'public'
as $$ select exists(select 1 from public.perfiles where id = auth.uid() and rol = 'coordinador' and activo); $$;
revoke all on function public.es_coordinador() from public, anon;
grant execute on function public.es_coordinador() to authenticated;

-- El coordinador no tiene turno propio (supervisa los de los despachadores): entra a cualquier hora, como el monitor.
create or replace function public.en_horario()
returns boolean language plpgsql stable security definer set search_path to 'public'
as $function$
declare
  v_rol text; v_now time := (now() at time zone 'America/Bogota')::time;
  v_today date := (now() at time zone 'America/Bogota')::date;
  v_email text := auth.jwt() ->> 'email'; r record;
begin
  select rol into v_rol from public.perfiles where id = auth.uid();
  -- vigilante: turnos del patio, sin horario de puesto (sql/176); coordinador: supervisa los turnos (sql/233)
  if v_rol in ('admin','auditor','afiliado','gestion_humana','vigilante','coordinador') then return true; end if;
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

create or replace function public.mi_acceso_horario()
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
declare
  v_rol text; v_email text := auth.jwt() ->> 'email';
  v_today date := (now() at time zone 'America/Bogota')::date;
  v_hi text; v_hf text; v_c int;
begin
  select rol into v_rol from public.perfiles where id = auth.uid();
  if v_rol in ('admin','auditor','gestion_humana','vigilante','coordinador')
     or (v_rol = 'despachador' and public._correo_operaciones(v_email)) then
    return jsonb_build_object('permitido', true, 'rol', v_rol);
  end if;
  select to_char(min(hora_inicio),'HH24:MI'), to_char(max(hora_fin),'HH24:MI'), count(*)
    into v_hi, v_hf, v_c
  from public.horarios where lower(email)=lower(v_email) and fecha=v_today;
  return jsonb_build_object('permitido', public.en_horario(),
    'tiene_turno', coalesce(v_c,0) > 0, 'hora_inicio', v_hi, 'hora_fin', v_hf);
end; $function$;

-- mi_contexto: el coordinador ve TODAS las rutas (como administración), así que no lleva lista de rutas ni de tablas.
-- Se mete la rama antes de la del monitor sin copiar la función entera (es larga y la usan todas las cuentas).
do $do$
declare
  d text := pg_get_functiondef('public.mi_contexto()'::regprocedure);
  ancla text := E'  if v_rol = ''auditor'' then';
begin
  if position('''coordinador''' in d) > 0 then return; end if;   -- ya estaba
  if (length(d) - length(replace(d, ancla, ''))) / length(ancla) <> 1 then
    raise exception 'mi_contexto cambió: no se encontró una sola vez la rama del monitor';
  end if;
  d := replace(d, ancla,
    E'  -- COORDINADOR (sql/233): ve los despachos y las tablas de TODAS las rutas (solo lectura). Sin turno propio.\n'
    || E'  if v_rol = ''coordinador'' then\n'
    || E'    return jsonb_build_object(''email'',v_email,''rol'',''coordinador'',''nombre'',v_nombre,\n'
    || E'      ''rutas'',''[]''::jsonb,''ids'',''[]''::jsonb,''tablas'',''[]''::jsonb,''grupos'',''[]''::jsonb,\n'
    || E'      ''despachador_id'',v_desp_id,''auditor_id'',v_aud_id);\n'
    || E'  end if;\n' || ancla);
  execute d;
end $do$;

-- Crear la cuenta: solo administración crea coordinadores. Además le deja su perfil de la correspondencia (sin él la
-- base no le muestra ni le deja crear comunicados; las cuentas nuevas ya lo reciben por el disparador, pero una cuenta
-- que ya existía y pasa a coordinador puede no tenerlo).
create or replace function public.admin_crear_usuario(p_email text, p_nombre text, p_pass text, p_rol text default 'despachador'::text)
returns jsonb language plpgsql security definer set search_path to 'public', 'auth', 'extensions'
as $function$
declare v_id uuid; v_rol text := lower(trim(coalesce(p_rol,'despachador')));
begin
  if not public.es_subadmin() then return jsonb_build_object('ok',false,'error','No autorizado'); end if;
  if v_rol not in ('admin','despachador','auditor','afiliado','gestion_humana','vigilante','coordinador') then
    return jsonb_build_object('ok',false,'error','Rol invalido (admin/despachador/auditor/afiliado/gestion_humana/vigilante/coordinador)'); end if;
  if v_rol in ('admin','gestion_humana','vigilante','coordinador') and not public.es_admin() then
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
  if v_rol = 'coordinador' then
    insert into public.profiles(id, nombre_completo) values (v_id, p_nombre) on conflict (id) do nothing;
  end if;
  return jsonb_build_object('ok',true,'id',v_id,'rol',v_rol);
end $function$;

-- @@ 3) Usuarios conectados: también el coordinador, pero la UBICACIÓN sigue siendo solo de administración -------
create or replace function public.listar_conectados(p_minutos integer default 3)
returns table(email text, nombre text, rol text, ultimo timestamp with time zone, en_linea boolean, ruta text, hora_inicio text,
              hora_fin text, latencia_ms integer, app_version text, lat numeric, lon numeric, gps_prec numeric,
              gps_en timestamp with time zone, gps_origen text)
language sql stable security definer set search_path to 'public'
as $function$
  with yo as (select public.es_admin() as adm, public.es_coordinador() as coord)
  select u.email,
         coalesce(p.nombre, ''),
         coalesce(p.rol, ''),
         sa.updated_at,
         sa.updated_at > now() - make_interval(mins => greatest(1, coalesce(p_minutos, 3))),
         h.ruta, h.hora_inicio, h.hora_fin,
         sa.latencia_ms, sa.app_version,
         case when yo.adm then coalesce(sa.lat, ing.lat) end      as lat,
         case when yo.adm then coalesce(sa.lon, ing.lon) end      as lon,
         case when yo.adm then sa.gps_prec end                    as gps_prec,
         case when yo.adm then coalesce(sa.gps_en, ing.cuando) end as gps_en,
         case when not yo.adm then null
              when sa.lat is not null then 'en vivo'
              when ing.lat is not null then 'del ingreso'
              else null end                                       as gps_origen
  from yo
  cross join public.sesion_activa sa
  join auth.users u on u.id = sa.user_id
  left join public.perfiles p on p.id = sa.user_id
  left join lateral (
    select ho.observacion as ruta,
           to_char(ho.hora_inicio, 'HH24:MI') as hora_inicio,
           to_char(ho.hora_fin,    'HH24:MI') as hora_fin
    from public.horarios ho
    where lower(ho.email) = lower(u.email)
      and ho.fecha = (now() at time zone 'America/Bogota')::date
    order by ho.updated_at desc nulls last
    limit 1
  ) h on true
  left join lateral (
    select split_part(a.gps, ',', 1)::numeric as lat,
           split_part(a.gps, ',', 2)::numeric as lon,
           a.creado_en as cuando
      from public.auditoria_accesos a
     where yo.adm
       and a.user_id = sa.user_id
       and a.evento = 'ingreso'
       and a.gps ~ '^\s*-?\d+(\.\d+)?\s*,\s*-?\d+(\.\d+)?\s*$'
     order by a.creado_en desc
     limit 1
  ) ing on true
  where (yo.adm or yo.coord)
    and exists (select 1 from auth.sessions s where s.user_id = sa.user_id)
  order by sa.updated_at desc;
$function$;

-- @@ 4) Despachos: el coordinador los ve todos y no escribe nada ------------------------------------------------
-- (la lectura se agrega como política aparte, sin tocar las que ya existen; las RESTRICTIVE le cierran la escritura,
-- porque despachos_insert deja insertar a cualquier cuenta y la pantalla no basta)
drop policy if exists despachos_sel_coord on public.despachos;
create policy despachos_sel_coord on public.despachos for select to authenticated using ((select public.es_coordinador()));
drop policy if exists coord_no_ins on public.despachos;
create policy coord_no_ins on public.despachos as restrictive for insert to authenticated with check (not (select public.es_coordinador()));
drop policy if exists coord_no_upd on public.despachos;
create policy coord_no_upd on public.despachos as restrictive for update to authenticated
  using (not (select public.es_coordinador())) with check (not (select public.es_coordinador()));
drop policy if exists coord_no_del on public.despachos;
create policy coord_no_del on public.despachos as restrictive for delete to authenticated using (not (select public.es_coordinador()));

-- @@ 5) Las tablas de puesto: lo mismo, una petición por tabla ----------------------------------------------------
-- (las activas en tablas_despacho al 07/12/2026; si se crea otra, repetir este bloque con su nombre)
-- laureles
drop policy if exists pp_sel_coord on public.laureles;
create policy pp_sel_coord on public.laureles for select to authenticated using ((select public.es_coordinador()));
drop policy if exists coord_no_ins on public.laureles;
create policy coord_no_ins on public.laureles as restrictive for insert to authenticated with check (not (select public.es_coordinador()));
drop policy if exists coord_no_upd on public.laureles;
create policy coord_no_upd on public.laureles as restrictive for update to authenticated
  using (not (select public.es_coordinador())) with check (not (select public.es_coordinador()));
drop policy if exists coord_no_del on public.laureles;
create policy coord_no_del on public.laureles as restrictive for delete to authenticated using (not (select public.es_coordinador()));

-- @@ 5.2) t_130
drop policy if exists pp_sel_coord on public.t_130;
create policy pp_sel_coord on public.t_130 for select to authenticated using ((select public.es_coordinador()));
drop policy if exists coord_no_ins on public.t_130;
create policy coord_no_ins on public.t_130 as restrictive for insert to authenticated with check (not (select public.es_coordinador()));
drop policy if exists coord_no_upd on public.t_130;
create policy coord_no_upd on public.t_130 as restrictive for update to authenticated
  using (not (select public.es_coordinador())) with check (not (select public.es_coordinador()));
drop policy if exists coord_no_del on public.t_130;
create policy coord_no_del on public.t_130 as restrictive for delete to authenticated using (not (select public.es_coordinador()));

-- @@ 5.3) t_132a
drop policy if exists pp_sel_coord on public.t_132a;
create policy pp_sel_coord on public.t_132a for select to authenticated using ((select public.es_coordinador()));
drop policy if exists coord_no_ins on public.t_132a;
create policy coord_no_ins on public.t_132a as restrictive for insert to authenticated with check (not (select public.es_coordinador()));
drop policy if exists coord_no_upd on public.t_132a;
create policy coord_no_upd on public.t_132a as restrictive for update to authenticated
  using (not (select public.es_coordinador())) with check (not (select public.es_coordinador()));
drop policy if exists coord_no_del on public.t_132a;
create policy coord_no_del on public.t_132a as restrictive for delete to authenticated using (not (select public.es_coordinador()));

-- @@ 5.4) t_133_133d
drop policy if exists pp_sel_coord on public.t_133_133d;
create policy pp_sel_coord on public.t_133_133d for select to authenticated using ((select public.es_coordinador()));
drop policy if exists coord_no_ins on public.t_133_133d;
create policy coord_no_ins on public.t_133_133d as restrictive for insert to authenticated with check (not (select public.es_coordinador()));
drop policy if exists coord_no_upd on public.t_133_133d;
create policy coord_no_upd on public.t_133_133d as restrictive for update to authenticated
  using (not (select public.es_coordinador())) with check (not (select public.es_coordinador()));
drop policy if exists coord_no_del on public.t_133_133d;
create policy coord_no_del on public.t_133_133d as restrictive for delete to authenticated using (not (select public.es_coordinador()));

-- @@ 5.5) t_135_sab
drop policy if exists pp_sel_coord on public.t_135_sab;
create policy pp_sel_coord on public.t_135_sab for select to authenticated using ((select public.es_coordinador()));
drop policy if exists coord_no_ins on public.t_135_sab;
create policy coord_no_ins on public.t_135_sab as restrictive for insert to authenticated with check (not (select public.es_coordinador()));
drop policy if exists coord_no_upd on public.t_135_sab;
create policy coord_no_upd on public.t_135_sab as restrictive for update to authenticated
  using (not (select public.es_coordinador())) with check (not (select public.es_coordinador()));
drop policy if exists coord_no_del on public.t_135_sab;
create policy coord_no_del on public.t_135_sab as restrictive for delete to authenticated using (not (select public.es_coordinador()));

-- @@ 5.6) t_136ii
drop policy if exists pp_sel_coord on public.t_136ii;
create policy pp_sel_coord on public.t_136ii for select to authenticated using ((select public.es_coordinador()));
drop policy if exists coord_no_ins on public.t_136ii;
create policy coord_no_ins on public.t_136ii as restrictive for insert to authenticated with check (not (select public.es_coordinador()));
drop policy if exists coord_no_upd on public.t_136ii;
create policy coord_no_upd on public.t_136ii as restrictive for update to authenticated
  using (not (select public.es_coordinador())) with check (not (select public.es_coordinador()));
drop policy if exists coord_no_del on public.t_136ii;
create policy coord_no_del on public.t_136ii as restrictive for delete to authenticated using (not (select public.es_coordinador()));

-- @@ 5.7) t_193
drop policy if exists pp_sel_coord on public.t_193;
create policy pp_sel_coord on public.t_193 for select to authenticated using ((select public.es_coordinador()));
drop policy if exists coord_no_ins on public.t_193;
create policy coord_no_ins on public.t_193 as restrictive for insert to authenticated with check (not (select public.es_coordinador()));
drop policy if exists coord_no_upd on public.t_193;
create policy coord_no_upd on public.t_193 as restrictive for update to authenticated
  using (not (select public.es_coordinador())) with check (not (select public.es_coordinador()));
drop policy if exists coord_no_del on public.t_193;
create policy coord_no_del on public.t_193 as restrictive for delete to authenticated using (not (select public.es_coordinador()));

-- @@ 5.8) t_287
drop policy if exists pp_sel_coord on public.t_287;
create policy pp_sel_coord on public.t_287 for select to authenticated using ((select public.es_coordinador()));
drop policy if exists coord_no_ins on public.t_287;
create policy coord_no_ins on public.t_287 as restrictive for insert to authenticated with check (not (select public.es_coordinador()));
drop policy if exists coord_no_upd on public.t_287;
create policy coord_no_upd on public.t_287 as restrictive for update to authenticated
  using (not (select public.es_coordinador())) with check (not (select public.es_coordinador()));
drop policy if exists coord_no_del on public.t_287;
create policy coord_no_del on public.t_287 as restrictive for delete to authenticated using (not (select public.es_coordinador()));

-- @@ 5.9) t_313
drop policy if exists pp_sel_coord on public.t_313;
create policy pp_sel_coord on public.t_313 for select to authenticated using ((select public.es_coordinador()));
drop policy if exists coord_no_ins on public.t_313;
create policy coord_no_ins on public.t_313 as restrictive for insert to authenticated with check (not (select public.es_coordinador()));
drop policy if exists coord_no_upd on public.t_313;
create policy coord_no_upd on public.t_313 as restrictive for update to authenticated
  using (not (select public.es_coordinador())) with check (not (select public.es_coordinador()));
drop policy if exists coord_no_del on public.t_313;
create policy coord_no_del on public.t_313 as restrictive for delete to authenticated using (not (select public.es_coordinador()));

-- @@ 6) Restricciones: las ve todas y las LEVANTA ----------------------------------------------------------------
alter table public.restricciones_rutas
  add column if not exists levantada_en     timestamptz,
  add column if not exists levantada_por    text,
  add column if not exists levantada_motivo text;
comment on column public.restricciones_rutas.levantada_en is 'Cuándo se levantó con 🔓 (pasa a CANCELADA): sql/233.';
drop policy if exists restricciones_sel_coord on public.restricciones_rutas;
create policy restricciones_sel_coord on public.restricciones_rutas for select to authenticated using ((select public.es_coordinador()));

-- @@ 7) Levantar una restricción y cambiar las horas de un turno ---------------------------------------------------
-- Levantar = pasarla a CANCELADA (restriccion_bloqueo solo cuenta las VIGENTE), con el motivo, quién y cuándo.
-- Lo hacen el coordinador, administración y el monitor (el monitor ya podía cambiarla entera desde el formulario).
create or replace function public.restriccion_levantar(p_id bigint, p_motivo text)
returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare
  r record; v_mot text := btrim(regexp_replace(coalesce(p_motivo, ''), '\s+', ' ', 'g')); v_quien text;
begin
  if not ((public.es_coordinador() or public.es_admin() or public.es_auditor()) and public.es_sesion_vigente()) then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede levantar restricciones.');
  end if;
  if length(v_mot) < 10 then
    return jsonb_build_object('ok', false, 'error', 'Escribe por qué se levanta (mínimo 10 letras).');
  end if;
  select id, estado into r from public.restricciones_rutas where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'Esa restricción ya no existe.'); end if;
  if r.estado = 'CANCELADA' then return jsonb_build_object('ok', false, 'error', 'Esa restricción ya estaba levantada.'); end if;
  select coalesce(nullif(btrim(nombre), ''), email) into v_quien from public.perfiles where id = auth.uid();
  update public.restricciones_rutas
     set estado = 'CANCELADA', levantada_en = now(), levantada_por = coalesce(v_quien, auth.email()),
         levantada_motivo = left(v_mot, 500)
   where id = p_id;
  return jsonb_build_object('ok', true, 'estado_antes', r.estado);
end $function$;
revoke all on function public.restriccion_levantar(bigint, text) from public, anon;
grant execute on function public.restriccion_levantar(bigint, text) to authenticated;

-- Cada cambio de horas queda aquí (quién, cuándo, antes y después)
create table if not exists public.horarios_cambios (
  id            bigint generated always as identity primary key,
  horario_id    bigint not null,
  fecha         date not null,
  email         text not null,
  nombre        text,
  puesto        text,
  antes_inicio  time,
  antes_fin     time,
  nuevo_inicio  time not null,
  nuevo_fin     time not null,
  motivo        text,
  por_uid       uuid not null,
  por_nombre    text,
  en            timestamptz not null default now()
);
create index if not exists horarios_cambios_fecha on public.horarios_cambios (fecha);
alter table public.horarios_cambios enable row level security;
revoke all on public.horarios_cambios from anon, authenticated;
grant select on public.horarios_cambios to authenticated;
drop policy if exists horarios_cambios_ver on public.horarios_cambios;
create policy horarios_cambios_ver on public.horarios_cambios for select to authenticated
  using ((select public.es_admin()) or (select public.es_coordinador()));

-- Solo las HORAS de un turno que ya existe, de un DESPACHADOR, de hoy en adelante. El turno nocturno (salida antes
-- de la entrada) vale: en_horario() ya lo entiende. Si le acortan el turno a alguien que está conectado, el latido lo
-- saca en menos de un minuto (es justo para lo que sirve).
create or replace function public.coord_turno_horas(p_id bigint, p_inicio time, p_fin time, p_motivo text default null)
returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare
  h record; v_hoy date := (now() at time zone 'America/Bogota')::date; v_rol text; v_quien text;
  v_mot text := nullif(btrim(regexp_replace(coalesce(p_motivo, ''), '\s+', ' ', 'g')), '');
begin
  if not ((public.es_coordinador() or public.es_admin()) and public.es_sesion_vigente()) then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede cambiar turnos.');
  end if;
  if p_inicio is null or p_fin is null then
    return jsonb_build_object('ok', false, 'error', 'Pon la hora de entrada y la de salida.');
  end if;
  if p_inicio = p_fin then
    return jsonb_build_object('ok', false, 'error', 'La entrada y la salida no pueden ser la misma hora.');
  end if;
  select * into h from public.horarios where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'Ese turno ya no existe.'); end if;
  if h.fecha < v_hoy then
    return jsonb_build_object('ok', false, 'error', 'Ese turno ya pasó: solo se cambian los de hoy en adelante.');
  end if;
  select rol into v_rol from public.perfiles where lower(email) = lower(h.email) and activo order by (rol = 'despachador') desc limit 1;
  if v_rol is distinct from 'despachador' then
    return jsonb_build_object('ok', false, 'error', 'Solo se cambian las horas de los turnos de despachadores.');
  end if;
  if h.hora_inicio is not distinct from p_inicio and h.hora_fin is not distinct from p_fin then
    return jsonb_build_object('ok', true, 'sin_cambio', true);
  end if;
  update public.horarios set hora_inicio = p_inicio, hora_fin = p_fin, updated_at = now() where id = p_id;
  select coalesce(nullif(btrim(nombre), ''), email) into v_quien from public.perfiles where id = auth.uid();
  insert into public.horarios_cambios (horario_id, fecha, email, nombre, puesto, antes_inicio, antes_fin, nuevo_inicio, nuevo_fin,
                                       motivo, por_uid, por_nombre)
  values (h.id, h.fecha, h.email, h.nombre, h.observacion, h.hora_inicio, h.hora_fin, p_inicio, p_fin,
          left(v_mot, 300), auth.uid(), v_quien);
  return jsonb_build_object('ok', true, 'hora_inicio', to_char(p_inicio, 'HH24:MI'), 'hora_fin', to_char(p_fin, 'HH24:MI'));
end $function$;
revoke all on function public.coord_turno_horas(bigint, time, time, text) from public, anon;
grant execute on function public.coord_turno_horas(bigint, time, time, text) to authenticated;

-- @@ 8) 🎓 Evaluación de rutas: el coordinador evalúa por su rol (no hay que designarlo) ---------------------------
create or replace function public.es_evaluador_rutas()
returns boolean language sql stable security definer set search_path to 'public'
as $function$
  select public.es_admin() or public.es_coordinador()
      or exists (select 1 from public.evr_evaluadores e join public.perfiles p on p.id = e.perfil_id
                  where e.perfil_id = auth.uid() and p.activo);
$function$;

-- En la lista de quién evalúa salen también los coordinadores, marcados «por_rol» (no se quitan desde ahí)
create or replace function public.evr_contexto()
returns jsonb language plpgsql stable security definer set search_path = public as $fn$
declare v_admin boolean := public.es_admin(); v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  if not public.es_evaluador_rutas() then return jsonb_build_object('ok', false); end if;
  return jsonb_build_object(
    'ok', true,
    'admin', v_admin,
    'hoy', v_hoy,
    'yo', (select jsonb_build_object('id', p.id, 'nombre', p.nombre) from public.perfiles p where p.id = auth.uid()),
    'rutas', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'nombre', r.nombre) order by r.nombre)
                         from public.rutas r), '[]'::jsonb),
    'evaluadores', coalesce((select jsonb_agg(x order by x ->> 'nombre') from (
                               select jsonb_build_object('id', p.id, 'nombre', p.nombre, 'rol', p.rol, 'activo', p.activo,
                                                         'designado_en', e.designado_en, 'por_rol', false) x
                                 from public.evr_evaluadores e join public.perfiles p on p.id = e.perfil_id
                                where p.rol is distinct from 'coordinador'
                               union all
                               select jsonb_build_object('id', p.id, 'nombre', p.nombre, 'rol', p.rol, 'activo', p.activo,
                                                         'designado_en', null, 'por_rol', true)
                                 from public.perfiles p where p.rol = 'coordinador' and p.activo) q), '[]'::jsonb),
    -- Solo administración designa: a ella le llega la lista de cuentas activas (sin afiliados ni portería)
    'candidatos', case when v_admin then coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'nombre', p.nombre, 'rol', p.rol) order by p.nombre)
                                                     from public.perfiles p
                                                    where p.activo and coalesce(p.rol, '') not in ('afiliado', 'vigilante', 'sin_acceso')), '[]'::jsonb)
                       else '[]'::jsonb end,
    -- El aviso del menú: lo que ya debió aplicarse (a quien mira; administración ve todo)
    'pendientes', (select count(1) from public.evr_evaluaciones e
                    where e.estado in ('PROGRAMADA', 'EN_CURSO') and e.fecha <= v_hoy
                      and (v_admin or e.evaluador_id = auth.uid())));
end $fn$;

-- A un coordinador se le puede asignar una evaluación (antes: solo designados o administración)
do $do$
declare
  d text := pg_get_functiondef('public.evr_guardar(bigint, jsonb, boolean)'::regprocedure);
  viejo text := 'pp.rol = ''admin'' and pp.activo';
begin
  if position('''coordinador''' in d) > 0 then return; end if;   -- ya estaba
  if (length(d) - length(replace(d, viejo, ''))) / length(viejo) <> 1 then
    raise exception 'evr_guardar cambió: no se encontró una sola vez la condición de administración';
  end if;
  execute replace(d, viejo, 'pp.rol in (''admin'', ''coordinador'') and pp.activo');
end $do$;

-- @@ 9) Comprobación (solo lee) ------------------------------------------------------------------------------------
select jsonb_build_object(
  'rol_en_check', (select pg_get_constraintdef(oid) like '%coordinador%' from pg_constraint where conname = 'perfiles_rol_check'),
  'funciones', (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'public' and p.proname in ('es_coordinador', 'restriccion_levantar', 'coord_turno_horas')),
  'anon_ejecuta', (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'public' and p.proname in ('es_coordinador', 'restriccion_levantar', 'coord_turno_horas')
                      and has_function_privilege('anon', p.oid, 'execute')),
  'pol_lectura', (select count(*) from pg_policies where schemaname = 'public'
                   and policyname in ('despachos_sel_coord', 'pp_sel_coord', 'restricciones_sel_coord')),
  'pol_sin_escribir', (select count(*) from pg_policies where schemaname = 'public' and policyname like 'coord_no_%'),
  'mi_contexto', (select pg_get_functiondef('public.mi_contexto()'::regprocedure) like '%''coordinador''%'),
  'evr_guardar', (select pg_get_functiondef('public.evr_guardar(bigint, jsonb, boolean)'::regprocedure) like '%''coordinador''%'),
  'en_horario', (select pg_get_functiondef('public.en_horario()'::regprocedure) like '%''coordinador''%'),
  'coordinadores', (select count(*) from public.perfiles where rol = 'coordinador')
) as comprobacion;
