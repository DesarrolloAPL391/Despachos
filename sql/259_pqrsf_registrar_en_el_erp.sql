-- =====================================================================
-- 259 · PQRSF: registrarlas dentro del ERP (17/12/2026)
-- =====================================================================
-- Hasta hoy las PQRSF solo entraban por AppSheet (se traen con 🔄) o por el link
-- público pqrsf.html. Dentro del ERP nadie podía registrar una.
--
-- Pedido: «en las pqrsf solo el que tiene administrador y gestión humana y
-- comunicaciones deben de poder ingresarlas».
--
-- Qué hace:
--   · pqrsf_registrar(p_datos, p_adjuntos): registra la PQRSF que llegó por
--     teléfono, correo, WhatsApp, página web o en persona.
--       - SOLO la usan administración (es_admin) y Gestión Humana y
--         Comunicaciones (es_gh_comunicaciones). Gestión Humana sola, monitores,
--         despachadores y los correos de pqrsf_acceso NO registran.
--       - Mismas reglas que el link: motivo de la lista, relato de 20 letras o
--         más, contacto o anónima, fecha del suceso, el bus si el motivo lo pide.
--       - Queda con el mismo consecutivo del link (PQR-AAAA-NNNN), origen 'ERP',
--         el medio por donde llegó, quién la registró y asignada por motivo
--         (el mismo reparto de 🌐 Radicación del usuario).
--       - La fecha de recibido puede ser de hasta 30 días atrás (un correo de
--         ayer se registra hoy); el plazo de respuesta se cuenta desde ese día.
--   · pqrsf_consultar: el usuario también puede consultar en el link la que se
--     le registró en el ERP (con su radicado y el correo o celular que dio).
--
-- No toca la tabla ni sus permisos: la tabla sigue de solo lectura y todo entra
-- por la función. No cambia el link público ni lo que llega de AppSheet.
-- =====================================================================

set lock_timeout = '4s';

create or replace function public.pqrsf_registrar(p_datos jsonb, p_adjuntos jsonb default '[]'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_hoy   date := (now() at time zone 'America/Bogota')::date;
  v_ahora timestamptz := now();
  v_m     record;
  v_quien text := lower(coalesce(auth.email(), ''));
  v_medio text := upper(btrim(coalesce(p_datos->>'medio', '')));
  v_desc  text := btrim(coalesce(p_datos->>'descripcion', ''));
  v_nom   text := btrim(coalesce(p_datos->>'nombre', ''));
  v_cor   text := lower(btrim(coalesce(p_datos->>'correo', '')));
  v_tel   text := regexp_replace(coalesce(p_datos->>'telefono', ''), '\D', '', 'g');
  v_mov   text := regexp_replace(coalesce(p_datos->>'movil', ''), '\D', '', 'g');
  v_sinm  boolean := coalesce((p_datos->>'sin_movil')::boolean, false);
  v_ruta  text := btrim(coalesce(p_datos->>'ruta', ''));
  v_dir   text := btrim(coalesce(p_datos->>'direccion', ''));
  v_anon  boolean := coalesce((p_datos->>'anonima')::boolean, false);
  v_fs    date;
  v_hs    time;
  v_fr    date;
  v_hr    time;
  v_placa text;
  v_key   text;
  v_rad   text;
  v_adj   int := 0;
  s       jsonb;
begin
  -- Solo administración y Gestión Humana y Comunicaciones (pedido del 17/12/2026)
  if not (public.es_admin() or public.es_gh_comunicaciones()) then
    return jsonb_build_object('ok', false, 'error',
      'Solo administración y Gestión Humana y Comunicaciones registran PQRSF.');
  end if;

  begin
    v_fs := nullif(p_datos->>'fecha_suceso', '')::date;
    v_hs := nullif(p_datos->>'hora_suceso', '')::time;
    v_fr := coalesce(nullif(p_datos->>'fecha_recibido', '')::date, v_hoy);
    v_hr := nullif(p_datos->>'hora_recibido', '')::time;
  exception when others then
    return jsonb_build_object('ok', false, 'error', 'Revise las fechas y las horas: alguna no es válida.');
  end;

  if v_medio not in ('TELEFONICO', 'CORREO', 'WHATSAAP', 'PAGINA WEB', 'PRESENCIAL') then
    return jsonb_build_object('ok', false, 'error', 'Elija por dónde llegó la PQRSF.');
  end if;

  select m.* into v_m from public.pqrsf_motivos m
   where m.motivo = upper(btrim(coalesce(p_datos->>'motivo', ''))) and m.activo;
  if v_m.motivo is null then
    return jsonb_build_object('ok', false, 'error', 'Elija de la lista qué fue lo que pasó (el motivo).');
  end if;

  if length(v_desc) < 20 then
    return jsonb_build_object('ok', false, 'error',
      'Escriba lo que contó el usuario con un poco más de detalle: al menos 20 letras.');
  end if;
  if length(v_desc) > 4000 then
    return jsonb_build_object('ok', false, 'error', 'El relato quedó muy largo: menos de 4.000 letras.');
  end if;

  if not v_anon then
    if v_cor !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' and length(v_tel) not between 7 and 12 then
      return jsonb_build_object('ok', false, 'error',
        'Falta un correo o un celular del usuario para responderle. Si no quiso dar datos, marque «Anónima».');
    end if;
    if length(v_nom) < 3 then
      return jsonb_build_object('ok', false, 'error', 'Falta el nombre del usuario.');
    end if;
  end if;

  if v_fr > v_hoy then
    return jsonb_build_object('ok', false, 'error', 'La fecha en que llegó no puede ser futura.');
  end if;
  if v_fr < v_hoy - 30 then
    return jsonb_build_object('ok', false, 'error',
      'La fecha en que llegó tiene más de 30 días. Revísela: el plazo de respuesta se cuenta desde ese día.');
  end if;
  if v_fs is null then
    return jsonb_build_object('ok', false, 'error', 'Falta el día en que pasó.');
  end if;
  if v_fs > v_fr then
    return jsonb_build_object('ok', false, 'error', 'El suceso no puede ser después del día en que llegó la PQRSF.');
  end if;
  if v_fs < v_fr - 365 then
    return jsonb_build_object('ok', false, 'error', 'La fecha del suceso tiene más de un año. Revísela.');
  end if;

  if length(v_mov) > 0 and length(v_mov) not between 3 and 5 then
    return jsonb_build_object('ok', false, 'error', 'El número del bus son de 3 a 5 dígitos.');
  end if;
  if v_m.pide_movil and v_mov = '' and not v_sinm then
    return jsonb_build_object('ok', false, 'error',
      'Para este motivo hace falta el número del bus. Si el usuario no lo sabe, marque «No sabe el número del bus».');
  end if;

  -- El móvil se resuelve contra el parque, igual que en el link
  if v_mov <> '' then
    select v.placa into v_placa from public.vehiculos v where btrim(v.numero) = v_mov limit 1;
  end if;

  -- Hora en que llegó: si llegó hoy y no la dicen, es ahora
  if v_hr is null and v_fr = v_hoy then
    v_hr := (v_ahora at time zone 'America/Bogota')::time;
  end if;

  v_key := 'ERP-' || gen_random_uuid()::text;
  v_rad := 'PQR-' || to_char(v_hoy, 'YYYY') || '-' || lpad(nextval('public.pqrsf_web_seq')::text, 4, '0');

  insert into public.pqrsf (
    key, radicado, fecha_radicado, hora_recibido, recibido_en,
    placa, numero_interno, ruta,
    fecha_suceso, hora_suceso, direccion_suceso, descripcion,
    usuario_nombre, usuario_correo, usuario_telefono, anonima,
    medio_recibido, responsable_radicacion, tipo, motivo, urgencia,
    responsable_destino, area_app, estado, estado_app, fecha_limite,
    origen, datos_origen)
  values (
    v_key, v_rad, v_fr, v_hr,
    case when v_fr = v_hoy then v_ahora
         else ((v_fr + coalesce(v_hr, time '00:00')) at time zone 'America/Bogota') end,
    v_placa, nullif(v_mov, ''), nullif(v_ruta, ''),
    v_fs, v_hs, nullif(v_dir, ''), v_desc,
    case when v_anon then null else nullif(v_nom, '') end,
    case when v_anon then null else nullif(v_cor, '') end,
    case when v_anon then null else nullif(v_tel, '') end,
    v_anon,
    v_medio, nullif(v_quien, ''), v_m.tipo, v_m.motivo,
    case when v_m.urgente then 'URGENTE' end,
    v_m.destino, v_m.destino, 'ABIERTA', 'EN PROCESO', public.pqrsf_plazo(v_fr),
    'ERP',
    jsonb_build_object('origen', 'ERP', 'registrado_por', v_quien, 'registrado_en', v_ahora,
                       'medio', v_medio, 'motivo_elegido', v_m.titulo,
                       'sin_movil', (v_mov = '' and v_sinm)));

  -- Soportes: hasta 3, igual que el link (el navegador comprime las fotos)
  for s in select * from jsonb_array_elements(coalesce(p_adjuntos, '[]'::jsonb)) limit 3 loop
    if length(coalesce(s->>'archivo', '')) between 100 and 2000000 then
      insert into public.pqrsf_adjuntos (pqrsf_key, nombre, tipo_mime, archivo, bytes)
      values (v_key, left(coalesce(s->>'nombre', 'soporte'), 120), s->>'tipo_mime',
              s->>'archivo', length(s->>'archivo'));
      v_adj := v_adj + 1;
    end if;
  end loop;

  insert into public.pqrsf_gestion (pqrsf_key, accion, area, texto, usuario)
  values (v_key, 'ASIGNACION', v_m.destino,
          'Registrada en el ERP (llegó por ' || v_medio || ') y asignada automáticamente por motivo.',
          coalesce(nullif(v_quien, ''), 'ERP'));

  return jsonb_build_object('ok', true, 'key', v_key, 'radicado', v_rad, 'tipo', v_m.tipo,
    'area', v_m.destino, 'fecha_limite', public.pqrsf_plazo(v_fr), 'anonima', v_anon,
    'adjuntos', v_adj, 'urgente', coalesce(v_m.urgente, false));
end $$;

revoke all on function public.pqrsf_registrar(jsonb, jsonb) from public, anon;
grant execute on function public.pqrsf_registrar(jsonb, jsonb) to authenticated, service_role;

-- El usuario consulta en el link también la que se le registró en el ERP
create or replace function public.pqrsf_consultar(p_radicado text, p_contacto text)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare
  v_rad text := upper(btrim(coalesce(p_radicado, '')));
  v_c   text := lower(btrim(coalesce(p_contacto, '')));
  v_tel text := regexp_replace(coalesce(p_contacto, ''), '\D', '', 'g');
  r     record;
begin
  if v_rad = '' or v_c = '' then
    return jsonb_build_object('ok', false, 'error', 'Escribe tu número de radicado y el correo o celular que dejaste.');
  end if;
  select p.radicado, p.fecha_radicado, p.fecha_limite, p.tipo, p.motivo, p.estado, p.estado_app,
         coalesce(p.respuesta_app, p.respuesta) as respuesta,
         coalesce(p.fecha_respuesta, p.respondido_el) as respondida_el
    into r
    from public.pqrsf p
   where p.origen in ('WEB', 'ERP') and upper(p.radicado) = v_rad
     and ( lower(coalesce(p.usuario_correo, '')) = v_c
        or (length(v_tel) >= 7 and regexp_replace(coalesce(p.usuario_telefono, ''), '\D', '', 'g') = v_tel) )
   limit 1;
  if r.radicado is null then
    return jsonb_build_object('ok', false, 'error',
      'No encontramos esa PQRSF con ese dato de contacto. Revisa el número de radicado tal como te lo dimos.');
  end if;
  return jsonb_build_object('ok', true,
    'radicado', r.radicado, 'radicada_el', r.fecha_radicado, 'fecha_limite', r.fecha_limite,
    'tipo', r.tipo, 'motivo', r.motivo,
    'respondida', (r.respuesta is not null and btrim(r.respuesta) <> ''),
    'respondida_el', r.respondida_el,
    'respuesta', nullif(btrim(coalesce(r.respuesta, '')), ''),
    'cerrada', (coalesce(r.estado_app, r.estado) in ('CERRADA')));
end $function$;

reset lock_timeout;
