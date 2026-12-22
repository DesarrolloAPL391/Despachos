-- =============================================================================================================
-- 276 · PORTERÍA DEL TALLER: EL CONDUCTOR POR EL CARNET (QR)          (22/12/2026)
-- Pedido: «los conductores tienen carnet. Hay que poner por la cédula y por el escaneo del código QR del conductor.
-- Eso es importante».
-- • El QR del carnet trae el NOMBRE del conductor (el mismo que se lee en el despacho desde v129: de los 263 carnets
--   distintos leídos hasta hoy, todos traen solo letras). También se acepta que traiga la cédula, el código o un
--   JSON con ellos (como _carnet_es_de de sql/179).
-- • _tport_por_carnet busca al conductor: la cédula (como la búsqueda por cédula), el código (Perfil activo, si no
--   SONAR habilitado) o el nombre (sin tildes ni signos; primero el Perfil y luego SONAR; si no, las mismas palabras
--   en otro orden). Si hay dos conductores con ese nombre NO escoge: pide la cédula.
-- • tport_carnet(token, texto): para el link; devuelve SOLO el nombre (como tport_conductor). Comparte el freno de
--   60 consultas por hora con la cédula y queda en los ingresos del link (motivo CARNET).
-- • tport_llegada / tport_salida reciben p.carnet (el texto leído) y la base lo vuelve a buscar: la cédula nunca
--   pasa por el celular. Queda en el caso de dónde salió el conductor: llegada/salida ->> 'conductor_por' =
--   CARNET | CEDULA | A_MANO. _tcaso_json lo entrega al ERP.
-- Las funciones de llegada, salida y _tcaso_json son las de sql/272 tal como están en la base, con esos cambios.
-- =============================================================================================================

-- ---------------------------------------------------------------------------
-- 1) Buscar al conductor por lo que trae el carnet
-- ---------------------------------------------------------------------------
-- Las palabras del nombre ordenadas (sin tildes, en mayúscula): «PEREZ JUAN» = «Juan Pérez»
create or replace function public._norm_palabras(p text)
returns text language sql immutable as $$
  select coalesce(string_agg(w, ' ' order by w), '')
    from unnest(regexp_split_to_array(upper(translate(coalesce(p, ''), 'áéíóúüñÁÉÍÓÚÜÑàèìòùÀÈÌÒÙ', 'aeiouunAEIOUUNaeiouAEIOU')), '[^A-Z0-9]+')) w
   where w <> ''
$$;

create or replace function public._tport_por_carnet(p_txt text, out o_ced text, out o_nom text, out o_varios boolean)
language plpgsql stable security definer set search_path to 'public' as $$
declare
  t text := btrim(coalesce(p_txt, '')); v_j jsonb; v_ced text; v_nom text; v_cod text; n text; w text; k int; x text;
begin
  o_varios := false;
  if t = '' or length(t) > 300 then return; end if;
  if left(t, 1) = '{' then
    begin v_j := t::jsonb; exception when others then v_j := null; end;
  end if;
  if v_j is not null and jsonb_typeof(v_j) = 'object' then
    v_ced := coalesce(v_j->>'cedula', v_j->>'documento', v_j->>'doc');
    v_nom := coalesce(v_j->>'nombre', v_j->>'name', v_j->>'conductor');
    v_cod := coalesce(v_j->>'codigo', v_j->>'id');
  else
    if t ~ '^[0-9 .-]+$' then v_ced := t; end if;              -- solo números: puede ser la cédula
    if t !~ '\s' and length(t) <= 20 then v_cod := t; end if;   -- una sola palabra corta: puede ser el código
    if t ~ '[A-Za-zÁÉÍÓÚÑáéíóúñ]' then v_nom := t; end if;      -- con letras: el nombre
  end if;

  -- 1) la cédula: igual que la búsqueda por cédula (Perfil activo, si no SONAR habilitado)
  v_ced := regexp_replace(coalesce(v_ced, ''), '\D', '', 'g');
  if length(v_ced) between 5 and 12 then
    o_nom := public._tport_por_cedula(v_ced);
    if o_nom is not null then o_ced := v_ced; return; end if;
  end if;

  -- 2) el código del conductor: Perfil activo y, si no, SONAR habilitado
  v_cod := public._norm_alnum(v_cod);
  if v_cod <> '' then
    select count(distinct z.ced), min(z.ced) into k, x from (
      select regexp_replace(coalesce(pf.cedula, ''), '\D', '', 'g') ced from public.perfilsociodemografico pf
       where pf.estado = 'ACTIVO' and pf.cargo = 'CONDUCTOR' and public._norm_alnum(pf.codigo) = v_cod) z
     where length(z.ced) between 5 and 12;
    if k = 0 then
      select count(distinct z.ced), min(z.ced) into k, x from (
        select regexp_replace(coalesce(cs.cedula, ''), '\D', '', 'g') ced from public.conductores_sonar cs
         where cs.status = 'ENABLED' and public._norm_alnum(cs.codigo) = v_cod) z
       where length(z.ced) between 5 and 12;
    end if;
    if k > 1 then o_varios := true; return; end if;
    if k = 1 then
      o_nom := public._tport_por_cedula(x);
      if o_nom is not null then o_ced := x; return; end if;
    end if;
  end if;

  -- 3) el nombre: 1 exacto en el Perfil, 2 exacto en SONAR, 3 mismas palabras en el Perfil, 4 mismas palabras en SONAR.
  --    En el primer paso que encuentre a alguien se decide: uno solo = ese; dos o más = que busquen por la cédula.
  n := public._norm_alnum(v_nom); w := public._norm_palabras(v_nom);
  if length(n) < 6 then return; end if;
  for i in 1..4 loop
    select count(distinct z.ced), min(z.ced) into k, x from (
      select regexp_replace(coalesce(pf.cedula, ''), '\D', '', 'g') ced from public.perfilsociodemografico pf
       where i in (1, 3) and pf.estado = 'ACTIVO' and pf.cargo = 'CONDUCTOR'
         and case when i = 1 then public._norm_alnum(pf.nombre) = n else public._norm_palabras(pf.nombre) = w end
      union all
      select regexp_replace(coalesce(cs.cedula, ''), '\D', '', 'g') from public.conductores_sonar cs
       where i in (2, 4) and cs.status = 'ENABLED'
         and case when i = 2 then public._norm_alnum(cs.nombre) = n else public._norm_palabras(cs.nombre) = w end) z
     where length(z.ced) between 5 and 12;
    if k > 1 then o_varios := true; return; end if;
    if k = 1 then
      o_ced := x; o_nom := coalesce(public._tport_por_cedula(x), regexp_replace(btrim(v_nom), '\s+', ' ', 'g'));
      return;
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- 2) Para el link: el nombre del conductor por el carnet
-- ---------------------------------------------------------------------------
create or replace function public.tport_carnet(p_token text, p_qr text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare s record; k record; v_t text := btrim(coalesce(p_qr, ''));
begin
  select * into s from public._tport_sesion(p_token);
  if s.s_id is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Su sesión terminó. Vuelva a ingresar.'); end if;
  if v_t = '' or length(v_t) > 300 then
    return jsonb_build_object('ok', false, 'no_esta', true, 'error', 'Ese código no es el de un carnet de conductor.');
  end if;
  -- el mismo freno que la cédula, entre las dos: 60 consultas por hora por cuenta
  if (select count(1) from public.taller_porteria_accesos where portero_id = s.s_id and motivo in ('CEDULA', 'CARNET') and en > now() - interval '1 hour') >= 60 then
    return jsonb_build_object('ok', false, 'error', 'Demasiadas consultas de conductores en una hora. Escriba el nombre a mano.');
  end if;
  insert into public.taller_porteria_accesos (usuario, portero_id, ok, motivo, ip, ua)
  values ((select usuario from public.taller_porteros where id = s.s_id), s.s_id, true, 'CARNET', public._prov_ip(), null);
  select * into k from public._tport_por_carnet(v_t);
  if k.o_varios then
    return jsonb_build_object('ok', false, 'varios', true, 'error', 'Hay más de un conductor con ese nombre. Busque por la cédula.');
  end if;
  if k.o_ced is null then
    return jsonb_build_object('ok', false, 'no_esta', true,
      'error', 'Ese carnet no es de un conductor activo (o no es un carnet). Busque por la cédula o escriba el nombre.');
  end if;
  return jsonb_build_object('ok', true, 'nombre', k.o_nom);
end $$;

-- ---------------------------------------------------------------------------
-- 3) Llegada y salida: reciben el carnet (las de sql/272 con el cambio del conductor)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tport_llegada(p_token text, p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s record; b record; c public.taller_casos; d jsonb := coalesce(p, '{}'::jsonb);
  v_ced text; v_nom text; v_km bigint; v_ult bigint; v_rel text; n_fotos int; v_hace int := 0;
  v_por text; k record;
begin
  select * into s from public._tport_sesion(p_token);
  if s.s_id is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Su sesión terminó. Vuelva a ingresar.'); end if;
  if s.s_debe then return jsonb_build_object('ok', false, 'error', 'Primero cambie la clave temporal.'); end if;
  if jsonb_typeof(d) <> 'object' then return jsonb_build_object('ok', false, 'error', 'Datos inválidos.'); end if;

  select * into b from public._tport_bus(d->>'movil');
  if b.o_movil is null then return jsonb_build_object('ok', false, 'error', 'Ese bus no está en el parque automotor.'); end if;
  if b.o_estado = 'Desvinculado' then return jsonb_build_object('ok', false, 'error', 'Ese bus está desvinculado en el parque automotor.'); end if;

  -- quién trae el bus (sql/276): por el CARNET (el texto del QR; la base lo vuelve a buscar), por la CÉDULA, o A_MANO
  if nullif(btrim(coalesce(d->>'carnet', '')), '') is not null then
    select * into k from public._tport_por_carnet(d->>'carnet');
    if k.o_ced is null then
      return jsonb_build_object('ok', false, 'error', 'No se reconoció el carnet del conductor. Léalo otra vez o busque por la cédula.');
    end if;
    v_ced := k.o_ced; v_nom := k.o_nom; v_por := 'CARNET';
  else
    v_ced := nullif(regexp_replace(coalesce(d->>'cedula', ''), '\D', '', 'g'), '');
    if v_ced is not null and length(v_ced) not between 5 and 12 then
      return jsonb_build_object('ok', false, 'error', 'La cédula del conductor no está completa.');
    end if;
    if v_ced is not null then v_nom := public._tport_por_cedula(v_ced); end if;   -- si está en la base, manda ese nombre
    v_por := case when v_nom is not null then 'CEDULA' else 'A_MANO' end;
    v_nom := coalesce(v_nom, nullif(regexp_replace(btrim(coalesce(d->>'conductor', '')), '\s+', ' ', 'g'), ''));
  end if;
  if v_nom is null or length(v_nom) < 3 or length(v_nom) > 120 then
    return jsonb_build_object('ok', false, 'error', 'Escriba quién trae el bus (la cédula o el nombre).');
  end if;

  v_km := public._tcaso_num(d->>'km');
  if v_km is null or v_km < 1 or v_km > 2000000 then return jsonb_build_object('ok', false, 'error', 'Escriba el kilometraje del bus.'); end if;
  v_rel := btrim(coalesce(d->>'relato', ''));
  if length(v_rel) < 3 or length(v_rel) > 1000 then return jsonb_build_object('ok', false, 'error', 'Escriba qué cuenta el conductor (qué le pasa al bus).'); end if;
  if coalesce(d->>'hace_min', '') <> '' then
    if d->>'hace_min' !~ '^\d{1,3}$' or (d->>'hace_min')::int > 120 then
      return jsonb_build_object('ok', false, 'error', 'La hora de entrada puede ser máximo 2 horas antes de registrarla.');
    end if;
    v_hace := (d->>'hace_min')::int;
  end if;
  n_fotos := public._tport_fotos_validas(s.s_id, 'LLEGADA', d->'fotos');
  if n_fotos < 0 then return jsonb_build_object('ok', false, 'error', 'Una de las fotos no terminó de subir. Quítela y tómela otra vez.'); end if;

  perform pg_advisory_xact_lock(hashtext('taller_casos_bus:' || b.o_movil));
  select * into c from public.taller_casos where movil = b.o_movil and salida_en is null order by id limit 1;
  if c.id is not null then
    -- la misma cuenta lo acaba de registrar (se fue la señal y lo mandó otra vez): se devuelve ese mismo
    if c.origen = 'PORTERIA' and (c.llegada->>'portero') = s.s_id::text and (c.llegada->>'en')::timestamptz > now() - interval '5 minutes' then
      return jsonb_build_object('ok', true, 'repetido', true, 'id', c.id, 'movil', c.movil, 'placa', c.placa, 'en', c.llegada_en, 'fotos', c.fotos);
    end if;
    return jsonb_build_object('ok', false, 'error', format('El bus %s ya está en el taller (entró el %s). Para registrar otra llegada, primero se registra su salida.',
      c.movil, to_char(c.llegada_en at time zone 'America/Bogota', 'DD/MM/YYYY "a las" FMHH12:MI ')
               || case when extract(hour from c.llegada_en at time zone 'America/Bogota') < 12 then 'a. m.' else 'p. m.' end));
  end if;

  -- el kilometraje no debería bajar: si es menor que el último que se anotó del bus, se pide confirmar
  select greatest(max(km), max(salida_km)) into v_ult from public.taller_casos where movil = b.o_movil;
  if v_ult is not null and v_km < v_ult and coalesce(d->>'km_ok', '') <> 'true' then
    return jsonb_build_object('ok', false, 'km_bajo', v_ult,
      'error', format('El kilometraje (%s) es menor que el último que se anotó de este bus (%s). Revíselo.',
                      replace(to_char(v_km, 'FM999,999,999'), ',', '.'), replace(to_char(v_ult, 'FM999,999,999'), ',', '.')));
  end if;

  insert into public.taller_casos (origen, movil, placa, conductor, conductor_cedula, km, relato, fotos, llegada_en, llegada)
  values ('PORTERIA', b.o_movil, b.o_placa, v_nom, v_ced, v_km, v_rel, n_fotos, now() - make_interval(mins => v_hace),
          public._tport_firma(s.s_id, s.s_nombre) || jsonb_build_object('conductor_por', v_por))
  returning * into c;
  if n_fotos > 0 then
    update public.taller_casos_fotos set caso_id = c.id, usado_en = now()
     where id::text in (select distinct x from jsonb_array_elements_text(d->'fotos') x) and portero_id = s.s_id and usado_en is null;
  end if;
  return jsonb_build_object('ok', true, 'id', c.id, 'movil', c.movil, 'placa', c.placa, 'conductor', c.conductor, 'conductor_por', v_por, 'en', c.llegada_en,
    'registrado', c.llegada->'en', 'fotos', n_fotos);
exception when invalid_text_representation then
  return jsonb_build_object('ok', false, 'error', 'Datos inválidos.');
end $function$;

CREATE OR REPLACE FUNCTION public.tport_salida(p_token text, p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  s record; c public.taller_casos; d jsonb := coalesce(p, '{}'::jsonb);
  v_id bigint; v_ced text; v_nom text; v_km bigint; v_obs text; n_fotos int;
  v_por text; k record;
begin
  select * into s from public._tport_sesion(p_token);
  if s.s_id is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Su sesión terminó. Vuelva a ingresar.'); end if;
  if s.s_debe then return jsonb_build_object('ok', false, 'error', 'Primero cambie la clave temporal.'); end if;
  if jsonb_typeof(d) <> 'object' then return jsonb_build_object('ok', false, 'error', 'Datos inválidos.'); end if;
  if coalesce(d->>'caso', '') !~ '^\d{1,15}$' then return jsonb_build_object('ok', false, 'error', 'Escoja el bus que sale.'); end if;
  v_id := (d->>'caso')::bigint;

  select * into c from public.taller_casos where id = v_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'No se encontró ese bus en el taller.'); end if;
  if c.salida_en is not null then
    if (c.salida->>'portero') = s.s_id::text and c.salida_en > now() - interval '5 minutes' then
      return jsonb_build_object('ok', true, 'repetido', true, 'id', c.id, 'movil', c.movil, 'placa', c.placa, 'en', c.salida_en);
    end if;
    return jsonb_build_object('ok', false, 'error', format('El bus %s ya tiene registrada la salida.', c.movil));
  end if;
  if c.listo is null then
    return jsonb_build_object('ok', false, 'no_listo', true,
      'error', format('El bus %s todavía no está listo para salir: el jefe de mantenimiento no lo ha entregado. Llámelo antes de dejarlo salir.', c.movil));
  end if;

  -- quién se lleva el bus (sql/276): por el CARNET (el texto del QR; la base lo vuelve a buscar), por la CÉDULA, o A_MANO
  if nullif(btrim(coalesce(d->>'carnet', '')), '') is not null then
    select * into k from public._tport_por_carnet(d->>'carnet');
    if k.o_ced is null then
      return jsonb_build_object('ok', false, 'error', 'No se reconoció el carnet del conductor. Léalo otra vez o busque por la cédula.');
    end if;
    v_ced := k.o_ced; v_nom := k.o_nom; v_por := 'CARNET';
  else
    v_ced := nullif(regexp_replace(coalesce(d->>'cedula', ''), '\D', '', 'g'), '');
    if v_ced is not null and length(v_ced) not between 5 and 12 then
      return jsonb_build_object('ok', false, 'error', 'La cédula del conductor no está completa.');
    end if;
    if v_ced is not null then v_nom := public._tport_por_cedula(v_ced); end if;   -- si está en la base, manda ese nombre
    v_por := case when v_nom is not null then 'CEDULA' else 'A_MANO' end;
    v_nom := coalesce(v_nom, nullif(regexp_replace(btrim(coalesce(d->>'conductor', '')), '\s+', ' ', 'g'), ''));
  end if;
  if v_nom is null or length(v_nom) < 3 or length(v_nom) > 120 then
    return jsonb_build_object('ok', false, 'error', 'Escriba quién se lleva el bus (la cédula o el nombre).');
  end if;
  v_km := public._tcaso_num(d->>'km');
  if v_km is null or v_km < 1 or v_km > 2000000 then return jsonb_build_object('ok', false, 'error', 'Escriba el kilometraje del bus.'); end if;
  if c.km is not null and v_km < c.km then
    return jsonb_build_object('ok', false, 'error', format('El kilometraje no puede ser menor que el de la llegada (%s).',
      replace(to_char(c.km, 'FM999,999,999'), ',', '.')));
  end if;
  v_obs := nullif(btrim(coalesce(d->>'obs', '')), '');
  if length(v_obs) > 500 then return jsonb_build_object('ok', false, 'error', 'La observación es muy larga (máximo 500 letras).'); end if;
  n_fotos := public._tport_fotos_validas(s.s_id, 'SALIDA', d->'fotos');
  if n_fotos < 0 then return jsonb_build_object('ok', false, 'error', 'Una de las fotos no terminó de subir. Quítela y tómela otra vez.'); end if;

  update public.taller_casos
     set salida_en = now(), salida_conductor = v_nom, salida_cedula = v_ced, salida_km = v_km, salida_obs = v_obs,
         salida = public._tport_firma(s.s_id, s.s_nombre) || jsonb_build_object('conductor_por', v_por), actualizado_en = now()
   where id = c.id returning * into c;
  if n_fotos > 0 then
    update public.taller_casos_fotos set caso_id = c.id, usado_en = now()
     where id::text in (select distinct x from jsonb_array_elements_text(d->'fotos') x) and portero_id = s.s_id and usado_en is null;
  end if;
  return jsonb_build_object('ok', true, 'id', c.id, 'movil', c.movil, 'placa', c.placa, 'conductor', v_nom, 'conductor_por', v_por, 'en', c.salida_en, 'fotos', n_fotos);
end $function$;

-- ---------------------------------------------------------------------------
-- 4) El caso para el ERP: de dónde salió el conductor (la de sql/272 con conductor_por)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public._tcaso_json(c taller_casos)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
    'id', c.id, 'origen', c.origen, 'bit_key', c.bit_key,
    'en_hoja', case when c.bit_key is null then null
                    else coalesce((select b.en_hoja from public.bitacora_taller b where b.key = c.bit_key), false) end,
    'movil', c.movil, 'placa', c.placa, 'conductor', c.conductor, 'cedula', c.conductor_cedula, 'km', c.km, 'relato', c.relato, 'fotos', c.fotos,
    'fotos_lista', (select coalesce(jsonb_agg(jsonb_build_object('path', f.path, 'etapa', f.etapa, 'en', f.creado_en) order by f.creado_en), '[]'::jsonb)
                      from public.taller_casos_fotos f where f.caso_id = c.id and f.usado_en is not null),
    'llegada', jsonb_build_object('en', c.llegada_en, 'por', coalesce(c.llegada->>'nombre', ''), 'anotado', c.llegada->'en',
                 'conductor_por', c.llegada->>'conductor_por'),
    'diag', case when c.diag is not null then jsonb_build_object(
        'revision', c.revision, 'tipo', c.tipo, 'sistemas', to_jsonb(coalesce(c.sistemas, '{}'::text[])),
        'diagnostico', c.diagnostico, 'estimada', c.salida_estimada, 'por', c.diag->>'nombre', 'en', c.diag->'en') end,
    'ot', case when c.ot is not null then jsonb_build_object(
        'numero', c.ot_numero, 'mecanico', c.ot_mecanico, 'obs', c.ot_obs, 'por', c.ot->>'nombre', 'en', c.ot->'en',
        'trabajos', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'texto', t.texto, 'sistema', t.sistema,
                        'hecho', case when t.hecho_en is not null then jsonb_build_object(
                          'por', coalesce(t.hecho->>'mecanico', t.hecho->>'nombre'), 'anoto', t.hecho->>'nombre', 'en', t.hecho_en) end)
                        order by t.orden, t.id), '[]'::jsonb)
                       from public.taller_casos_trabajos t where t.caso_id = c.id),
        'repuestos', (select coalesce(jsonb_agg(jsonb_build_object('texto', r.texto, 'cant', r.cantidad) order by r.orden, r.id), '[]'::jsonb)
                        from public.taller_casos_repuestos r where r.caso_id = c.id),
        'pedido', case when c.pedido is not null then jsonb_build_object('proveedor', c.proveedor, 'nit', c.nit,
                    'orden_tm', c.orden_tm, 'precio', c.precio, 'por', c.pedido->>'nombre', 'en', c.pedido->'en') end,
        'entrega', case when c.entrega is not null then jsonb_build_object('en', c.entrega_en, 'recibe', c.entrega_recibe,
                     'por', c.entrega->>'nombre', 'anotado', c.entrega->'en') end) end,
    'listo', case when c.listo is not null then jsonb_build_object('obs', c.listo_obs, 'por', c.listo->>'nombre', 'en', c.listo->'en') end,
    'salida', case when c.salida is not null then jsonb_build_object('conductor', c.salida_conductor, 'cedula', c.salida_cedula, 'km', c.salida_km,
                'obs', c.salida_obs, 'por', c.salida->>'nombre', 'en', c.salida_en, 'conductor_por', c.salida->>'conductor_por') end,
    'correcciones', jsonb_array_length(c.historial),
    'etapa', public._tcaso_etapa(c));
$function$;

-- ---------------------------------------------------------------------------
-- 5) Permisos
-- ---------------------------------------------------------------------------
revoke all on function public._norm_palabras(text) from public, anon, authenticated;
revoke all on function public._tport_por_carnet(text) from public, anon, authenticated;
revoke all on function public._tcaso_json(public.taller_casos) from public, anon, authenticated;
revoke all on function public.tport_carnet(text, text) from public;
grant execute on function public.tport_carnet(text, text) to anon, authenticated;
revoke all on function public.tport_llegada(text, jsonb) from public;
grant execute on function public.tport_llegada(text, jsonb) to anon, authenticated;
revoke all on function public.tport_salida(text, jsonb) from public;
grant execute on function public.tport_salida(text, jsonb) to anon, authenticated;

notify pgrst, 'reload schema';

-- ---------------------------------------------------------------------------
-- 6) Comprobación (solo lee; solo conteos)
-- ---------------------------------------------------------------------------
select jsonb_build_object(
  'carnet_para_anon', has_function_privilege('anon', 'public.tport_carnet(text,text)', 'execute'),
  'buscar_carnet_para_anon', has_function_privilege('anon', 'public._tport_por_carnet(text)', 'execute'),
  'buscar_carnet_para_authenticated', has_function_privilege('authenticated', 'public._tport_por_carnet(text)', 'execute'),
  'palabras_para_anon', has_function_privilege('anon', 'public._norm_palabras(text)', 'execute'),
  'llegada_lee_carnet', position('_tport_por_carnet' in pg_get_functiondef('public.tport_llegada(text,jsonb)'::regprocedure)) > 0,
  'salida_lee_carnet', position('_tport_por_carnet' in pg_get_functiondef('public.tport_salida(text,jsonb)'::regprocedure)) > 0,
  'caso_trae_conductor_por', position('conductor_por' in pg_get_functiondef('public._tcaso_json(public.taller_casos)'::regprocedure)) > 0,
  -- los carnets que ya se leyeron en los despachos: cuántos reconoce
  'carnets_leidos', (select count(1) from (select distinct btrim(cond_qr_texto) x from public.despacho_qr
                       where cond_estado = 'LEIDO' and coalesce(btrim(cond_qr_texto), '') <> '') t),
  'carnets_reconocidos', (select count(1) from (select distinct btrim(cond_qr_texto) x from public.despacho_qr
                       where cond_estado = 'LEIDO' and coalesce(btrim(cond_qr_texto), '') <> '') t,
                       lateral public._tport_por_carnet(t.x) r where r.o_ced is not null)) as comprobacion;
