-- =============================================================================
-- sql/265 · 🛰️ Conductor para SONAR: se comprueba EN SONAR, consultando por la cédula (21/12/2026)
-- =============================================================================
-- Pedidos: «¿no se puede comprobar desde SONAR por medio de la consulta de los conductores?» y «la notificación
-- debe tener estos datos para que ellos lo ingresen a SONAR: el nombre, cédula, el vh y el código».
--
-- SONAR tiene GET_Drivers_v2 con el documento (DrvDoc): trae solo ese conductor. Medido el 21/12: 1,6 s con un
-- conductor que existe y 0,3 s con uno que no (la lista completa, GET_Drivers, tarda 6 a 23 s y trae 1.500). Las
-- cédulas en SONAR están solo con números (921 de 922 habilitados). Es SOLO LECTURA (GET_*).
--
-- 1) «✅ Ya está en SONAR» consulta SONAR en ese momento (una sola llamada, máximo 4 s: cabe en los 8 s de la
--    sesión). Solo se acepta si SONAR lo muestra habilitado y con su código; si no, la tarea sigue abierta y se le
--    dice al monitor qué falta. Si SONAR no responde a tiempo, queda CONFIRMADA y la revisión de abajo lo decide.
-- 2) Cron cada 2 minutos (sonar-ingreso-revisar, hasta 10 consultas de máximo 5 s):
--    · la tarea nueva se consulta ANTES de avisar: si SONAR ya lo tiene (12 de 31 nuevos de sept–dic ya estaban),
--      se cierra sola y a Control no le llega nada; si no, se avisa a los monitores;
--    · las pendientes se vuelven a consultar (cada 4 min la primera hora, cada 15 el primer día, después cada hora):
--      si alguien lo creó en SONAR, se cierra sola y desaparece de las pantallas;
--    · las confirmadas sin respuesta de SONAR: verificadas o reabiertas.
--    Si SONAR no responde, la alerta sale igual: no se frena el aviso por SONAR.
-- 3) Se decide con lo que SONAR contesta en ese momento (no con la lista de la noche, que puede estar vieja).
--    Lo que trae se guarda también en conductores_sonar (mismo mapeo de sync_conductores_core): el conductor nuevo
--    sale enseguida en la lista del despacho, sin esperar a la sincronización de las 3 a. m. Lo que SONAR no
--    devuelve NO se toca aquí (las bajas las decide la lista completa).
-- 4) La notificación lleva nombre, cédula, vehículo (móvil y placa del Perfil) y código.
--    El vehículo NO se exige para cerrar: en SONAR solo 244 de 922 conductores habilitados tienen vehículo y en
--    126 de 231 coincide con el del Perfil. La tarjeta muestra qué vehículo tiene SONAR, como información.
-- 5) Reemplaza la comprobación de sql/264 con la lista completa (cron sonar-ingreso-verificar y el pg_cron de un
--    solo uso al confirmar).
-- =============================================================================

set lock_timeout = '5s';

alter table public.sonar_ingresos
  add column if not exists avisado_en      timestamptz,
  add column if not exists verificado_por  text,          -- 'SONAR' (se cerró solo) o 'CONFIRMACION' (el monitor + SONAR)
  add column if not exists ultima_consulta timestamptz,
  add column if not exists consulta_ok     boolean,
  add column if not exists sonar_consulta  jsonb;         -- lo que SONAR contestó la última vez que respondió

-- ---------------------------------------------------------------- el vehículo del Perfil (móvil y placa)
create or replace function public._sonar_vehiculo(p_placa text)
returns jsonb
language sql
stable
security definer
set search_path to 'public'
as $function$
  select case when nullif(btrim(p_placa), '') is null then null else jsonb_build_object(
    'placa', upper(btrim(p_placa)),
    'movil', (select btrim(pa.numero_interno) from public.parque_automotor pa
               where upper(replace(pa.placa, ' ', '')) = upper(replace(p_placa, ' ', '')) limit 1)) end;
$function$;
revoke all on function public._sonar_vehiculo(text) from public, anon, authenticated;

-- ---------------------------------------------------------------- la consulta por cédula
-- Devuelve {ok, encontrados, estado NO_ESTA|DESHABILITADO|CODIGO_DISTINTO|HABILITADO, status, codigo, nombre,
-- movil_sonar, consultado_en, ms}. La regla del estado es la misma de _sonar_estado (sql/264), pero con lo que
-- SONAR acaba de mandar.
create or replace function public._sonar_consultar_cedula(p_cedula text, p_codigo text, p_timeout_ms int default 4000)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'extensions', 'vault'
as $function$
declare
  v_ced text := public._sonar_ced(p_cedula);
  v_cod text := btrim(coalesce(p_codigo, ''));
  v_user text; v_pass text; v_url text; v_ns text; v_env text;
  v_resp extensions.http_response; v_doc xml; v_dr jsonb; v_n int := 0; t0 timestamptz := clock_timestamp();
  b record; v_est text;
begin
  if v_ced = '' then return jsonb_build_object('ok', false, 'error', 'sin cédula'); end if;
  select decrypted_secret into v_user from vault.decrypted_secrets where name = 'SONAR_USER';
  select decrypted_secret into v_pass from vault.decrypted_secrets where name = 'SONAR_PASSWORD';
  select decrypted_secret into v_url  from vault.decrypted_secrets where name = 'SONAR_URL';
  select decrypted_secret into v_ns   from vault.decrypted_secrets where name = 'SONAR_NAMESPACE';
  v_ns := coalesce(v_ns, 'http://sonaravl.com/webservices/');
  perform set_config('http.timeout_msec', greatest(1000, least(coalesce(p_timeout_ms, 4000), 10000))::text, true);
  v_env := '<?xml version="1.0" encoding="utf-8"?><soap:Envelope xmlns:soap="http://schemas.xmlsoap.org/soap/envelope/"><soap:Body><GET_Drivers_v2 xmlns="' || v_ns || '">'
    || '<User>' || v_user || '</User><Password>' || v_pass || '</Password><FleetId>990</FleetId><DrvId></DrvId><DrvDoc>' || v_ced || '</DrvDoc>'
    || '</GET_Drivers_v2></soap:Body></soap:Envelope>';
  select * into v_resp from extensions.http(('POST', v_url,
    array[extensions.http_header('SOAPAction', '"' || rtrim(v_ns, '/') || '/ServiceSoap/GET_Drivers_v2"')],
    'text/xml; charset=utf-8', v_env)::extensions.http_request);
  if v_resp.status <> 200 then
    return jsonb_build_object('ok', false, 'error', 'SONAR HTTP ' || v_resp.status, 'ms', round(extract(epoch from clock_timestamp() - t0) * 1000));
  end if;
  v_doc := xmlparse(document v_resp.content);

  -- solo los de ESA cédula (por si SONAR devolviera de más)
  select coalesce(jsonb_agg(to_jsonb(d)), '[]'::jsonb) into v_dr
    from (select nullif(trim(x.dr_id), '') dr_id, nullif(trim(x.cedula), '') cedula, nullif(trim(x.nombre), '') nombre,
                 nullif(trim(x.codigo), '') codigo, nullif(trim(x.cellphone), '') cellphone, nullif(trim(x.email), '') email,
                 nullif(trim(x.mid), '') mid, nullif(trim(x.status), '') status
            from xmltable(xmlnamespaces('http://sonaravl.com/webservices/' as n), '//n:Driver' passing v_doc
                   columns dr_id text path 'n:dr_Id', cedula text path 'n:dr_cedula', nombre text path 'n:dr_name', codigo text path 'n:dr_phone',
                           cellphone text path 'n:dr_cellphone', email text path 'n:dr_email', mid text path 'n:dr_mId', status text path 'n:dr_status') x
           where nullif(trim(x.dr_id), '') is not null and public._sonar_ced(x.cedula) = v_ced) d;
  v_n := jsonb_array_length(v_dr);

  insert into public.conductores_sonar (dr_id, cedula, nombre, codigo, cellphone, email, mid, status, sincronizado_en)
  select dr_id, cedula, nombre, codigo, cellphone, email, mid, status, now()
    from jsonb_to_recordset(v_dr) as y(dr_id text, cedula text, nombre text, codigo text, cellphone text, email text, mid text, status text)
  on conflict (dr_id) do update set
    cedula = excluded.cedula, nombre = excluded.nombre, codigo = excluded.codigo, cellphone = excluded.cellphone,
    email = excluded.email, mid = excluded.mid, status = excluded.status, sincronizado_en = now();

  select * into b
    from jsonb_to_recordset(v_dr) as y(dr_id text, codigo text, nombre text, mid text, status text)
   order by (y.status = 'ENABLED') desc, y.dr_id desc
   limit 1;
  if not found then v_est := 'NO_ESTA';
  elsif b.status is distinct from 'ENABLED' then v_est := 'DESHABILITADO';
  elsif v_cod ~ '^[0-9]+$' and ltrim(btrim(coalesce(b.codigo, '')), '0') is distinct from ltrim(v_cod, '0') then v_est := 'CODIGO_DISTINTO';
  else v_est := 'HABILITADO';
  end if;
  return jsonb_build_object('ok', true, 'encontrados', v_n, 'estado', v_est, 'status', b.status, 'codigo', b.codigo, 'nombre', b.nombre,
    'movil_sonar', case when b.mid is not null and b.mid <> '0'
                        then coalesce((select btrim(m.movil) from public.moviles_operacion m where m.mid = b.mid limit 1), 'otro') end,
    'consultado_en', now(), 'ms', round(extract(epoch from clock_timestamp() - t0) * 1000));
exception when others then
  return jsonb_build_object('ok', false, 'error', sqlerrm, 'ms', round(extract(epoch from clock_timestamp() - t0) * 1000));
end $function$;
revoke all on function public._sonar_consultar_cedula(text, text, int) from public, anon, authenticated;

-- ---------------------------------------------------------------- el aviso: nombre, cédula, vehículo y código
create or replace function public._sonar_ingreso_notificar(p_tarea bigint, p_reabre boolean default false)
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  t record; p record; v_veh jsonb; v_tit text; v_txt text; n int;
begin
  select * into t from public.sonar_ingresos where id = p_tarea;
  if not found or t.estado <> 'PENDIENTE' then return 0; end if;
  update public.sonar_ingresos set avisado_en = now() where id = p_tarea;
  if not coalesce((select avisar from public.sonar_ingreso_config where id = 1), false) then return 0; end if;
  select nombre, codigo, placa into p from public.perfilsociodemografico where cedula = t.cedula limit 1;
  v_veh := public._sonar_vehiculo(p.placa);
  v_tit := case when p_reabre then '⚠️ SONAR no muestra al conductor: revíselo'
                when t.tipo_ingreso = 'REINGRESO' then '🛰️ Reingreso: habilítelo en SONAR'
                else '🛰️ Conductor nuevo: ingréselo en SONAR' end;
  v_txt := left(
    'Nombre: ' || coalesce(nullif(btrim(p.nombre), ''), '(sin nombre en el Perfil)') ||
    ' · Cédula: ' || coalesce(nullif(public._sonar_ced(t.cedula), ''), btrim(t.cedula)) ||
    ' · Vehículo: ' || case when v_veh is null then 'sin vehículo en el Perfil'
                            when v_veh ->> 'movil' is not null then 'móvil ' || (v_veh ->> 'movil') || ' (' || (v_veh ->> 'placa') || ')'
                            else 'placa ' || (v_veh ->> 'placa') end ||
    ' · Código: ' || coalesce(nullif(btrim(p.codigo), ''), 'falta') ||
    case when p_reabre and t.motivo is not null then '. ' || t.motivo else '' end ||
    '. ' || case when t.tipo_ingreso = 'REINGRESO' then 'Habilítelo' else 'Ingréselo' end || ' en SONAR y confirme en la alerta.', 500);
  insert into public.notificaciones (lote, para, de, de_nombre, titulo, texto, modulo, urgente)
  select t.lote, u.id, null, 'Ingreso de personal', v_tit, v_txt, 'sonar_ingreso', true
    from public.perfiles u
   where u.rol = 'auditor' and u.activo and exists (select 1 from auth.users a where a.id = u.id);
  get diagnostics n = row_count;
  return n;
end $function$;
revoke all on function public._sonar_ingreso_notificar(bigint, boolean) from public, anon, authenticated;

-- ---------------------------------------------------------------- la tarea nace SIN avisar: primero se consulta SONAR
create or replace function public._sonar_ingreso_trg()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_ventana int;
  v_tid bigint;
  v_test text;
  v_cod text;
  v_origen text;
  v_viejo_ok boolean := false;
  v_nuevo_ok boolean;
begin
  begin
    -- Ya no aplica: dejó de ser conductor o se retiró antes de quedar en SONAR
    if tg_op = 'UPDATE' and (new.tipo is distinct from 'CONDUCTOR' or new.estado = 'INACTIVO' or new.fecha_retiro is not null) then
      update public.sonar_ingresos s
         set estado = 'ANULADO',
             motivo = case when new.tipo is distinct from 'CONDUCTOR' then 'Ya no es conductor'
                           else 'Se retiró antes de quedar en SONAR' end
       where s.vinculacion_id = new.id and s.estado in ('PENDIENTE', 'CONFIRMADO');
      if found then
        update public.notificaciones n set leida_en = now()
          from public.sonar_ingresos s
         where s.vinculacion_id = new.id and n.lote = s.lote and n.leida_en is null;
      end if;
      return null;
    end if;

    select ventana_dias into v_ventana from public.sonar_ingreso_config where id = 1;
    v_ventana := coalesce(v_ventana, 45);
    v_nuevo_ok := new.tipo = 'CONDUCTOR' and coalesce(new.estado, 'ACTIVO') = 'ACTIVO' and new.fecha_retiro is null
                  and new.fecha_ingreso is not null and new.fecha_ingreso >= current_date - v_ventana;
    if not v_nuevo_ok then return null; end if;
    if tg_op = 'UPDATE' then
      v_viejo_ok := old.tipo = 'CONDUCTOR' and coalesce(old.estado, 'ACTIVO') = 'ACTIVO' and old.fecha_retiro is null
                    and old.fecha_ingreso is not null and old.fecha_ingreso >= current_date - v_ventana;
      if v_viejo_ok then return null; end if;
    end if;

    select id, estado into v_tid, v_test from public.sonar_ingresos where vinculacion_id = new.id;
    if v_tid is not null and v_test <> 'ANULADO' then return null; end if;

    v_origen := case when auth.uid() is null or public._perfil_desde_hoja() then 'HOJA' else 'ERP' end;
    select codigo into v_cod from public.perfilsociodemografico where cedula = new.cedula limit 1;

    if v_tid is not null then
      update public.sonar_ingresos
         set estado = 'PENDIENTE', motivo = null, creado_en = now(), avisado_en = null, ultima_consulta = null,
             consulta_ok = null, sonar_consulta = null, verificado_por = null, verificado_en = null,
             sonar_al_crear = public._sonar_estado(new.cedula, v_cod) ->> 'estado'
       where id = v_tid;
    else
      insert into public.sonar_ingresos (vinculacion_id, cedula, tipo_ingreso, origen, registrado_por, sonar_al_crear)
      values (new.id, new.cedula, coalesce(new.tipo_ingreso, 'NUEVO'), v_origen,
              case when v_origen = 'ERP' then auth.uid() end,
              public._sonar_estado(new.cedula, v_cod) ->> 'estado')
      on conflict (vinculacion_id) do nothing;
    end if;
    -- El aviso lo da sonar_ingreso_revisar (cada 2 min) después de consultar SONAR: si ya lo tiene, no molesta a Control.
  exception when others then
    raise warning 'sonar_ingresos (vinculacion %): %', new.id, sqlerrm;   -- el ingreso sigue
  end;
  return null;
end $function$;
revoke all on function public._sonar_ingreso_trg() from public, anon, authenticated;

-- ---------------------------------------------------------------- el porqué de una reapertura
create or replace function public._sonar_ingreso_porque(p_est jsonb, p_cod text)
returns text
language sql
immutable
set search_path to 'public'
as $function$
  select case p_est ->> 'estado'
           when 'NO_ESTA' then 'SONAR no tiene a nadie con esa cédula.'
           when 'DESHABILITADO' then 'en SONAR está, pero deshabilitado.'
           when 'CODIGO_DISTINTO' then 'en SONAR tiene el código ' || coalesce(p_est ->> 'codigo', '(vacío)')
                                       || ' y el del ERP es ' || coalesce(nullif(btrim(p_cod), ''), '?') || '.'
           else 'SONAR no lo muestra.' end;
$function$;
revoke all on function public._sonar_ingreso_porque(jsonb, text) from public, anon, authenticated;

-- ---------------------------------------------------------------- la revisión contra SONAR (cron cada 2 min)
create or replace function public.sonar_ingreso_revisar()
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  t record; r jsonb; v_cod text; nc int := 0; nv int := 0; nr int := 0; na int := 0; v_ok boolean;
begin
  for t in
    select * from public.sonar_ingresos s
     where s.estado in ('PENDIENTE', 'CONFIRMADO')
       and (s.ultima_consulta is null
            or (s.estado = 'PENDIENTE' and s.avisado_en is null)
            or s.ultima_consulta < now() - case when s.estado = 'CONFIRMADO' or s.creado_en > now() - interval '1 hour' then interval '4 minutes'
                                                 when s.creado_en > now() - interval '1 day' then interval '15 minutes'
                                                 else interval '1 hour' end)
     order by (s.avisado_en is null) desc, s.creado_en
     limit 10
     for update skip locked
  loop
    select codigo into v_cod from public.perfilsociodemografico where cedula = t.cedula limit 1;
    r := public._sonar_consultar_cedula(t.cedula, v_cod, 5000);
    v_ok := coalesce((r ->> 'ok')::boolean, false);
    nc := nc + 1;
    update public.sonar_ingresos
       set ultima_consulta = now(), consulta_ok = v_ok, sonar_consulta = case when v_ok then r else sonar_consulta end
     where id = t.id;
    if v_ok and r ->> 'estado' = 'HABILITADO' then
      -- SONAR ya lo tiene: se cierra (si no se había avisado, a Control no le llega nada)
      update public.sonar_ingresos
         set estado = 'VERIFICADO', verificado_en = now(), motivo = null,
             verificado_por = case when t.estado = 'CONFIRMADO' then 'CONFIRMACION' else 'SONAR' end
       where id = t.id;
      update public.notificaciones set leida_en = now() where lote = t.lote and leida_en is null;
      nv := nv + 1;
    elsif v_ok and t.estado = 'CONFIRMADO' then
      update public.sonar_ingresos
         set estado = 'PENDIENTE', reaperturas = reaperturas + 1,
             motivo = left(coalesce(t.confirmado_nombre, 'Control') || ' lo confirmó el '
                      || to_char(t.confirmado_en at time zone 'America/Bogota', 'DD/MM HH24:MI') || ', pero '
                      || public._sonar_ingreso_porque(r, v_cod), 400)
       where id = t.id;
      perform public._sonar_ingreso_notificar(t.id, true);
      nr := nr + 1;
    elsif t.estado = 'PENDIENTE' and t.avisado_en is null then
      -- SONAR no lo tiene (o no respondió): ahora sí, a Control
      perform public._sonar_ingreso_notificar(t.id);
      na := na + 1;
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'consultas', nc, 'verificados', nv, 'reabiertos', nr, 'avisados', na);
end $function$;
revoke all on function public.sonar_ingreso_revisar() from public, anon, authenticated;

-- Compatibilidad: el nombre de sql/264 hace lo mismo
create or replace function public.sonar_ingreso_verificar()
returns jsonb language sql security definer set search_path to 'public' as $f$ select public.sonar_ingreso_revisar() $f$;
revoke all on function public.sonar_ingreso_verificar() from public, anon, authenticated;

-- ---------------------------------------------------------------- «✅ Ya está en SONAR»: se pregunta a SONAR
create or replace function public.sonar_ingreso_confirmar(p_id bigint)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  t record; v_nom text; v_cod text; r jsonb; v_ok boolean; v_ced text;
begin
  if not (public.es_auditor() or public.es_admin()) then
    return jsonb_build_object('ok', false, 'error', 'Solo Control confirma el ingreso en SONAR.');
  end if;
  select * into t from public.sonar_ingresos where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe.'); end if;
  if t.estado <> 'PENDIENTE' then
    return jsonb_build_object('ok', true, 'ya', true, 'estado', t.estado, 'por', coalesce(t.confirmado_nombre,
      case when t.verificado_por = 'SONAR' then 'SONAR (se cerró solo)' end), 'motivo', t.motivo);
  end if;
  select coalesce(nullif(btrim(nombre), ''), email) into v_nom from public.perfiles where id = auth.uid();
  select codigo into v_cod from public.perfilsociodemografico where cedula = t.cedula limit 1;
  v_ced := public._sonar_ced(t.cedula);
  if public.es_auditor() then
    insert into public.sonar_ingreso_vistos as w (tarea_id, user_id, nombre) values (p_id, auth.uid(), v_nom)
    on conflict (tarea_id, user_id) do update set ultima_vez = now(), veces = w.veces + 1;
  end if;

  r := public._sonar_consultar_cedula(t.cedula, v_cod, 4000);   -- una sola llamada, máximo 4 s
  v_ok := coalesce((r ->> 'ok')::boolean, false);
  update public.sonar_ingresos
     set ultima_consulta = now(), consulta_ok = v_ok, sonar_consulta = case when v_ok then r else sonar_consulta end
   where id = p_id;

  if v_ok and r ->> 'estado' <> 'HABILITADO' then
    -- SONAR contestó y no lo muestra bien: no se acepta
    return jsonb_build_object('ok', false, 'no_en_sonar', true, 'sonar', r,
      'error', case r ->> 'estado'
                 when 'NO_ESTA' then 'Consultamos SONAR ahora mismo y no tiene a nadie con la cédula ' || v_ced || '. Revise que quedó guardado con esa cédula.'
                 when 'DESHABILITADO' then 'Consultamos SONAR ahora mismo: el conductor está, pero DESHABILITADO. Habilítelo y vuelva a confirmar.'
                 when 'CODIGO_DISTINTO' then 'Consultamos SONAR ahora mismo: está habilitado, pero con el código '
                                             || coalesce(r ->> 'codigo', '(vacío)') || ' y debe ser ' || coalesce(nullif(btrim(v_cod), ''), '?')
                                             || ' (va en el campo del teléfono).'
                 else 'Consultamos SONAR ahora mismo y no lo muestra.' end);
  end if;

  update public.sonar_ingresos
     set estado = case when v_ok then 'VERIFICADO' else 'CONFIRMADO' end,
         confirmado_por = auth.uid(), confirmado_nombre = v_nom, confirmado_en = now(), motivo = null,
         verificado_en = case when v_ok then now() end,
         verificado_por = case when v_ok then 'CONFIRMACION' end
   where id = p_id;
  update public.notificaciones set leida_en = now() where lote = t.lote and leida_en is null;   -- ya no le toca a nadie
  return jsonb_build_object('ok', true, 'estado', case when v_ok then 'VERIFICADO' else 'CONFIRMADO' end,
                            'sonar', r, 'sonar_respondio', v_ok);
end $function$;
revoke all on function public.sonar_ingreso_confirmar(bigint) from public, anon;
grant execute on function public.sonar_ingreso_confirmar(bigint) to authenticated;

-- ---------------------------------------------------------------- lo que ve la app
create or replace function public._sonar_ingreso_fila(p_id bigint)
returns jsonb
language sql
stable
security definer
set search_path to 'public'
as $function$
  select jsonb_build_object(
    'id', s.id, 'estado', s.estado, 'tipo_ingreso', s.tipo_ingreso, 'origen', s.origen, 'creado_en', s.creado_en,
    'registrado_por', (select coalesce(nullif(btrim(u.nombre), ''), 'Gestión Humana') from public.perfiles u where u.id = s.registrado_por),
    'confirmado_nombre', s.confirmado_nombre, 'confirmado_en', s.confirmado_en, 'verificado_en', s.verificado_en,
    'verificado_por', s.verificado_por, 'avisado_en', s.avisado_en, 'ultima_consulta', s.ultima_consulta, 'consulta_ok', s.consulta_ok,
    'reaperturas', s.reaperturas, 'motivo', s.motivo, 'sonar_al_crear', s.sonar_al_crear,
    'fecha_ingreso', v.fecha_ingreso,
    'persona', jsonb_build_object('nombre', p.nombre, 'cedula', p.cedula, 'codigo', p.codigo, 'celular', p.celular,
                                  'correo', p.correo, 'placa', p.placa, 'cargo', coalesce(v.cargo, p.cargo),
                                  'licencia', p.categoria_licencia, 'licencia_vence', p.licencia_vencimiento,
                                  'movil', public._sonar_vehiculo(p.placa) ->> 'movil'),
    -- lo último que contestó SONAR por la cédula; si nunca contestó, lo de la lista de la noche
    'sonar', coalesce(s.sonar_consulta, public._sonar_estado(s.cedula, p.codigo)),
    'vistos', coalesce((select jsonb_agg(jsonb_build_object('nombre', w.nombre, 'primera_vez', w.primera_vez, 'ultima_vez', w.ultima_vez,
                                                            'veces', w.veces, 'pospuso', w.pospuso) order by w.primera_vez)
                          from public.sonar_ingreso_vistos w where w.tarea_id = s.id), '[]'::jsonb),
    'yo_visto', exists (select 1 from public.sonar_ingreso_vistos w where w.tarea_id = s.id and w.user_id = auth.uid()))
  from public.sonar_ingresos s
  left join public.perfil_vinculaciones v on v.id = s.vinculacion_id
  left join lateral (select * from public.perfilsociodemografico x where x.cedula = s.cedula limit 1) p on true
  where s.id = p_id;
$function$;
revoke all on function public._sonar_ingreso_fila(bigint) from public, anon, authenticated;

-- Al monitor solo le salen las que ya se avisaron (las nuevas esperan la consulta a SONAR, unos minutos).
-- Si el cron fallara, a los 5 minutos le salen igual.
create or replace function public.sonar_ingresos_pendientes()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_avisar boolean := coalesce((select avisar from public.sonar_ingreso_config where id = 1), false);
  v_aud boolean := public.es_auditor();
begin
  if not (public.es_admin() or v_aud or public.es_coordinador()) then
    return jsonb_build_object('ok', false, 'error', 'Solo Control y administración.');
  end if;
  if v_aud and not v_avisar then
    return jsonb_build_object('ok', true, 'avisar', false, 'filas', '[]'::jsonb);
  end if;
  return jsonb_build_object('ok', true, 'avisar', v_avisar,
    'filas', coalesce((select jsonb_agg(public._sonar_ingreso_fila(s.id) order by s.creado_en)
                         from public.sonar_ingresos s
                        where s.estado = 'PENDIENTE'
                          and (not v_aud or s.avisado_en is not null or s.creado_en < now() - interval '5 minutes')), '[]'::jsonb));
end $function$;
revoke all on function public.sonar_ingresos_pendientes() from public, anon;
grant execute on function public.sonar_ingresos_pendientes() to authenticated;

-- ---------------------------------------------------------------- cron
do $$ begin
  if exists (select 1 from cron.job where jobname = 'sonar-ingreso-verificar') then perform cron.unschedule('sonar-ingreso-verificar'); end if;
end $$;
select cron.schedule('sonar-ingreso-revisar', '*/2 * * * *', 'select public.sonar_ingreso_revisar();');
