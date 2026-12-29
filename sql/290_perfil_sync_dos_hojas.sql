-- 290 · Personal desde la hoja: quien esta en las DOS hojas (28/12/2026)
-- Pedido: la cedula de un conductor que paso a administrativo «no quiere traer los datos de esa persona
-- como administrativo» al sincronizar con la hoja de Google.
-- Causa: perfil_sync aplicaba las dos hojas una detras de la otra. La de conductores va de segunda y
-- pisaba a la de administrativos: la persona volvia a INACTIVO con su retiro de 2023, el tipo nunca
-- cambiaba (el sync no lo tocaba) y a quien esta en las dos no se le actualizaba cargo ni area.
-- En cada pasada el historial ganaba un «reingreso» falso (y Nomina un INGRESO pendiente; SONAR un
-- aviso que despues se anulaba). Hoy hay 2 personas en las dos hojas: 179 filas falsas en el historial.
--
-- 1) perfil_sync: a quien esta en las dos hojas se le toma solo la hoja que gana (la que lo tiene
--    ACTIVO; si las dos dicen lo mismo, la de ingreso mas reciente). El tipo (CONDUCTOR/ADMINISTRATIVO)
--    sigue a la hoja. Solo en un empate exacto queda como antes (no se toca tipo, cargo ni area).
-- 2) Limpieza: se borran los «reingresos» con la MISMA fecha de ingreso que una vinculacion anterior de
--    la misma persona (no pueden existir; los dejo el vaiven). Con ellos se van, por la llave
--    ON DELETE CASCADE, sus novedades de Nomina (INGRESO pendientes falsas; su aviso queda leido) y sus
--    avisos de SONAR (ya anulados). Si hubiera mas de 200 filas, no borra nada (freno).
-- Para volver atras: la funcion de antes esta en sql/133 + sql/236 (o en el historial de git). Lo borrado
-- no vuelve, pero eran copias: la vinculacion original de cada persona se queda.

-- ---- 1) perfil_sync ----
CREATE OR REPLACE FUNCTION public.perfil_sync(p_aplicar boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_url_a text; v_url_c text;
  v_res jsonb := '[]'::jsonb;
  v_hoja record;
  v_txt text; v_txt_a text; v_txt_c text; v_st int; v_dup int := 0; v_dup_det jsonb;
  v_leidas int; v_nuevas int; v_cambios int; v_malas int;
  v_total_nuevas int := 0; v_total_cambios int := 0;
begin
  if not (select public.es_admin()) and session_user not in ('postgres', 'supabase_admin') then
    return jsonb_build_object('ok', false, 'error', 'Solo el administrador.');
  end if;

  select url_admin, url_conductores into v_url_a, v_url_c from public.perfil_fuente where id = 1;
  if coalesce(v_url_a, '') = '' and coalesce(v_url_c, '') = '' then
    return jsonb_build_object('ok', false, 'error',
      'Falta configurar el enlace de la hoja en perfil_fuente.');
  end if;

  perform set_config('http.timeout_msec', '60000', true);

  -- Se bajan las dos hojas primero para saber QUIEN APARECE EN LAS DOS (sql/290). A esa persona
  -- se le toma UNA sola hoja, la que gana: la que la tiene ACTIVA y, si las dos dicen lo mismo,
  -- la de ingreso mas reciente. Antes se aplicaban las dos, una detras de la otra: la de
  -- conductores (que va de segunda) pisaba todos los dias a la de administrativos, y quien paso
  -- de conductor a administrativo quedaba otra vez INACTIVO con su retiro viejo, con un
  -- "reingreso" nuevo en el historial (y un ingreso para Nomina) en cada pasada.
  -- Solo si las dos hojas empatan (mismo estado y misma fecha de ingreso) se deja como antes:
  -- gana la de administrativos y no se le toca tipo, cargo ni area.
  if coalesce(v_url_a, '') <> '' then
    select status, content into v_st, v_txt_a from extensions.http_get(v_url_a);
    if v_st <> 200 then v_txt_a := null; end if;
  end if;
  if coalesce(v_url_c, '') <> '' then
    select status, content into v_st, v_txt_c from extensions.http_get(v_url_c);
    if v_st <> 200 then v_txt_c := null; end if;
  end if;

  -- 'if exists' porque dos llamadas dentro de la MISMA transaccion chocarian:
  -- la temp table se borra al commit, no al salir de la funcion.
  drop table if exists _dup;
  create temp table _dup on commit drop as
  with t as (
    select 'ADMIN'::text as h, regexp_replace(coalesce(j->>'CEDULA',''), '\D', '', 'g') as cedula,
           nullif(upper(btrim(coalesce(j->>'ESTADO', ''))), '') as estado,
           public._f_cl(j->>'FECHA INGRESO') as ingreso,
           btrim(regexp_replace(upper(coalesce(j->>'APELLIDOS Y NOMBRE', '')), '\s+', ' ', 'g')) as nombre
      from public.csv_a_json(coalesce(v_txt_a, '')) j
    union all
    select 'CONDUCTORES', regexp_replace(coalesce(j->>'CEDULA',''), '\D', '', 'g'),
           nullif(upper(btrim(coalesce(j->>'ESTADO', ''))), ''),
           public._f_cl(j->>'FECHA INGRESO'),
           btrim(regexp_replace(upper(coalesce(j->>'APELLIDOS Y NOMBRE', '')), '\s+', ' ', 'g'))
      from public.csv_a_json(coalesce(v_txt_c, '')) j),
  d as (select cedula from t where length(cedula) between 4 and 15 group by cedula having count(distinct h) = 2),
  -- la fila que usaria cada hoja (la misma regla de _ok, mas abajo)
  m as (select distinct on (t.cedula, t.h) t.cedula, t.h, t.estado, t.ingreso
          from t join d on d.cedula = t.cedula
         where t.nombre <> '' and t.estado in ('ACTIVO', 'INACTIVO')
         order by t.cedula, t.h, (t.estado = 'ACTIVO') desc, t.ingreso desc nulls last)
  select d.cedula,
         (select m.h from m where m.cedula = d.cedula
           order by (m.estado = 'ACTIVO') desc, m.ingreso desc nulls last, (m.h = 'ADMIN') desc limit 1) as gana,
         coalesce((select count(*) = 2
                          and count(distinct ((m.estado = 'ACTIVO'), coalesce(m.ingreso, '0001-01-01'::date))) = 1
                     from m where m.cedula = d.cedula), false) as empate
    from d;
  select count(*) into v_dup from _dup;

  for v_hoja in
    select 'ADMIN' as origen, 'ADMINISTRATIVO' as tipo, v_url_a as url
    union all
    select 'CONDUCTORES', 'CONDUCTOR', v_url_c
  loop
    continue when coalesce(v_hoja.url, '') = '';
    v_txt := case when v_hoja.origen = 'ADMIN' then v_txt_a else v_txt_c end;
    if v_txt is null then
      insert into public.perfil_sync_log (hoja, leidas, nuevas, cambios, invalidas, aplicado, detalle)
      values (v_hoja.origen, 0, 0, 0, 0, p_aplicar, 'no se pudo descargar');
      v_res := v_res || jsonb_build_object('hoja', v_hoja.origen, 'error', 'no se pudo descargar');
      continue;
    end if;

    -- Las filas de la hoja, ya limpias y con la cedula como llave
    create temp table _f on commit drop as
    select regexp_replace(coalesce(j->>'CEDULA', ''), '\D', '', 'g')            as cedula,
           btrim(regexp_replace(upper(coalesce(j->>'APELLIDOS Y NOMBRE', '')), '\s+', ' ', 'g')) as nombre,
           nullif(upper(btrim(coalesce(j->>'ESTADO', ''))), '')                 as estado,
           nullif(upper(btrim(coalesce(j->>'CARGO', ''))), '')                  as cargo,
           nullif(upper(btrim(coalesce(j->>'AREA', ''))), '')                   as area,
           nullif(upper(btrim(coalesce(j->>'TIPO DE CONTRATO', ''))), '')       as tipo_contrato,
           public._f_cl(j->>'FECHA INGRESO')                                    as fecha_ingreso,
           public._f_cl(j->>'FECHA RETIRO COMPANIA')                            as fecha_retiro_a,
           public._f_cl(j->>'FECHA RETIRO COMPANA')                             as fecha_retiro_b,
           nullif(regexp_replace(coalesce(j->>'SALARIO', ''), '[^0-9]', '', 'g'), '')::numeric as salario,
           nullif(upper(btrim(coalesce(j->>'CENTRO COSTOS', ''))), '')          as centro_costos,
           nullif(upper(btrim(coalesce(j->>'NOMBRE PROPIETARIO', ''))), '')     as nombre_propietario,
           nullif(upper(btrim(coalesce(j->>'PLACA', ''))), '')                  as placa,
           nullif(upper(btrim(coalesce(j->>'CODIGO', ''))), '')                 as codigo,
           nullif(lower(btrim(coalesce(j->>'CORREO ELECTRONICO', ''))), '')     as correo,
           public._cel_cl(j->>'CELULAR')                                        as celular,
           public._cel_cl(j->>'TELEFONO')                                       as telefono,
           nullif(btrim(coalesce(j->>'KEY', '')), '')                           as key_appsheet,
           nullif(upper(btrim(coalesce(j->>'NOVEDAD DE RETIRO', ''))), '')      as novedad_retiro,
           nullif(upper(btrim(coalesce(j->>'CATEGORIA LICENCIA', ''))), '')     as categoria_licencia,
           nullif(btrim(coalesce(j->>'NUMERO LICENCIA DE CONDUCCION', '')), '') as numero_licencia,
           public._f_cl(j->>'FECHA DE EXPEDICION')                              as licencia_expedicion,
           public._f_cl(j->>'FECHA DE VENCIMIENTO')                             as licencia_vencimiento,
           nullif(upper(btrim(coalesce(j->>'RESTRICCIONES LICENCIA', ''))), '') as restricciones_licencia,
           nullif(upper(btrim(coalesce(j->>'ESTADO CONDUCTOR', ''))), '')       as estado_restriccion,
           nullif(upper(btrim(coalesce(j->>'MOTIVO RESTRICCION', ''))), '')     as motivo_restriccion,
           public._perfil_cesantias(coalesce(j->>'FONDO DE CESANTIAS', j->>'FONDO CESANTIAS', j->>'CESANTIAS')) as fondo_cesantias
      from public.csv_a_json(v_txt) j;

    select count(*) into v_leidas from _f;

    -- Se descarta lo que no sirve: sin cedula, sin nombre o con un estado que no es de la casa.
    -- La hoja trae la MISMA persona varias veces (una fila por vinculacion: 379 repetidas en
    -- conductores). Se queda la vinculacion vigente: primero la que esta ACTIVO y, entre
    -- iguales, la de ingreso mas reciente. Asi un reingreso no revive una fecha de retiro vieja.
    create temp table _ok on commit drop as
    select distinct on (cedula) *,
           coalesce(fecha_retiro_a, fecha_retiro_b) as fecha_retiro
      from _f
     where length(cedula) between 4 and 15
       and nombre <> ''
       and estado in ('ACTIVO', 'INACTIVO')
     order by cedula, (estado = 'ACTIVO') desc, fecha_ingreso desc nulls last;

    select v_leidas - count(*) into v_malas from _ok;  -- casi todas son repetidas, no malas

    -- sql/290: quien esta en las dos hojas se toma solo de la que gana
    delete from _ok o using _dup d
     where d.cedula = o.cedula and d.gana is not null and d.gana <> v_hoja.origen;

    select count(*) into v_nuevas from _ok o
     where not exists (select 1 from public.perfilsociodemografico p where p.cedula = o.cedula);

    select count(*) into v_cambios from _ok o
      join public.perfilsociodemografico p on p.cedula = o.cedula
     where o.cedula not in (select cedula from _dup where empate)
       -- sql/290: se cuenta lo que de verdad se escribe (si la hoja trae vacio lo que se conserva,
       -- como placa o propietario, no es un cambio; antes salian «6 cambios» en cada corrida)
       and (o.estado, o.cargo, coalesce(o.area, p.area), coalesce(o.tipo_contrato, p.tipo_contrato),
            coalesce(o.fecha_ingreso, p.fecha_ingreso), o.fecha_retiro,
            coalesce(o.salario, p.salario), coalesce(o.centro_costos, p.centro_costos), coalesce(o.placa, p.placa),
            coalesce(o.nombre_propietario, p.nombre_propietario), o.novedad_retiro,
            case when p.tipo in ('CONDUCTOR', 'ADMINISTRATIVO') then v_hoja.tipo else p.tipo end)
           is distinct from
           (p.estado, p.cargo, p.area, p.tipo_contrato, p.fecha_ingreso, p.fecha_retiro,
            p.salario, p.centro_costos, p.placa, p.nombre_propietario, p.novedad_retiro, p.tipo);

    if p_aplicar then
      -- Altas
      insert into public.perfilsociodemografico
        (cedula, nombre, tipo, origen, estado, cargo, area, tipo_contrato, fecha_ingreso, fecha_retiro,
         salario, centro_costos, nombre_propietario, placa, codigo, correo, celular, telefono,
         key_appsheet, novedad_retiro, categoria_licencia, numero_licencia, licencia_expedicion,
         licencia_vencimiento, restricciones_licencia, estado_restriccion, motivo_restriccion, fondo_cesantias)
      select o.cedula, o.nombre, v_hoja.tipo, v_hoja.origen, o.estado, o.cargo, o.area, o.tipo_contrato,
             o.fecha_ingreso, o.fecha_retiro, o.salario, o.centro_costos, o.nombre_propietario, o.placa,
             o.codigo, o.correo, o.celular, o.telefono, o.key_appsheet, o.novedad_retiro,
             o.categoria_licencia, o.numero_licencia, o.licencia_expedicion, o.licencia_vencimiento,
             o.restricciones_licencia, o.estado_restriccion, o.motivo_restriccion, o.fondo_cesantias
        from _ok o
       where not exists (select 1 from public.perfilsociodemografico p where p.cedula = o.cedula);

      -- Cambios. Lo laboral manda la hoja; el contacto solo se rellena si falta; lo personal
      -- (direccion, familia, estudios) no se toca.
      update public.perfilsociodemografico p set
        nombre = o.nombre,
        estado = o.estado,
        cargo = case when exists (select 1 from _dup d where d.cedula = o.cedula and d.empate)
                     then p.cargo else o.cargo end,
        area  = case when exists (select 1 from _dup d where d.cedula = o.cedula and d.empate)
                     then p.area else coalesce(o.area, p.area) end,
        -- sql/290: el tipo lo da la hoja donde esta (paso de conductor a administrativo o al reves)
        tipo  = case when p.tipo in ('CONDUCTOR', 'ADMINISTRATIVO')
                      and not exists (select 1 from _dup d where d.cedula = o.cedula and d.empate)
                     then v_hoja.tipo else p.tipo end,
        tipo_contrato = coalesce(o.tipo_contrato, p.tipo_contrato),
        fecha_ingreso = coalesce(o.fecha_ingreso, p.fecha_ingreso),
        fecha_retiro = o.fecha_retiro,
        salario = coalesce(o.salario, p.salario),
        centro_costos = coalesce(o.centro_costos, p.centro_costos),
        nombre_propietario = coalesce(o.nombre_propietario, p.nombre_propietario),
        placa = coalesce(o.placa, p.placa),
        codigo = coalesce(o.codigo, p.codigo),
        novedad_retiro = o.novedad_retiro,
        correo = coalesce(p.correo, o.correo),
        celular = coalesce(p.celular, o.celular),
        telefono = coalesce(p.telefono, o.telefono),
        key_appsheet = coalesce(p.key_appsheet, o.key_appsheet),
        categoria_licencia = case when (p.licencia_vencimiento > o.licencia_vencimiento and exists (select 1 from public.licencia_actualizaciones la where la.cedula = p.cedula and la.estado = 'APROBADO' and la.nueva_fecha = p.licencia_vencimiento)) then p.categoria_licencia else coalesce(o.categoria_licencia, p.categoria_licencia) end,  -- sql/236
        numero_licencia = case when (p.licencia_vencimiento > o.licencia_vencimiento and exists (select 1 from public.licencia_actualizaciones la where la.cedula = p.cedula and la.estado = 'APROBADO' and la.nueva_fecha = p.licencia_vencimiento)) then p.numero_licencia else coalesce(o.numero_licencia, p.numero_licencia) end,  -- sql/236
        licencia_expedicion = case when (p.licencia_vencimiento > o.licencia_vencimiento and exists (select 1 from public.licencia_actualizaciones la where la.cedula = p.cedula and la.estado = 'APROBADO' and la.nueva_fecha = p.licencia_vencimiento)) then p.licencia_expedicion else coalesce(o.licencia_expedicion, p.licencia_expedicion) end,  -- sql/236
        licencia_vencimiento = case when (p.licencia_vencimiento > o.licencia_vencimiento and exists (select 1 from public.licencia_actualizaciones la where la.cedula = p.cedula and la.estado = 'APROBADO' and la.nueva_fecha = p.licencia_vencimiento)) then p.licencia_vencimiento else coalesce(o.licencia_vencimiento, p.licencia_vencimiento) end,  -- sql/236
        restricciones_licencia = coalesce(o.restricciones_licencia, p.restricciones_licencia),
        estado_restriccion = coalesce(o.estado_restriccion, p.estado_restriccion),
        motivo_restriccion = coalesce(o.motivo_restriccion, p.motivo_restriccion),
        fondo_cesantias = coalesce(o.fondo_cesantias, p.fondo_cesantias),
        -- Quien aparece en las dos hojas queda marcado como AMBOS
        origen = case when p.origen is distinct from v_hoja.origen and p.origen is not null
                      then 'AMBOS' else v_hoja.origen end
      from _ok o
      where p.cedula = o.cedula;
    end if;

    insert into public.perfil_sync_log (hoja, leidas, nuevas, cambios, invalidas, aplicado, detalle)
    values (v_hoja.origen, v_leidas, v_nuevas, v_cambios, v_malas, p_aplicar,
            case when p_aplicar then 'aplicado' else 'simulacro' end);

    v_res := v_res || jsonb_build_object('hoja', v_hoja.origen, 'leidas', v_leidas,
                                         'nuevas', v_nuevas, 'cambios', v_cambios,
                                         'repetidas_o_malas', v_malas);
    v_total_nuevas := v_total_nuevas + v_nuevas;
    v_total_cambios := v_total_cambios + v_cambios;
    drop table _f; drop table _ok;
  end loop;

  select jsonb_build_object('gana_admin', count(*) filter (where gana = 'ADMIN' and not empate),
                            'gana_conductores', count(*) filter (where gana = 'CONDUCTORES' and not empate),
                            'empate', count(*) filter (where empate))
    into v_dup_det from _dup;
  drop table if exists _dup;

  if p_aplicar then
    update public.perfil_fuente
       set ultima_carga = now(),
           ultimo_total = (select count(*) from public.perfilsociodemografico)
     where id = 1;
  end if;

  return jsonb_build_object('ok', true, 'aplicado', p_aplicar,
                            'nuevas', v_total_nuevas, 'cambios', v_total_cambios,
                            'en_las_dos_hojas', v_dup, 'en_las_dos_hojas_detalle', v_dup_det, 'hojas', v_res);
end $function$;

-- ---- 2) Limpieza de los reingresos falsos del vaiven ----
do $$
declare v_n int;
begin
  select count(*) into v_n from public.perfil_vinculaciones v
   where v.tipo_ingreso = 'REINGRESO'
     and exists (select 1 from public.perfil_vinculaciones e
                  where e.cedula = v.cedula and e.id < v.id and e.fecha_ingreso = v.fecha_ingreso);
  if v_n > 200 then
    raise exception 'Freno: % reingresos repetidos (se esperaban 179). No se borra nada.', v_n;
  end if;
  delete from public.perfil_vinculaciones v
   where v.tipo_ingreso = 'REINGRESO'
     and exists (select 1 from public.perfil_vinculaciones e
                  where e.cedula = v.cedula and e.id < v.id and e.fecha_ingreso = v.fecha_ingreso);
  get diagnostics v_n = row_count;
  raise notice 'Reingresos repetidos borrados: %', v_n;
end $$;
