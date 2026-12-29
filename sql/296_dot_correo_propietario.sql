-- 296 · Dotación: correo al propietario del bus cuando el conductor firma el acta (diseño A, «Acta formal»).
--
-- QUÉ HACE
--   1) Al firmar (dot_firmar crea el acta con origen 'ERP'), un trigger diferido manda el acta por el webhook de Pabbly
--      de Dotación. Va al terminar la transacción, cuando las prendas ya quedaron enlazadas al acta.
--      Las actas que vinieron del Excel (origen 'EXCEL') nunca se mandan.
--   2) A quién va (conductor). Primero el bus: el centro de costos de la entrega, exacto, en parque_automotor (solo
--      estado 'Activo'). Si no, el número interno (lo de antes del guion), porque en el Perfil hay sufijos viejos:
--      5018-2 cuando el parque ya dice 5018-3. Si no, la placa del Perfil. Si encuentra el bus, el correo es el del
--      PROPIETARIO (campo «correo»); si trae dos («x - y»), va a los dos. Los correos mal escritos (sin .com) no se usan.
--   3) Sin destino: administrativos, supernumerarios, conductor sin bus o bus sin correo bueno. No se manda nada y
--      el acta queda con correo_estado 'SIN_DESTINO' y el motivo. Así Gestión Humana sabe a quién no le llegó.
--   4) Cédula de pruebas (dot_cedulas_prueba): el correo va a quien registró la entrega, nunca a un propietario.
--      El asunto lleva [PRUEBA].
--   5) dot_reenviar_correo(acta): Gestión Humana o administración lo vuelve a mandar, por ejemplo después de
--      corregir el correo en el parque. Sirve también para actas del ERP que salieron 'SIN_WEBHOOK'.
--
-- CORREO
--   Sale por la URL de Vault DOT_WEBHOOK_URL. Esa URL NO va en este archivo ni en el repositorio: se carga aparte.
--   Mientras no exista, el acta queda 'SIN_WEBHOOK' y nada falla. Los campos son los mismos de la correspondencia.
--   En Pabbly se mapea: Para = {{para}}, CC = {{cc}}, Asunto = {{asunto_correo}}, Cuerpo (HTML) = {{html}}.
--   Además vienen origen, acta, movil y prueba, para filtrar si hace falta.
--
-- Firmar NUNCA falla por el correo: cualquier error queda en correo_estado 'ERROR' con el detalle.
-- Idempotente. DESHACER: ver al final.
set lock_timeout = '5s';

-- 1) Columnas del acta: cómo le fue al correo ---------------------------------------------------------------------
alter table public.dot_actas add column if not exists correo_estado text;
alter table public.dot_actas add column if not exists correo_detalle text;
alter table public.dot_actas add column if not exists correo_enviado_at timestamptz;
comment on column public.dot_actas.correo_estado is 'Correo del acta (sql/296): EN_COLA, SIN_DESTINO, SIN_WEBHOOK o ERROR. Vacío = acta del Excel.';
comment on column public.dot_actas.correo_detalle is 'Correo del acta (sql/296): por qué no salió, o cómo se halló el bus.';
comment on column public.dot_actas.correo_enviado_at is 'Correo del acta (sql/296): cuándo quedó en la cola de envío.';

-- 2) Piezas -----------------------------------------------------------------------------------------------------
create or replace function public._dot_secreto(p text)
returns text language sql stable security definer set search_path = public as $$
  select decrypted_secret from vault.decrypted_secrets where name = p limit 1;
$$;

-- Los correos buenos de un campo (separados por « - », coma, punto y coma o espacios), sin repetir.
create or replace function public._dot_correos(p text)
returns text[] language sql immutable set search_path = public as $$
  select coalesce(array_agg(distinct e order by e), '{}')
    from (select lower(btrim(x)) e
            from regexp_split_to_table(coalesce(p, ''), '\s+-\s+|[,;[:space:]]+') x) s
   where e ~ '^[a-z0-9._%+''-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$';
$$;

-- Nombre en tipo título, con «de», «la», «y» en minúscula y las siglas de empresa bien (S.A.S., S.A., E.U., SAS).
create or replace function public._dot_nombre(p text)
returns text language plpgsql immutable set search_path = public as $$
declare
  v text := initcap(lower(btrim(coalesce(p, ''))));
  w text;
begin
  foreach w in array array['De', 'Del', 'La', 'Las', 'Los', 'Y', 'E'] loop
    v := regexp_replace(v, '(?<=\s)' || w || '(?=\s)', lower(w), 'g');
  end loop;
  v := replace(v, 'S.a.s', 'S.A.S');
  v := replace(v, 'S.a.', 'S.A.');
  v := replace(v, 'E.u.', 'E.U.');
  v := regexp_replace(v, '\mSas\M', 'SAS', 'g');
  return v;
end $$;

create or replace function public._dot_esc(p text)
returns text language sql immutable set search_path = public as $$
  select replace(replace(replace(replace(replace(coalesce(p, ''), '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;'), '''', '&#39;');
$$;

-- El bus del conductor de un acta: {id, movil, placa, cc, propietario, para[], via} o {motivo}.
create or replace function public._dot_bus_acta(p_acta bigint)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  a public.dot_actas%rowtype;
  v_cc text;
  v_pl text;
  v_num text;
  b public.parque_automotor%rowtype;
  v_via text;
  v_n int;
  v_para text[];
begin
  select * into a from public.dot_actas where id = p_acta;
  if not found then
    return jsonb_build_object('motivo', 'No existe el acta');
  end if;
  if upper(coalesce(a.cargo, '')) <> 'CONDUCTOR' then
    return jsonb_build_object('motivo', 'Administrativo: no tiene propietario de bus');
  end if;
  select upper(btrim(coalesce(max(m.centro_costos), ''))) into v_cc from public.dot_movimientos m where m.acta_id = a.id;
  if v_cc = '' then
    select upper(btrim(coalesce(p.centro_costos, ''))) into v_cc from public.perfilsociodemografico p
     where p.cedula = a.cedula order by (p.estado = 'ACTIVO') desc limit 1;
  end if;
  select upper(regexp_replace(coalesce(p.placa, ''), '[^A-Za-z0-9]', '', 'g')) into v_pl from public.perfilsociodemografico p
   where p.cedula = a.cedula order by (p.estado = 'ACTIVO') desc limit 1;
  v_cc := coalesce(v_cc, '');
  v_pl := coalesce(v_pl, '');

  -- a) centro de costos exacto
  if v_cc <> '' then
    select count(*) into v_n from public.parque_automotor where upper(btrim(centro_costos)) = v_cc and estado = 'Activo';
    if v_n = 1 then
      select * into b from public.parque_automotor where upper(btrim(centro_costos)) = v_cc and estado = 'Activo';
      v_via := 'centro de costos';
    end if;
  end if;
  -- b) número interno (sufijo viejo en el Perfil)
  if v_via is null and v_cc ~ '^C?[0-9]{3,4}-[0-9]+$' then
    v_num := split_part(v_cc, '-', 1);
    select count(*) into v_n from public.parque_automotor
     where split_part(upper(btrim(centro_costos)), '-', 1) = v_num and estado = 'Activo';
    if v_n = 1 then
      select * into b from public.parque_automotor
       where split_part(upper(btrim(centro_costos)), '-', 1) = v_num and estado = 'Activo';
      v_via := 'número interno';
    end if;
  end if;
  -- c) placa del Perfil
  if v_via is null and v_pl <> '' then
    select count(*) into v_n from public.parque_automotor
     where upper(regexp_replace(coalesce(placa, ''), '[^A-Za-z0-9]', '', 'g')) = v_pl and estado = 'Activo';
    if v_n = 1 then
      select * into b from public.parque_automotor
       where upper(regexp_replace(coalesce(placa, ''), '[^A-Za-z0-9]', '', 'g')) = v_pl and estado = 'Activo';
      v_via := 'placa';
    end if;
  end if;

  if v_via is null then
    return jsonb_build_object('motivo',
      case when v_cc in ('SUPERNUMERARIO', 'PROVEEDOR') then initcap(v_cc) || ': no tiene bus fijo'
           when v_cc = '' then 'El conductor no tiene centro de costos ni placa en el Perfil'
           else 'El centro de costos ' || v_cc || ' no está en el parque automotor (activo)' end);
  end if;
  v_para := public._dot_correos(b.correo);
  return jsonb_build_object('id', b.id, 'movil', b.numero_interno, 'placa', b.placa, 'cc', b.centro_costos,
                            'propietario', b.propietario, 'para', to_jsonb(v_para), 'via', v_via,
                            'motivo', case when cardinality(v_para) = 0 then
                                        case when btrim(coalesce(b.correo, '')) = '' then 'El móvil ' || b.numero_interno || ' no tiene correo del propietario en el parque'
                                             else 'El correo del propietario del móvil ' || b.numero_interno || ' está mal escrito en el parque' end
                                      end);
end $$;

-- El cuerpo del correo (diseño A · Acta formal). p_bus = lo de _dot_bus_acta.
create or replace function public._dot_html_acta(p_acta bigint, p_bus jsonb)
returns text language plpgsql stable security definer set search_path = public as $$
declare
  a public.dot_actas%rowtype;
  F constant text := 'font-family:Arial,Helvetica,sans-serif;';
  v_logo constant text := 'https://desarrolloapl391.github.io/Despachos/webapp/icons/logo.png';
  v_fecha text;
  v_hora text;
  v_per text;
  v_tipo text;
  v_ced text;
  v_filas text := '';
  v_total int := 0;
  v_veh text;
  r record;
begin
  select * into a from public.dot_actas where id = p_acta;
  v_fecha := to_char(a.fecha_hora at time zone 'America/Bogota', 'DD/MM/YYYY');
  v_hora := to_char(a.fecha_hora at time zone 'America/Bogota', 'FMHH12:MI')
            || case when extract(hour from a.fecha_hora at time zone 'America/Bogota') < 12 then ' a. m.' else ' p. m.' end;
  v_per := regexp_replace(initcap(coalesce(a.periodo, '')), '^(Periodo [0-9]+) ', '\1 · ') || coalesce(' ' || nullif(a.anio, ''), '');
  v_tipo := case upper(coalesce(a.tipo, '')) when 'ENTREGA' then 'Entrega de dotación' when 'VENTA' then 'Venta'
                 when 'OBSEQUIO' then 'Obsequio' else initcap(coalesce(nullif(a.tipo, ''), 'Entrega de dotación')) end;
  v_ced := regexp_replace(coalesce(a.cedula, ''), '\D', '', 'g');
  v_ced := case when length(v_ced) >= 4 then 'C.C. •••• ' || right(v_ced, 4) else '—' end;
  v_veh := case when p_bus ? 'movil' then 'Móvil ' || (p_bus->>'movil') || coalesce(' · ' || nullif(p_bus->>'placa', ''), '') else '—' end;

  for r in select prenda, talla, (-sum(cantidad))::int n from public.dot_movimientos
            where acta_id = a.id group by prenda, talla order by prenda, talla loop
    v_total := v_total + r.n;
    v_filas := v_filas
      || '<tr><td style="' || F || 'font-size:14px;color:#1c1c1c;padding:9px 12px;border-bottom:1px solid #e6e6e6;">'
      || public._dot_esc(upper(left(lower(coalesce(r.prenda, '')), 1)) || substr(lower(coalesce(r.prenda, '')), 2)) || '</td>'
      || '<td style="' || F || 'font-size:14px;color:#1c1c1c;padding:9px 12px;border-bottom:1px solid #e6e6e6;text-align:center;">'
      || public._dot_esc(coalesce(r.talla, '')) || '</td>'
      || '<td style="' || F || 'font-size:14px;color:#1c1c1c;padding:9px 12px;border-bottom:1px solid #e6e6e6;text-align:center;font-weight:bold;">'
      || r.n || '</td></tr>';
  end loop;

  return '<!DOCTYPE html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
    || '<title>Acta de entrega de dotación</title></head><body style="margin:0;padding:0;background:#f4f4f4;">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" bgcolor="#f4f4f4" style="background:#f4f4f4;">'
    || '<tr><td align="center" style="padding:24px 10px;">'
    || '<table role="presentation" width="600" cellpadding="0" cellspacing="0" border="0" style="width:100%;max-width:600px;">'
    || '<tr><td bgcolor="#ffffff" style="background:#ffffff;border:1px solid #e6e6e6;border-top:6px solid #ED1C24;border-radius:6px;">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0">'
    -- encabezado
    || '<tr><td style="padding:20px 24px 4px;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0"><tr>'
    || '<td width="80" valign="middle"><img src="' || v_logo || '" width="70" alt="APL" style="display:block;border:0;width:70px;height:auto;"></td>'
    || '<td valign="middle" align="right" style="' || F || '">'
    || '<div style="font-size:12px;color:#6b6b6b;text-transform:uppercase;letter-spacing:1px;">Acta de entrega de dotación</div>'
    || '<div style="font-size:22px;color:#ED1C24;font-weight:bold;">N.° ' || a.id || '</div>'
    || '<div style="font-size:12px;color:#6b6b6b;">' || v_fecha || ' · ' || v_hora || '</div></td></tr></table></td></tr>'
    -- saludo
    || '<tr><td style="' || F || 'font-size:14px;line-height:21px;color:#1c1c1c;padding:14px 24px 6px;">'
    || 'Señor(a) <b>' || public._dot_esc(coalesce(nullif(public._dot_nombre(p_bus->>'propietario'), ''), 'propietario(a)')) || '</b>:<br>'
    || 'Le informamos que Gestión Humana entregó la dotación al conductor de su vehículo. El conductor firmó el recibido.</td></tr>'
    -- datos
    || '<tr><td style="padding:10px 24px 2px;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" bgcolor="#fafafa" style="background:#fafafa;border:1px solid #e6e6e6;border-radius:6px;">'
    || '<tr><td style="padding:14px 16px 2px;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0">'
    || '<tr>' || public._dot_dato('Conductor', public._dot_nombre(a.nombre)) || public._dot_dato('Cédula', v_ced) || '</tr>'
    || '<tr>' || public._dot_dato('Vehículo', v_veh) || public._dot_dato('Centro de costos', coalesce(nullif(p_bus->>'cc', ''), '—')) || '</tr>'
    || '<tr>' || public._dot_dato('Periodo', coalesce(nullif(v_per, ''), '—')) || public._dot_dato('Tipo', v_tipo) || '</tr>'
    || '</table></td></tr></table></td></tr>'
    -- prendas
    || '<tr><td style="padding:16px 24px 4px;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" style="border-collapse:collapse;">'
    || '<tr bgcolor="#1c1c1c"><th align="left" style="' || F || 'font-size:12px;color:#ffffff;padding:8px 12px;text-transform:uppercase;letter-spacing:.5px;">Prenda</th>'
    || '<th style="' || F || 'font-size:12px;color:#ffffff;padding:8px 12px;text-transform:uppercase;letter-spacing:.5px;">Talla</th>'
    || '<th style="' || F || 'font-size:12px;color:#ffffff;padding:8px 12px;text-transform:uppercase;letter-spacing:.5px;">Cantidad</th></tr>'
    || v_filas
    || '<tr><td colspan="2" style="' || F || 'font-size:14px;color:#1c1c1c;padding:10px 12px;text-align:right;font-weight:bold;">Total</td>'
    || '<td style="' || F || 'font-size:16px;color:#ED1C24;padding:10px 12px;text-align:center;font-weight:bold;">' || v_total || '</td></tr>'
    || '</table></td></tr>'
    -- firma
    || '<tr><td style="padding:8px 24px 22px;"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" bgcolor="#f0fdf4" style="border-left:4px solid #16a34a;background:#f0fdf4;">'
    || '<tr><td style="' || F || 'font-size:13px;line-height:19px;color:#14532d;padding:10px 14px;">'
    || '✍️ <b>Recibido firmado</b> por el conductor en el ERP (' || v_fecha || ' · ' || v_hora || '). '
    || 'El acta firmada queda guardada en Gestión Humana.</td></tr></table></td></tr>'
    || '</table></td></tr>'
    -- pie
    || '<tr><td style="' || F || 'font-size:11px;line-height:16px;color:#6b6b6b;padding:16px 24px 0;text-align:center;">'
    || 'Correo automático del ERP de Autobuses El Poblado Laureles. Si tiene dudas sobre esta entrega comuníquese con Gestión Humana.'
    || '</td></tr></table></td></tr></table></body></html>';
end $$;

create or replace function public._dot_dato(p_et text, p_val text)
returns text language sql immutable set search_path = public as $$
  select '<td width="50%" valign="top" style="padding:0 0 12px;">'
      || '<div style="font-family:Arial,Helvetica,sans-serif;font-size:11px;color:#6b6b6b;text-transform:uppercase;letter-spacing:.5px;">'
      || public._dot_esc(p_et) || '</div>'
      || '<div style="font-family:Arial,Helvetica,sans-serif;font-size:14px;color:#1c1c1c;font-weight:bold;padding-top:2px;">'
      || public._dot_esc(p_val) || '</div></td>';
$$;

-- 3) Mandar el acta: resuelve el destino, arma el correo, lo deja en la cola y anota cómo le fue. Nunca falla.
create or replace function public._dot_enviar_acta(p_acta bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  a public.dot_actas%rowtype;
  v_bus jsonb;
  v_para text[];
  v_prueba boolean;
  v_url text;
  v_estado text;
  v_det text;
  v_asunto text;
begin
  select * into a from public.dot_actas where id = p_acta;
  if not found then
    return jsonb_build_object('ok', false, 'estado', 'ERROR', 'detalle', 'No existe el acta');
  end if;
  begin
    v_prueba := exists (select 1 from public.dot_cedulas_prueba c where c.cedula = a.cedula);
    v_bus := public._dot_bus_acta(a.id);
    if v_prueba then
      v_para := public._dot_correos(a.creado_por);
      v_det := 'Cédula de pruebas: va a quien registró la entrega';
    else
      v_para := coalesce(array(select jsonb_array_elements_text(v_bus->'para')), '{}');
      v_det := coalesce(v_bus->>'motivo', 'Bus hallado por ' || (v_bus->>'via'));
    end if;

    if cardinality(v_para) = 0 then
      v_estado := 'SIN_DESTINO';
      if v_prueba then
        v_det := 'Cédula de pruebas y quien registró no tiene correo';
      end if;
    else
      v_url := public._dot_secreto('DOT_WEBHOOK_URL');
      if v_url is null then
        v_estado := 'SIN_WEBHOOK';
        v_det := 'Falta cargar el webhook de Dotación (DOT_WEBHOOK_URL). ' || v_det;
      else
        v_asunto := case when v_prueba then '[PRUEBA] ' else '' end
                 || 'Acta de entrega de dotación N.° ' || a.id
                 || coalesce(' · Móvil ' || nullif(v_bus->>'movil', ''), '');
        perform net.http_post(
          url := v_url,
          body := jsonb_build_object('origen', 'dotacion', 'acta', a.id, 'movil', v_bus->>'movil', 'prueba', v_prueba,
                                     'para', array_to_string(v_para, ','), 'cc', '', 'asunto_correo', v_asunto,
                                     'html', public._dot_html_acta(a.id, v_bus)),
          params := '{}'::jsonb, headers := jsonb_build_object('Content-Type', 'application/json'),
          timeout_milliseconds := 5000);
        v_estado := 'EN_COLA';
      end if;
    end if;
  exception when others then
    v_estado := 'ERROR';
    v_det := left(sqlerrm, 300);
    v_para := '{}';
  end;

  update public.dot_actas
     set correo_estado = v_estado,
         correo_detalle = v_det,
         correo_propietario = case when v_estado = 'EN_COLA' then array_to_string(v_para, ', ') else correo_propietario end,
         correo_enviado_at = case when v_estado = 'EN_COLA' then now() else correo_enviado_at end
   where id = a.id;
  return jsonb_build_object('ok', v_estado = 'EN_COLA', 'estado', v_estado, 'detalle', v_det, 'destinatarios', cardinality(v_para));
end $$;

-- 4) Al firmar: trigger diferido (corre al final de la transacción de dot_firmar, con las prendas ya enlazadas).
create or replace function public._trg_dot_actas_correo()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public._dot_enviar_acta(new.id);
  return null;
exception when others then
  return null;
end $$;

drop trigger if exists trg_dot_actas_correo on public.dot_actas;
create constraint trigger trg_dot_actas_correo
  after insert on public.dot_actas
  deferrable initially deferred
  for each row when (new.origen = 'ERP')
  execute function public._trg_dot_actas_correo();

-- 5) Reenviar (Gestión Humana y administración) ---------------------------------------------------------------
create or replace function public.dot_reenviar_correo(p_acta bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y Gestión Humana mandan la dotación.');
  end if;
  if not exists (select 1 from public.dot_actas where id = p_acta and origen = 'ERP') then
    return jsonb_build_object('ok', false, 'error', 'Solo se mandan las actas firmadas en el ERP.');
  end if;
  return public._dot_enviar_acta(p_acta);
end $$;

revoke all on function public._dot_secreto(text) from public, anon, authenticated;
revoke all on function public._dot_correos(text) from public, anon, authenticated;
revoke all on function public._dot_nombre(text) from public, anon, authenticated;
revoke all on function public._dot_esc(text) from public, anon, authenticated;
revoke all on function public._dot_dato(text, text) from public, anon, authenticated;
revoke all on function public._dot_bus_acta(bigint) from public, anon, authenticated;
revoke all on function public._dot_html_acta(bigint, jsonb) from public, anon, authenticated;
revoke all on function public._dot_enviar_acta(bigint) from public, anon, authenticated;
revoke all on function public._trg_dot_actas_correo() from public, anon, authenticated;
revoke all on function public.dot_reenviar_correo(bigint) from public, anon;
grant execute on function public.dot_reenviar_correo(bigint) to authenticated;

-- DESHACER:
--   drop trigger if exists trg_dot_actas_correo on public.dot_actas;
--   drop function if exists public.dot_reenviar_correo(bigint), public._trg_dot_actas_correo(), public._dot_enviar_acta(bigint),
--     public._dot_html_acta(bigint, jsonb), public._dot_dato(text, text), public._dot_bus_acta(bigint), public._dot_esc(text),
--     public._dot_correos(text), public._dot_nombre(text), public._dot_secreto(text);
--   alter table public.dot_actas drop column if exists correo_estado, drop column if exists correo_detalle,
--     drop column if exists correo_enviado_at;
--   (DOT_WEBHOOK_URL en Vault: delete from vault.secrets where name = 'DOT_WEBHOOK_URL';)
