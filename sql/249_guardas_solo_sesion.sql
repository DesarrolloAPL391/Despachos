-- 249: SEGUNDA REVISIÓN — funciones que solo pedían «tener sesión» (17/12/2026). Sigue a sql/248.
--
-- De las 475 funciones SECURITY DEFINER que una cuenta con sesión puede llamar, 31 solo revisaban `auth.uid()`/`auth.email()`
-- sin mirar el rol. 20 están bien así porque solo tocan lo de quien llama (mis buses, mis avisos, el latido de la sesión,
-- mi registro de ingreso…) o ya tienen otra regla (buscar_movil_por_placa responde a una sola cuenta). Las otras se
-- arreglan aquí con la misma regla del menú de la app — nadie que trabaja normal pierde nada:
--   * 🛂 Control Laureles / Av. Oriental (ver y registrar el QR): administración, monitores y despachadores.
--   * 🟢 Rutas en vivo: administración, monitores y despachadores.
--   * 🕒 Cumplimiento por puntos (malla, consulta a SONAR): administración y monitores.
--   * 📡 Despachos SONAR por ruta: solo administración.
--   * Recorrido del bus y 🛰️ estado en vivo (por mId): el personal; el afiliado solo sus buses (_api_ve_mid de sql/248).
--   * Verificar el viaje antes de reintentar un despacho: los que despachan (administración, despachadores y monitores).
--   * rutas_en_vivo: la reemplazó linea_en_vivo y nadie la llama → solo uso interno.
--   * registrar_sesion / registrar_cierre: dejan de estar abiertas a internet (sin sesión, registrar_cierre dejaba una
--     fila vacía de «cierre» en la Auditoría de accesos).
-- Antes de escribir esto se revisó el registro del API (3 días): todas las llamadas vienen de la app con sesión.
-- El control se inserta EN EL SERVIDOR (igual que sql/248) y se comprueba que cada función quede igual más el control.

-- @@ 1) Cerrar lo que no se usa y lo que no debe estar en internet --------------------------------------------------------
revoke all on function public.rutas_en_vivo() from public, anon, authenticated;
revoke all on function public.registrar_cierre() from public, anon;
grant execute on function public.registrar_cierre() to authenticated;
revoke all on function public.registrar_sesion(text) from public, anon;
grant execute on function public.registrar_sesion(text) to authenticated;

-- @@ 2) Control por rol en las plpgsql (después del BEGIN principal, marca @guarda-249; hay cuerpos con \r\n) -----------
do $do$
declare r record; v_def text; v_ini text; v_src_antes text; v_src_despues text;
begin
  for r in select * from (values
    ('public.control_laureles(date)', $g$  -- @guarda-249: el control lo ven administración, monitores y despachadores (como el menú) y el servidor.
  if not (public._api_interna() or public.es_admin() or public.es_auditor() or public.es_despachador()) then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no tiene acceso a este control.');
  end if;
$g$),
    ('public.control_oriental(date)', $g$  -- @guarda-249: el control lo ven administración, monitores y despachadores (como el menú) y el servidor.
  if not (public._api_interna() or public.es_admin() or public.es_auditor() or public.es_despachador()) then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no tiene acceso a este control.');
  end if;
$g$),
    ('public.registrar_checkin_laureles(bigint,date,text,text,text,text,boolean)', $g$  -- @guarda-249: registran el QR quienes ven el control (administración, monitores y despachadores).
  if not (public._api_interna() or public.es_admin() or public.es_auditor() or public.es_despachador()) then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no tiene acceso a este control.');
  end if;
$g$),
    ('public.registrar_checkin_oriental(bigint,date,text,text,text,text,boolean)', $g$  -- @guarda-249: registran el QR quienes ven el control (administración, monitores y despachadores).
  if not (public._api_interna() or public.es_admin() or public.es_auditor() or public.es_despachador()) then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no tiene acceso a este control.');
  end if;
$g$),
    ('public.malla_cumplimiento(text,date)', $g$  -- @guarda-249: Cumplimiento por puntos es de administración y monitores (y el servidor).
  if not (public._api_interna() or public.es_admin() or public.es_auditor()) then
    return jsonb_build_object('ok', false, 'error', 'Cumplimiento por puntos: solo administración y monitores.');
  end if;
$g$),
    ('public.despachos_sonar_ruta(text,date)', $g$  -- @guarda-249: Despachos SONAR es solo de administración (y el servidor).
  if not (public._api_interna() or public.es_admin()) then
    return jsonb_build_object('ok', false, 'error', 'Solo administración.');
  end if;
$g$),
    ('public.recorrido_bus(text,bigint,bigint,date,text)', $g$  -- @guarda-249: el personal y el servidor; el afiliado solo sus buses.
  if not public._api_ve_mid(p_mid) then
    return jsonb_build_object('ok', false, 'error', 'Ese móvil no está entre los que puede consultar.');
  end if;
$g$),
    ('public.estado_sonar_en_vivo(text,date,bigint)', $g$  -- @guarda-249: el personal y el servidor; el afiliado solo sus buses.
  if not public._api_ve_mid(p_mid) then
    return jsonb_build_object('ok', false, 'error', 'Ese móvil no está entre los que puede consultar.');
  end if;
$g$),
    ('public.verificar_viaje_sonar(text,text,text,date)', $g$  -- @guarda-249: la usan los que despachan, antes de reintentar (y el servidor).
  if not (public._api_interna() or public.es_admin() or public.es_despachador() or public.es_auditor()) then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede despachar.');
  end if;
$g$)
  ) t(f, guarda) loop
    v_def := pg_get_functiondef(r.f::regprocedure);
    if strpos(v_def, '@guarda-249') > 0 then continue; end if;
    select prosrc into v_src_antes from pg_proc where oid = r.f::regprocedure;
    v_ini := (regexp_match(v_def, '^(.*?\$function\$.*?\n[[:blank:]]*begin[[:blank:]]*\r?\n)', 'i'))[1];
    if v_ini is null then raise exception 'No encontré el BEGIN principal de %', r.f; end if;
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

-- @@ 3) linea_en_vivo (es SQL, sin BEGIN): una condición más en su CASE, justo después de la de «sin sesión» -------------
do $do$
declare
  v_def text; v_antes text; v_despues text;
  v_ancla constant text := $a$when auth.uid() is null then jsonb_build_object('ok', false, 'error', 'No autenticado.')$a$;
  v_mas constant text := $m$
    -- @guarda-249: Rutas en vivo es de administración, monitores y despachadores (como el menú).
    when not (public.es_admin() or public.es_auditor() or public.es_despachador()) then jsonb_build_object('ok', false, 'error', 'Esta cuenta no ve las rutas en vivo.')$m$;
begin
  v_def := pg_get_functiondef('public.linea_en_vivo()'::regprocedure);
  if strpos(v_def, '@guarda-249') > 0 then return; end if;
  if (length(v_def) - length(replace(v_def, v_ancla, ''))) / length(v_ancla) <> 1 then
    raise exception 'linea_en_vivo cambió: no encuentro una sola vez la condición de «sin sesión»';
  end if;
  select prosrc into v_antes from pg_proc where oid = 'public.linea_en_vivo()'::regprocedure;
  execute replace(v_def, v_ancla, v_ancla || v_mas);
  select prosrc into v_despues from pg_proc where oid = 'public.linea_en_vivo()'::regprocedure;
  if v_despues is distinct from replace(v_antes, v_ancla, v_ancla || v_mas) then
    raise exception 'linea_en_vivo no quedó igual más el control: no se aplica nada';
  end if;
end $do$;

-- @@ 4) Comprobación (solo lee) -----------------------------------------------------------------------------------------
select jsonb_build_object(
  'con_control_249', (select count(1) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'public' and p.prosrc like '%@guarda-249%'),
  'rutas_en_vivo_cerrada', not has_function_privilege('authenticated', 'public.rutas_en_vivo()', 'execute')
                           and not has_function_privilege('anon', 'public.rutas_en_vivo()', 'execute'),
  'sesion_fuera_de_internet', not has_function_privilege('anon', 'public.registrar_cierre()', 'execute')
                              and not has_function_privilege('anon', 'public.registrar_sesion(text)', 'execute')
                              and has_function_privilege('authenticated', 'public.registrar_cierre()', 'execute')
                              and has_function_privilege('authenticated', 'public.registrar_sesion(text)', 'execute'),
  'crons_siguen', (select count(1) from cron.job where active)
) as comprobacion;
