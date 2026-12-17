-- 248: CONTROLES POR ROL EN LAS FUNCIONES QUE NO REVISABAN QUIÉN LAS LLAMA (17/12/2026).
--
-- Revisión del 17/12/2026: de las 489 funciones SECURITY DEFINER que se pueden llamar por la API, 84 no revisaban nada.
-- 32 son las de los links públicos a propósito (permisos, PQRSF, preoperacional, aspirantes, proveedores…: validan
-- cédula y fecha de nacimiento o un código) y 13 sí tenían control con otro nombre (_porteria_ok, _vig_puede…).
-- Las demás se arreglan aquí. Lo más delicado: `_crear_login` (crea una cuenta de acceso YA confirmada con el correo y
-- la clave que uno le pase) estaba abierta a internet (anon y PUBLIC). Se revisó: las 122 cuentas tienen perfil, no hay
-- ninguna creada por fuera.
--
-- Tres arreglos, sin cambiar lo que hace ninguna función:
--   1) Uso interno: las que solo llaman los crons u otras funciones del servidor (todas SECURITY DEFINER, corren como
--      postgres) dejan de estar en la API: sin permiso para anon, authenticated ni PUBLIC.
--   2) Fuera de internet: las que la app usa con sesión dejan de estar abiertas a anon/PUBLIC.
--   3) Control por rol: a las que la app sí llama y hacen algo delicado (despachar a SONAR, mandar correos, importar
--      tablas, consultar SONAR) se les agrega al comienzo la regla que ya aplica la pantalla. Se inserta EN EL SERVIDOR
--      (pg_get_functiondef + las líneas nuevas): ningún cuerpo sale de la base (dos tienen la dirección del webhook).
--      Los crons y las funciones del servidor siguen pasando (es_consola, service_role).
-- Antes de escribir esto se revisó en el registro del API (3 días) quién llama a cada una: ningún sistema externo llama a
-- las del punto 1, y todo lo del punto 3 viene de la app.

-- @@ 1) Ayudantes ---------------------------------------------------------------------------------------------------------
-- ¿La llamada viene del propio servidor (pg_cron, consola, otra función sin sesión) o de la llave de servicio?
create or replace function public._api_interna()
returns boolean language sql stable security definer set search_path to 'public'
as $$ select public.es_consola() or coalesce(auth.role(), '') = 'service_role' $$;
revoke all on function public._api_interna() from public, anon, authenticated;

-- ¿Puede consultar en SONAR este mId? El personal sí (como hoy: la revisión de viajes y el vigilante consultan viajes
-- viejos de buses que hoy andan en otra ruta, así que no se amarra a la ruta); el afiliado solo sus buses (sql/123).
create or replace function public._api_ve_mid(p_mid text)
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select public._api_interna()
      or exists (select 1 from public.perfiles p where p.id = auth.uid() and p.activo and p.rol <> 'afiliado')
      or ((select public.es_afiliado()) and exists (
            select 1 from public.ubicaciones u
             where u.mid = p_mid and btrim(u.movil) = any (public.mis_moviles_afiliado())))
$$;
revoke all on function public._api_ve_mid(text) from public, anon, authenticated;

-- @@ 2) Solo uso interno (crons y otras funciones del servidor) --------------------------------------------------------
do $do$
declare f text;
begin
  foreach f in array array[
    'public._crear_login(text,text,text)',                         -- crea cuentas: la usan admin_crear_usuario y compañía
    'public._control_laureles_core(date)', 'public._control_vivo_leer(text,date)', 'public._despachos_realizados(date,date)',
    'public._pax_dia_movil(text,date)', 'public._probe_laureles(date)', 'public.resolver_ruta_id(text)',
    'public.procesar_geocercas()', 'public.sync_pasajeros_dia(integer,integer)', 'public.sync_ubicaciones()',   -- crons
    'public.resumen_vencimientos_diario(integer,boolean,text)',     -- manda correo; nadie la llama hoy
    'public.colilla_analizar(text,text,text,date,numeric,text)', 'public.colilla_guardar(text,text,jsonb)',
    'public.colilla_identificar(text,text)'                         -- las reemplazó cartera_* (consignacion.html)
  ] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $do$;

-- @@ 3) Fuera de internet: la app las usa con sesión -------------------------------------------------------------------
do $do$
declare f text;
begin
  foreach f in array array[
    'public.doc_bloqueo_estado(text)', 'public.preventiva_bloqueo(text)', 'public.ultimo_despacho_vehiculo(bigint)',
    'public.integradas_pool_listar()', 'public.notificar_doc_vehiculo(jsonb)'
  ] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $do$;

-- @@ 4) Control por rol, insertado en el servidor ---------------------------------------------------------------------
-- Cada control va justo después del BEGIN principal y lleva la marca @guarda-248 (si ya la tiene, no se repite).
-- Se comprueba que la función nueva sea la vieja MÁS el control, nada más; si no, se para todo.
do $do$
declare r record; v_def text; v_ini text; v_src_antes text; v_src_despues text;
begin
  for r in select * from (values
    -- Despachar a SONAR y el correo de «despacho no confirmado»: los que despachan (pantallas de despacho).
    ('public.despachar_sonar(text,text,text,text,text)', $g$  -- @guarda-248: solo despachan administración, despachadores y monitores (y el servidor).
  if not (public._api_interna() or public.es_admin() or public.es_despachador() or public.es_auditor()) then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede despachar.');
  end if;
$g$),
    ('public.notificar_error_despacho(jsonb)', $g$  -- @guarda-248: el aviso lo mandan las pantallas de despacho (y el servidor).
  if not (public._api_interna() or public.es_admin() or public.es_despachador() or public.es_auditor()) then
    raise exception 'No autorizado' using errcode = '42501';
  end if;
$g$),
    -- El correo del documento del vehículo: la misma regla que guardar el documento (admin_guardar_doc_vehiculo).
    ('public.notificar_doc_vehiculo(jsonb)', $g$  -- @guarda-248: la misma regla de admin_guardar_doc_vehiculo (y el servidor).
  if not (public._api_interna() or public.es_admin() or public.es_despachador()) then
    raise exception 'No autorizado' using errcode = '42501';
  end if;
$g$),
    -- Sincronizar la flota: el cron y el botón de Vehículos GPS (solo administración).
    ('public.sync_moviles()', $g$  -- @guarda-248: el cron y el botón de Vehículos GPS (solo administración).
  if not (public._api_interna() or public.es_admin()) then
    return jsonb_build_object('ok', false, 'error', 'Solo administración puede sincronizar la flota.');
  end if;
$g$),
    -- Importar tablas: el botón Importar es solo de administración.
    ('public.importar_despachos(jsonb)', $g$  -- @guarda-248: el botón Importar es solo de administración.
  if not (public._api_interna() or public.es_admin()) then
    raise exception 'Solo administración puede importar.' using errcode = '42501';
  end if;
$g$),
    ('public.importar_horarios(jsonb)', $g$  -- @guarda-248: el botón Importar es solo de administración.
  if not (public._api_interna() or public.es_admin()) then
    raise exception 'Solo administración puede importar.' using errcode = '42501';
  end if;
$g$),
    ('public.importar_resumen(jsonb)', $g$  -- @guarda-248: el botón Importar es solo de administración.
  if not (public._api_interna() or public.es_admin()) then
    raise exception 'Solo administración puede importar.' using errcode = '42501';
  end if;
$g$),
    -- Consultas a SONAR por mId: el personal y el servidor; el afiliado solo sus buses.
    ('public.despachos_sonar(text,text,text)', $g$  -- @guarda-248: el personal y el servidor; el afiliado solo sus buses.
  if not public._api_ve_mid(p_mid) then
    return jsonb_build_object('ok', false, 'error', 'Ese móvil no está entre los que puede consultar.');
  end if;
$g$),
    ('public.ruta_actual_sonar(text)', $g$  -- @guarda-248: el personal y el servidor; el afiliado solo sus buses.
  if not public._api_ve_mid(p_mid) then
    return jsonb_build_object('ok', false, 'error', 'Ese móvil no está entre los que puede consultar.');
  end if;
$g$)
  ) t(f, guarda) loop
    v_def := pg_get_functiondef(r.f::regprocedure);
    if strpos(v_def, '@guarda-248') > 0 then continue; end if;
    select prosrc into v_src_antes from pg_proc where oid = r.f::regprocedure;
    v_ini := (regexp_match(v_def, '^(.*?\$function\$.*?\n[[:blank:]]*begin[[:blank:]]*\n)', 'i'))[1];
    if v_ini is null then raise exception 'No encontré el BEGIN principal de %', r.f; end if;
    -- Que sea el PRIMER begin del cuerpo (el principal), no uno de un bloque interno.
    if (select count(1) from regexp_matches(substr(v_ini, strpos(v_ini, '$function$')), '\mbegin\M', 'gi')) <> 1 then
      raise exception 'El BEGIN principal de % no está solo en su renglón: revisar a mano', r.f;
    end if;
    execute v_ini || r.guarda || substr(v_def, length(v_ini) + 1);
    select prosrc into v_src_despues from pg_proc where oid = r.f::regprocedure;
    if replace(v_src_despues, r.guarda, '') is distinct from v_src_antes or strpos(v_src_despues, r.guarda) = 0 then
      raise exception 'La función % no quedó igual más el control: no se aplica nada', r.f;
    end if;
  end loop;
end $do$;

-- @@ 5) Comprobación (solo lee) -----------------------------------------------------------------------------------------
select jsonb_build_object(
  'internas_con_permiso', (select count(1) from unnest(array[
      'public._crear_login(text,text,text)', 'public._control_laureles_core(date)', 'public._control_vivo_leer(text,date)',
      'public._despachos_realizados(date,date)', 'public._pax_dia_movil(text,date)', 'public._probe_laureles(date)',
      'public.resolver_ruta_id(text)', 'public.procesar_geocercas()', 'public.sync_pasajeros_dia(integer,integer)',
      'public.sync_ubicaciones()', 'public.resumen_vencimientos_diario(integer,boolean,text)',
      'public.colilla_analizar(text,text,text,date,numeric,text)', 'public.colilla_guardar(text,text,jsonb)',
      'public.colilla_identificar(text,text)', 'public._api_interna()', 'public._api_ve_mid(text)']) f
     where has_function_privilege('anon', f::regprocedure, 'execute') or has_function_privilege('authenticated', f::regprocedure, 'execute')),
  'con_sesion_abiertas_a_internet', (select count(1) from unnest(array[
      'public.doc_bloqueo_estado(text)', 'public.preventiva_bloqueo(text)', 'public.ultimo_despacho_vehiculo(bigint)',
      'public.integradas_pool_listar()', 'public.notificar_doc_vehiculo(jsonb)']) f
     where has_function_privilege('anon', f::regprocedure, 'execute') or not has_function_privilege('authenticated', f::regprocedure, 'execute')),
  'con_control', (select count(1) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public' and p.prosrc like '%@guarda-248%'),
  'crons_siguen', (select count(1) from cron.job where active)
) as comprobacion;
