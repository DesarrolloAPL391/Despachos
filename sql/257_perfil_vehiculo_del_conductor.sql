-- sql/257 · Perfil sociodemográfico: el vehículo que va a manejar el conductor (17/12/2026)
--
-- Pedido: «cuando es un conductor que va a trabajar con la empresa, se debe pedir el vehículo que va a
-- manejar. Ese vehículo tiene que traer del parque automotor la placa, el centro de costos y el nombre
-- del propietario o afiliado. Eso debe estar automático dentro del formulario.»
--
-- El Perfil ya tenía placa, centro_costos y nombre_propietario (y el historial de vinculaciones los
-- copia). No hace falta columna nueva: el vehículo se identifica por la placa que trae del parque.
--   · _perfil_vehiculo(tipo, móvil): para un CONDUCTOR busca el número interno en parque_automotor y
--     devuelve {movil, placa, centro_costos, nombre_propietario}; '{}' si no es conductor o no se eligió;
--     error si el bus no está en el parque o está desvinculado. Interna (sin permiso para la API).
--   · perfil_reingreso y aspirante_contratar reciben p_movil (opcional) y guardan esos tres datos.
--     La base NO lo exige, para que la app publicada (v418), que no lo manda, siga funcionando; lo exige
--     la app nueva para los conductores. El formulario «Nuevo» del Perfil lo llena la app desde el parque.
--
-- Deshacer: volver a crear perfil_reingreso y aspirante_contratar sin p_movil (drop de la firma nueva)
-- y drop function public._perfil_vehiculo(text, text).

create or replace function public._perfil_vehiculo(p_tipo text, p_movil text)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $$
declare
  v_ni text := upper(btrim(coalesce(p_movil, '')));
  v    public.parque_automotor;
begin
  if coalesce(upper(btrim(p_tipo)), '') <> 'CONDUCTOR' or v_ni = '' then
    return '{}'::jsonb;
  end if;
  select * into v from public.parque_automotor a
   where upper(btrim(a.numero_interno)) = v_ni
   order by (coalesce(a.estado, '') ilike 'activo') desc, a.id
   limit 1;
  if v.id is null then
    raise exception 'El vehículo % no está en el parque automotor.', v_ni;
  end if;
  if coalesce(v.estado, '') ilike 'desvinculado' then
    raise exception 'El vehículo % está desvinculado del parque automotor.', v_ni;
  end if;
  return jsonb_build_object('movil', v.numero_interno, 'placa', v.placa,
                            'centro_costos', v.centro_costos, 'nombre_propietario', v.propietario);
end $$;
revoke all on function public._perfil_vehiculo(text, text) from public, anon, authenticated;

-- Firma nueva (con p_movil): se quita la vieja para que la API no tenga dos versiones parecidas.
set lock_timeout = '4s';
drop function if exists public.perfil_reingreso(text, date, text, text, text, numeric, text, boolean);
drop function if exists public.aspirante_contratar(bigint, date, text, text, numeric, text, text);
reset lock_timeout;

CREATE FUNCTION public.perfil_reingreso(p_cedula text, p_fecha_ingreso date, p_cargo text DEFAULT NULL::text, p_area text DEFAULT NULL::text, p_tipo_contrato text DEFAULT NULL::text, p_salario numeric DEFAULT NULL::numeric, p_codigo text DEFAULT NULL::text, p_activar boolean DEFAULT false, p_movil text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ced text := regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g');
  r     public.perfilsociodemografico;
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_veh jsonb;   -- sql/257
begin
  if not (public.es_admin() or public.es_talento_humano()) then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana.');
  end if;

  select * into r from public.perfilsociodemografico
   where regexp_replace(coalesce(cedula, ''), '\D', '', 'g') = v_ced
   for update;

  if r.id is null then
    return jsonb_build_object('ok', false, 'error',
      'Esa cédula no existe en el Perfil. Es un ingreso nuevo, no un reingreso.');
  end if;
  if r.estado = 'ACTIVO' then
    return jsonb_build_object('ok', false, 'error',
      'Esa persona ya está ACTIVA (' || coalesce(r.cargo, r.tipo) || '). No es un reingreso.');
  end if;
  if p_fecha_ingreso is null then
    return jsonb_build_object('ok', false, 'error', 'Indica la fecha de ingreso.');
  end if;
  if r.fecha_ingreso is not null and p_fecha_ingreso <= r.fecha_ingreso then
    return jsonb_build_object('ok', false, 'error',
      'La fecha de ingreso debe ser posterior a la del ingreso anterior (' ||
      to_char(r.fecha_ingreso, 'DD/MM/YYYY') || ').');
  end if;
  if p_fecha_ingreso > v_hoy + 90 or p_fecha_ingreso < v_hoy - 365 then
    return jsonb_build_object('ok', false, 'error', 'Revisa la fecha de ingreso.');
  end if;
  if p_salario is not null and p_salario < 0 then
    return jsonb_build_object('ok', false, 'error', 'El salario no es válido.');
  end if;
  -- sql/257: si es conductor y se eligió el vehículo, se traen del parque placa, centro de costos y propietario
  begin
    v_veh := public._perfil_vehiculo(r.tipo, p_movil);
  exception when others then
    return jsonb_build_object('ok', false, 'error', SQLERRM);
  end;

  -- El trigger se encarga de cerrar la vinculación anterior y abrir la del reingreso.
  update public.perfilsociodemografico set
      fecha_ingreso  = p_fecha_ingreso,
      fecha_retiro   = null,
      novedad_retiro = null,
      tipo_ingreso   = 'REINGRESO',
      estado         = case when p_activar then 'ACTIVO' else 'INACTIVO' end,
      cargo          = coalesce(nullif(upper(btrim(p_cargo)), ''), cargo),
      area           = coalesce(nullif(upper(btrim(p_area)), ''), area),
      tipo_contrato  = coalesce(nullif(upper(btrim(p_tipo_contrato)), ''), tipo_contrato),
      salario        = coalesce(p_salario, salario),
      codigo         = coalesce(nullif(btrim(p_codigo), ''), codigo),
      placa              = case when v_veh ? 'placa' then v_veh ->> 'placa' else placa end,
      centro_costos      = case when v_veh ? 'centro_costos' then v_veh ->> 'centro_costos' else centro_costos end,
      nombre_propietario = case when v_veh ? 'nombre_propietario' then v_veh ->> 'nombre_propietario' else nombre_propietario end
   where id = r.id;

  return jsonb_build_object('ok', true,
    'cedula', r.cedula, 'nombre', r.nombre,
    'estado', case when p_activar then 'ACTIVO' else 'INACTIVO' end,
    'ingreso_anterior', to_char(r.fecha_ingreso, 'DD/MM/YYYY'),
    'ingreso_nuevo', to_char(p_fecha_ingreso, 'DD/MM/YYYY'),
    'vinculaciones', (select count(*) from public.perfil_vinculaciones where cedula = r.cedula),
    'vehiculo', v_veh ->> 'movil',
    'nota', case when p_activar then 'Quedó activo.'
                 else 'Quedó INACTIVO para que terminen de organizarlo. Actívenlo desde la ficha.' end);
end $function$;

CREATE FUNCTION public.aspirante_contratar(p_id bigint, p_fecha_ingreso date, p_cargo text DEFAULT NULL::text, p_tipo_contrato text DEFAULT NULL::text, p_salario numeric DEFAULT NULL::numeric, p_area text DEFAULT NULL::text, p_codigo text DEFAULT NULL::text, p_movil text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  a       public.aspirantes;
  cur     public.perfilsociodemografico;
  v_email text := coalesce(nullif(auth.jwt() ->> 'email', ''), 'admin');
  v_hoy   date := (now() at time zone 'America/Bogota')::date;
  v_tipo  text;
  v_json  jsonb;
  v_cols  text;
  v_pid   bigint;
  v_reing boolean := false;
  v_docs  jsonb;
  v_veh   jsonb;   -- sql/257
begin
  if not public.es_talento_humano() then raise exception 'Solo Gestión Humana gestiona el proceso de aspirantes.'; end if;
  select * into a from aspirantes where id = p_id for update;
  if a.id is null then raise exception 'El aspirante no existe.'; end if;
  if a.etapa <> 'POR_CONTRATAR' then
    raise exception 'Solo se contrata a quien pasó los 3 filtros (está en %).', a.etapa;
  end if;
  if p_fecha_ingreso is null then raise exception 'Indica la fecha de ingreso.'; end if;
  if p_fecha_ingreso > v_hoy + 90 or p_fecha_ingreso < v_hoy - 90 then
    raise exception 'Revisa la fecha de ingreso.';
  end if;
  if p_salario is not null and p_salario < 0 then raise exception 'El salario no es válido.'; end if;
  v_tipo := coalesce(a.tipo, 'CONDUCTOR');
  -- sql/257: el vehículo que va a manejar trae del parque la placa, el centro de costos y el propietario
  v_veh := public._perfil_vehiculo(v_tipo, p_movil);

  -- Datos del perfil que trajo la inscripción + los del contrato
  select coalesce(jsonb_object_agg(key, value), '{}'::jsonb) into v_json
    from jsonb_each(a.datos) where key = any (public.aspirante_campos_perfil());
  v_json := v_json || jsonb_strip_nulls(jsonb_build_object(
    'cedula', a.cedula, 'nombre', a.nombre, 'fecha_nacimiento', a.fecha_nacimiento,
    'celular', a.celular, 'correo', a.correo,
    'categoria_licencia', a.categoria_licencia, 'licencia_vencimiento', a.licencia_vencimiento,
    'tipo', v_tipo, 'estado', 'ACTIVO', 'fecha_ingreso', p_fecha_ingreso,
    'cargo', coalesce(nullif(upper(btrim(p_cargo)), ''), nullif(btrim(coalesce(a.cargo, '')), ''), 'CONDUCTOR'),
    'tipo_contrato', nullif(upper(btrim(p_tipo_contrato)), ''),
    'salario', p_salario,
    'area', coalesce(nullif(upper(btrim(p_area)), ''), nullif(btrim(coalesce(a.area, '')), ''),
                     case when v_tipo = 'CONDUCTOR' then 'OPERATIVA' end),
    'codigo', nullif(btrim(p_codigo), ''),
    'habeas_data_aceptado_en', a.habeas_data_aceptado_en));
  v_json := v_json || v_veh;   -- sql/257 (vacío si no es conductor o no se eligió vehículo)
  -- Documentos de la inscripción (bucket `aspirantes`) quedan referenciados en la ficha
  v_docs := jsonb_build_object('aspirante_' || a.id,
    jsonb_build_object('bucket', 'aspirantes', 'inscrito_en', a.creado_en, 'archivos', a.adjuntos));

  select * into cur from perfilsociodemografico where cedula = a.cedula for update;
  if cur.id is not null then
    if cur.estado = 'ACTIVO' then
      raise exception 'La cédula % ya está ACTIVA en el Perfil sociodemográfico (%).', a.cedula, cur.tipo;
    end if;
    if cur.fecha_ingreso is not null and p_fecha_ingreso <= cur.fecha_ingreso then
      raise exception 'Ya trabajó en APL: la fecha de ingreso debe ser posterior a su ingreso anterior (%).',
        to_char(cur.fecha_ingreso, 'DD/MM/YYYY');
    end if;
    v_reing := true;
    v_json := v_json || jsonb_build_object('tipo_ingreso', 'REINGRESO', 'fecha_retiro', null, 'novedad_retiro', null,
                                           'adjuntos', cur.adjuntos || v_docs);
  else
    v_json := v_json || jsonb_build_object('tipo_ingreso', 'NUEVO', 'origen', 'ASPIRANTES', 'adjuntos', v_docs);
  end if;

  -- Solo columnas reales y escribibles del perfil (las llaves propias del proceso se quedan en aspirantes)
  select string_agg(quote_ident(c.column_name), ', ' order by c.ordinal_position) into v_cols
    from information_schema.columns c
   where c.table_schema = 'public' and c.table_name = 'perfilsociodemografico'
     and c.is_generated = 'NEVER' and c.is_identity = 'NO'
     and v_json ? c.column_name;

  if v_reing then
    -- El trigger del perfil ve INACTIVO → ACTIVO con ingreso posterior y crea la vinculación REINGRESO
    execute format('update public.perfilsociodemografico set (%s) = (select %s from jsonb_populate_record(null::public.perfilsociodemografico, $1)) where id = $2',
                   v_cols, v_cols) using v_json, cur.id;
    v_pid := cur.id;
  else
    -- El trigger del perfil crea la vinculación NUEVO
    execute format('insert into public.perfilsociodemografico (%s) select %s from jsonb_populate_record(null::public.perfilsociodemografico, $1) returning id',
                   v_cols, v_cols) into v_pid using v_json;
  end if;

  perform set_config('app.aspirante_rpc', 'on', true);
  update aspirantes set etapa = 'CONTRATADO', perfil_id = v_pid, contratado_en = now(), visto = true where id = p_id;
  perform set_config('app.aspirante_rpc', 'off', true);

  insert into aspirante_historial (aspirante_id, accion, de_etapa, a_etapa, detalle, por)
  values (p_id, 'CONTRATO', 'POR_CONTRATAR', 'CONTRATADO',
          case when v_reing then 'REINGRESO' else 'NUEVO' end || ' · ingreso ' || to_char(p_fecha_ingreso, 'DD/MM/YYYY'), v_email);
  return jsonb_build_object('ok', true, 'perfil_id', v_pid, 'reingreso', v_reing);
end $function$;

revoke all on function public.perfil_reingreso(text, date, text, text, text, numeric, text, boolean, text) from public, anon;
grant execute on function public.perfil_reingreso(text, date, text, text, text, numeric, text, boolean, text) to authenticated, service_role;
revoke all on function public.aspirante_contratar(bigint, date, text, text, numeric, text, text, text) from public, anon;
grant execute on function public.aspirante_contratar(bigint, date, text, text, numeric, text, text, text) to authenticated, service_role;
