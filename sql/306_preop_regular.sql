-- 306: el preoperacional tiene una tercera respuesta, REGULAR, y lo regular también le llega al taller.
-- Pedido del usuario 30/12/2026: «Hay que poner una opción nueva que diga regular y que esas que son regulares tengan
-- también para escribir, pero opcional, porque eso lo tenemos que pasar a taller para que taller verifique todo eso.»
-- Cómo:
--   1) preoperacional_items acepta REGULAR (además de BIEN, MAL y el NO APLICA de las filas viejas).
--   2) preoperacionales.regulares: cuántos puntos marcó en REGULAR. novedades sigue siendo «lo que el taller tiene que
--      mirar» y ahora cuenta MAL + REGULAR, así que la bandeja del taller (taller_preop_lista, taller_preop_contar,
--      taller_preop_decidir, sql/275) y el panel del día los reciben sin tocarlos. Los de MAL = novedades - regulares.
--   3) preop_guardar: BIEN, REGULAR o MAL. En MAL la explicación sigue siendo obligatoria; en REGULAR es opcional.
--      Con un MAL o un REGULAR la inspección queda PENDIENTE (para el taller), como antes con MAL.
--   4) _tpreop_json (bandeja del taller) y preop_panel (control del día) traen los puntos REGULAR con su respuesta,
--      primero los de MAL.
--   5) preop_despacho_estado NO cambia: al despachador solo le sale lo que está en MAL (lo regular no frena ni alarma
--      el despacho; es para que el taller lo verifique).
-- Se aplica por partes: primero la tabla de puntos, después la de inspecciones (una por petición, con lock_timeout) y
-- al final las funciones. Las páginas viejas (que solo mandan BIEN o MAL) siguen funcionando igual.
-- DESHACER: las funciones como estaban (sql/301 para preop_guardar; _tpreop_json de sql/275; preop_panel de sql/132),
--   update preoperacional_items set respuesta='MAL' where respuesta='REGULAR' (o dejarlas), el CHECK sin REGULAR y
--   alter table preoperacionales drop column regulares.

-- ---------------------------------------------------------------- parte 1: los puntos aceptan REGULAR
set lock_timeout = '5s';
alter table public.preoperacional_items
  drop constraint if exists preoperacional_items_respuesta_check,
  add constraint preoperacional_items_respuesta_check
      check (respuesta = any (array['BIEN', 'REGULAR', 'MAL', 'NO APLICA'])) not valid;
-- (aparte, sin bloquear la tabla: las filas viejas ya cumplen, porque la regla anterior era más estrecha)
-- alter table public.preoperacional_items validate constraint preoperacional_items_respuesta_check;

-- ---------------------------------------------------------------- parte 2: cuántos REGULAR tiene cada inspección
set lock_timeout = '5s';
alter table public.preoperacionales add column if not exists regulares int not null default 0;
comment on column public.preoperacionales.regulares is
  'sql/306: puntos que el conductor marcó en REGULAR. novedades = MAL + REGULAR (lo que el taller tiene que mirar).';

-- ---------------------------------------------------------------- parte 3: guardar con REGULAR
create or replace function public.preop_guardar(p_cedula text, p_movil text, p_kms numeric, p_items jsonb, p_foto text,
  p_lat numeric default null::numeric, p_lon numeric default null::numeric, p_prec numeric default null::numeric)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_ced text := regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g');
  v_nombre text; v_placa text; v_mov text := btrim(coalesce(p_movil, ''));
  v_id bigint; v_mal int := 0; v_reg int := 0; v_total int; it jsonb; v_resp text; v_com text;
  v_foto text := nullif(btrim(coalesce(p_foto, '')), '');
  v_kms numeric; v_fuente text; v_lectura timestamptz; o record;   -- 🛰️ sql/301
begin
  select p.nombre into v_nombre
    from public.perfilsociodemografico p
   where regexp_replace(coalesce(p.cedula, ''), '\D', '', 'g') = v_ced
     and p.estado = 'ACTIVO' and p.cargo = 'CONDUCTOR'
   limit 1;
  if v_nombre is null then
    return jsonb_build_object('ok', false, 'error', 'Esa cédula no aparece como conductor activo.');
  end if;

  select placa into v_placa from public.parque_automotor
   where btrim(numero_interno) = v_mov and estado = 'Activo' limit 1;
  if v_placa is null then
    return jsonb_build_object('ok', false, 'error', 'El bus ' || v_mov || ' no está activo en el parque.');
  end if;

  -- La foto es el soporte de que la revisión se hizo en el carro: sin ella no se guarda.
  if v_foto is null then
    return jsonb_build_object('ok', false, 'error', 'Falta la foto tuya dentro del bus.');
  end if;

  -- Deben venir TODAS las preguntas activas respondidas
  select count(*) into v_total from public.preoperacional_preguntas where activa;
  if coalesce(jsonb_array_length(p_items), 0) <> v_total then
    return jsonb_build_object('ok', false, 'error', 'Faltan preguntas por responder.');
  end if;

  -- BIEN, REGULAR o MAL (sql/306). Una respuesta MAL sin explicación no le sirve al taller; en REGULAR es opcional.
  for it in select * from jsonb_array_elements(p_items) loop
    v_resp := upper(btrim(coalesce(it->>'respuesta', '')));
    v_com  := nullif(btrim(coalesce(it->>'comentario', '')), '');
    if v_resp not in ('BIEN', 'REGULAR', 'MAL') then
      return jsonb_build_object('ok', false, 'error', 'Cada punto se responde Bien, Regular o Mal.');
    end if;
    if v_resp = 'REGULAR' then
      v_reg := v_reg + 1;
    elsif v_resp = 'MAL' then
      v_mal := v_mal + 1;
      if v_com is null then
        return jsonb_build_object('ok', false, 'error', 'Cuéntanos qué pasa con lo que marcaste en mal estado.');
      end if;
    end if;
  end loop;

  -- 🛰️ sql/301: el kilometraje es el odómetro de SONAR (lectura de los últimos 3 días); si el bus no lo tiene,
  -- el que escribió el conductor (opcional). Al minuto, odometro_preop_refrescar lo vuelve a leer en vivo.
  select * into o from public._preop_odometro_de(v_mov);
  if o.o_odo is not null then
    v_kms := o.o_odo; v_fuente := 'SONAR'; v_lectura := o.o_lectura;
  elsif p_kms is not null and p_kms > 0 then
    v_kms := p_kms; v_fuente := 'CONDUCTOR';
  end if;

  -- Lo MAL y lo REGULAR va al taller: con cualquiera de los dos queda PENDIENTE (sql/306).
  insert into public.preoperacionales
    (fecha, cedula, nombre, movil, placa, kms, kms_fuente, kms_lectura, estado, novedades, regulares, selfie, lat, lon, precision_m)
  values ((now() at time zone 'America/Bogota')::date, v_ced, v_nombre, v_mov, v_placa, v_kms, v_fuente, v_lectura,
          case when v_mal + v_reg > 0 then 'PENDIENTE' else 'SIN NOVEDAD' end, v_mal + v_reg, v_reg, v_foto,
          p_lat, p_lon, p_prec)
  on conflict (fecha, cedula, movil) do nothing
  returning id into v_id;

  if v_id is null then
    return jsonb_build_object('ok', false, 'error',
      'Ya registraste hoy el preoperacional del bus ' || v_mov || '.');
  end if;

  insert into public.preoperacional_items (preop_id, orden, pregunta, respuesta, comentario)
  select v_id,
         (it2->>'orden')::int,
         coalesce(pq.texto, 'Pregunta ' || (it2->>'orden')),
         upper(btrim(it2->>'respuesta')),
         nullif(btrim(coalesce(it2->>'comentario', '')), '')
    from jsonb_array_elements(p_items) it2
    left join public.preoperacional_preguntas pq on pq.orden = (it2->>'orden')::int;

  return jsonb_build_object('ok', true, 'id', v_id, 'novedades', v_mal + v_reg, 'malos', v_mal, 'regulares', v_reg,
                            'estado', case when v_mal + v_reg > 0 then 'PENDIENTE' else 'SIN NOVEDAD' end,
                            'kms', v_kms, 'kms_fuente', v_fuente);
end $function$;

-- ---------------------------------------------------------------- bandeja del taller: también lo REGULAR
create or replace function public._tpreop_json(p_id bigint)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select jsonb_build_object(
    'id', p.id, 'fecha', p.fecha, 'en', p.creado_en, 'movil', p.movil, 'placa', p.placa, 'conductor', p.nombre, 'kms', p.kms,
    'estado', p.estado, 'atendido_por', p.atendido_por, 'atendido_en', p.atendido_en, 'comentario_taller', p.comentarios_taller,
    'regulares', coalesce(p.regulares, 0),
    -- sql/306: los puntos en MAL y en REGULAR, primero los de MAL; cada uno dice cuál fue
    'fallas', coalesce((select jsonb_agg(jsonb_build_object('pregunta', i.pregunta, 'comentario', i.comentario, 'respuesta', i.respuesta)
                                         order by (i.respuesta = 'MAL') desc, i.orden)
                          from public.preoperacional_items i where i.preop_id = p.id and i.respuesta in ('MAL', 'REGULAR')), '[]'::jsonb),
    'decision', t.decision, 'comentario', t.comentario, 'caso_id', t.caso_id, 'pegada_en', t.pegada_en, 'cerrada_en', t.cerrada_en,
    'decidio', case when t.preop_id is not null then jsonb_build_object('nombre', t.decidio->>'nombre', 'en', t.decidio->'en') end,
    'caso_abierto', (select c.id from public.taller_casos c
                      where c.salida_en is null and public._tpreop_bus(c.movil) = public._tpreop_bus(p.movil) order by c.id limit 1))
  from public.preoperacionales p left join public.taller_preop t on t.preop_id = p.id
  where p.id = p_id
$function$;

-- ---------------------------------------------------------------- control del día: también lo REGULAR
create or replace function public.preop_panel(p_fecha date default null::date)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare
  v_f date := coalesce(p_fecha, (now() at time zone 'America/Bogota')::date);
  v_out jsonb;
begin
  -- El admin y seguridad vial (igual que la tabla, sql/127 + sql/157)
  if not (select public.es_seguridad_vial()) then
    return jsonb_build_object('ok', false, 'error', 'Solo el administrador y seguridad vial ven este panel.');
  end if;

  with sal as ( -- los vehiculos que REALMENTE salieron ese dia, con su conductor
    select btrim(v.numero) as movil,
           max(btrim(coalesce(v.placa, ''))) as placa,
           (array_agg(c.nombre order by c.nombre))[1] as conductor,
           count(*)::int as viajes
      from public.despachos d
      join public.vehiculos v on v.id = d.vehiculo_id
      left join public.conductores c on c.id = d.conductor_id
     where d.fecha = v_f and btrim(coalesce(v.numero, '')) <> ''
     group by btrim(v.numero)
  ),
  hec as ( select * from public.preoperacionales where fecha = v_f )
  select jsonb_build_object(
    'ok', true,
    'fecha', v_f,
    'resumen', jsonb_build_object(
      'salieron',         (select count(*) from sal),
      'hechas',           (select count(*) from hec),
      'faltan',           (select count(*) from sal s
                            where not exists (select 1 from hec h where h.movil = s.movil)),
      'con_novedad',      (select count(*) from hec where novedades > 0),
      'con_regular',      (select count(*) from hec where coalesce(regulares, 0) > 0),   -- sql/306
      'pendientes_atras', (select count(*) from public.preoperacionales
                            where estado = 'PENDIENTE' and fecha < v_f)),

    -- Las que SI se hicieron
    'hechas', (select coalesce(jsonb_agg(jsonb_build_object(
                 'id', h.id, 'movil', h.movil, 'placa', h.placa, 'conductor', h.nombre,
                 'hora', to_char(h.creado_en at time zone 'America/Bogota', 'HH24:MI'),
                 'estado', h.estado, 'novedades', h.novedades, 'regulares', coalesce(h.regulares, 0),
                 'lat', h.lat, 'lon', h.lon,
                 'salio', exists (select 1 from sal s where s.movil = h.movil)
               ) order by h.creado_en), '[]'::jsonb) from hec h),

    -- Los que salieron y NO la hicieron
    'faltan', (select coalesce(jsonb_agg(jsonb_build_object(
                 'movil', s.movil, 'placa', s.placa, 'conductor', s.conductor, 'viajes', s.viajes
               ) order by lpad(s.movil, 6, '0')), '[]'::jsonb)
                 from sal s
                where not exists (select 1 from hec h where h.movil = s.movil)),

    -- Las incidencias del dia: que punto salio mal o regular y que dijo el conductor (sql/306: primero los de MAL)
    'incidencias', (select coalesce(jsonb_agg(jsonb_build_object(
                      'id', h.id, 'movil', h.movil, 'placa', h.placa, 'conductor', h.nombre,
                      'estado', h.estado, 'novedades', h.novedades, 'regulares', coalesce(h.regulares, 0),
                      'puntos', (select jsonb_agg(jsonb_build_object(
                                          'pregunta', i.pregunta, 'comentario', i.comentario, 'respuesta', i.respuesta)
                                        order by (i.respuesta = 'MAL') desc, i.orden)
                                   from public.preoperacional_items i
                                  where i.preop_id = h.id and i.respuesta in ('MAL', 'REGULAR'))
                    ) order by h.creado_en), '[]'::jsonb)
                      from hec h where h.novedades > 0)
  ) into v_out;

  return v_out;
end $function$;
