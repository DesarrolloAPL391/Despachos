-- 294: Correspondencia — entradas y salidas SIN archivo: quedan pendientes y la app lo recuerda (29/12/2026)
--
-- Pedido del usuario (29/12): la persona de Gestión Humana y Comunicaciones no puede radicar una salida o una entrada si
-- todavía no tiene el archivo; «que le permita hacer salidas y entradas sin ingresar los archivos, que le deje un
-- pendiente y que ese pendiente se lo esté recordando el aplicativo». No era una falla: sql/239 (09/12) lo exigía a
-- propósito («SOLO con archivo»). Aquí se afloja así:
--   * corr_radicar() acepta la lista de archivos vacía. El radicado queda con su número y con `sin_archivo_desde` (la hora
--     en que quedó pendiente). La confirmación por correo NO sale todavía: ese correo dice «el correo y su archivo adjunto
--     fueron enviados» y lleva el enlace al archivo; sale cuando se sube el archivo. En el historial queda escrito.
--   * corr_subir_pendiente(): sube el archivo que faltaba (o más archivos) a una entrada o salida y, si la confirmación
--     no ha salido, la envía en la misma operación.
--   * Al guardarse cualquier adjunto de ese radicado (también desde la app aparte) la marca se quita sola.
--   * corr_pendientes_archivo(): lo que la app recuerda — los radicados sin archivo de quien pregunta (administración ve
--     todos). Nadie más que estas funciones pone o quita la marca.
-- Lo demás sigue igual: quién radica (corr_radica), los comunicados, el último adjunto que no se borra, los correos.
-- La app aparte de correspondencia sigue pidiendo el archivo (su formulario); con esta base sigue funcionando igual.

-- @@ 1) La marca ---------------------------------------------------------------------------------------------------------
alter table public.radicados add column if not exists sin_archivo_desde timestamptz;
comment on column public.radicados.sin_archivo_desde is
  'Entrada o salida radicada sin archivo (sql/294): desde cuándo falta. La pone corr_radicar y la quita el primer adjunto.';
create index if not exists radicados_sin_archivo_idx on public.radicados (creado_por) where sin_archivo_desde is not null;

-- @@ 2) Al crear: la marca solo la pone corr_radicar (nadie la manda en un insert) -----------------------------------------
create or replace function public.trg_radicados_before_insert()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_anio int;
  v_numero int;
  v_formateado text;
begin
  new.fecha_radicado := coalesce(new.fecha_radicado, now());
  v_anio := extract(year from new.fecha_radicado)::int;

  select numero, numero_formateado into v_numero, v_formateado
  from public.generar_numero_radicado(new.tipo, v_anio);

  new.anio := v_anio;
  new.consecutivo := v_numero;
  new.numero_radicado := v_formateado;
  new.estado := 'pendiente';
  new.estado_aprobacion := case when new.tipo = 'comunicado' then 'pendiente' else null end;
  new.creado_por := auth.uid();
  new.revisor_id := null;                                    -- sql/239: los comunicados los aprueba la Gerencia
  new.correo_enviado_at := null;
  new.areas_alcanzadas := case when new.tipo = 'comunicado'
    then (select array_agg(distinct x) from unnest(new.areas_alcanzadas) x where exists (select 1 from public.areas a where a.id = x)) end;
  -- sql/294: «sin archivo» solo una entrada o salida, y solo si la crea corr_radicar sin archivos
  new.sin_archivo_desde := case when new.tipo in ('entrada', 'salida') and coalesce(current_setting('app.corr_sin_archivo', true), '') = '1'
    then now() end;
  new.created_at := now();
  new.updated_at := now();
  return new;
end $function$;

-- @@ 3) Al editar: la marca no se toca a mano --------------------------------------------------------------------------
create or replace function public.trg_radicados_before_update()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  new.numero_radicado := old.numero_radicado;
  new.tipo := old.tipo;
  new.anio := old.anio;
  new.consecutivo := old.consecutivo;
  new.fecha_radicado := old.fecha_radicado;
  new.creado_por := old.creado_por;
  new.created_at := old.created_at;
  new.updated_at := now();
  if auth.uid() is not null then
    -- revisor_id (sql/205) ya no se usa; solo un administrador lo toca
    if new.revisor_id is distinct from old.revisor_id and not public.is_admin() then
      new.revisor_id := old.revisor_id;
    end if;
    -- La hora del último correo la ponen solo las funciones que lo envían
    if new.correo_enviado_at is distinct from old.correo_enviado_at and coalesce(current_setting('app.corr_envio', true), '') <> '1' then
      new.correo_enviado_at := old.correo_enviado_at;
    end if;
    -- sql/294: «sin archivo» lo quita solo el adjunto que llega (trg_adjuntos_quita_pendiente)
    if new.sin_archivo_desde is distinct from old.sin_archivo_desde and coalesce(current_setting('app.corr_archivo', true), '') <> '1' then
      new.sin_archivo_desde := old.sin_archivo_desde;
    end if;
    -- Ya aprobado, las áreas alcanzadas solo las cambia la Gerencia
    if new.areas_alcanzadas is distinct from old.areas_alcanzadas and old.estado_aprobacion = 'aprobado' and not public.corr_aprueba() then
      new.areas_alcanzadas := old.areas_alcanzadas;
    end if;
    -- Aprobar o rechazar: solo la Gerencia. Quien lo creó (o un administrador) solo devuelve a revisión uno rechazado.
    if new.estado_aprobacion is distinct from old.estado_aprobacion then
      if public.corr_puede_decidir(old.id) then
        null;
      elsif old.estado_aprobacion = 'rechazado' and new.estado_aprobacion = 'pendiente'
            and (old.creado_por = auth.uid() or public.is_admin()) then
        null;
      else
        new.estado_aprobacion := old.estado_aprobacion;
      end if;
    end if;
  end if;
  return new;
end $function$;

-- @@ 4) Llega un adjunto: el radicado deja de estar «sin archivo» ----------------------------------------------------------
create or replace function public.trg_adjuntos_quita_pendiente()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if exists (select 1 from public.radicados where id = new.radicado_id and sin_archivo_desde is not null) then
    perform set_config('app.corr_archivo', '1', true);
    update public.radicados set sin_archivo_desde = null where id = new.radicado_id;
    perform set_config('app.corr_archivo', '', true);
  end if;
  return null;
end $function$;
revoke all on function public.trg_adjuntos_quita_pendiente() from public, anon, authenticated;
drop trigger if exists trg_adjuntos_quita_pendiente on public.radicado_adjuntos;
create trigger trg_adjuntos_quita_pendiente after insert on public.radicado_adjuntos
  for each row execute function public.trg_adjuntos_quita_pendiente();

-- @@ 5) corr_radicar: con archivos como siempre; sin archivos queda pendiente y sin correo ------------------------------
-- p_adjuntos: [{ruta, nombre, mime, tamano, url}] — ruta «<p_id>/…», subida por quien radica; url = enlace firmado.
-- Vacío (o null): se radica SIN archivo.
create or replace function public.corr_radicar(p_id uuid, p_tipo text, p_datos jsonb, p_adjuntos jsonb)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_asunto text := btrim(coalesce(p_datos->>'asunto', ''));
  v_rem text := btrim(coalesce(p_datos->>'remitente', ''));
  v_rem_c text := lower(btrim(coalesce(p_datos->>'remitente_correo', '')));
  v_des text := btrim(coalesce(p_datos->>'destinatario', ''));
  v_des_c text := lower(btrim(coalesce(p_datos->>'destinatario_correo', '')));
  v_medio text := nullif(btrim(coalesce(p_datos->>'medio', '')), '');
  v_obs text := nullif(btrim(coalesce(p_datos->>'observaciones', '')), '');
  v_area uuid;
  v_num text;
  a jsonb;
  v_env jsonb;
  v_sin boolean := p_adjuntos is null or (jsonb_typeof(p_adjuntos) = 'array' and jsonb_array_length(p_adjuntos) = 0);
begin
  if auth.uid() is null or not public.corr_radica() then
    raise exception 'Solo las personas autorizadas radican la correspondencia de entrada y salida' using errcode = '42501';
  end if;
  if p_tipo is null or p_tipo not in ('entrada', 'salida') then
    raise exception 'Tipo de radicado no válido';
  end if;
  if p_id is null then
    raise exception 'Falta el identificador del radicado';
  end if;
  if exists (select 1 from public.radicados where id = p_id) then
    raise exception 'Ese radicado ya existe';
  end if;
  if length(v_asunto) < 3 then
    raise exception 'Escribe el asunto (al menos 3 caracteres)';
  end if;
  if length(v_rem) < 2 then
    raise exception 'Escribe el nombre del remitente';
  end if;
  if not public._corr_correo_ok(v_rem_c) then
    raise exception 'El correo del remitente no es válido';
  end if;
  if length(v_des) < 2 then
    raise exception 'Escribe el nombre del destinatario';
  end if;
  if not public._corr_correo_ok(v_des_c) then
    raise exception 'El correo del destinatario no es válido';
  end if;
  if v_medio is null or not (v_medio = any (case when p_tipo = 'entrada' then array['fisico', 'correo_electronico', 'otro']
                                                 else array['fisico', 'mensajeria', 'correo_electronico', 'entrega_personal', 'otro'] end)) then
    raise exception 'Elige el medio de %', case when p_tipo = 'entrada' then 'recepción' else 'envío' end;
  end if;
  begin
    v_area := (p_datos->>'area_id')::uuid;
  exception when others then
    v_area := null;
  end;
  if v_area is null or not exists (select 1 from public.areas where id = v_area and activo) then
    raise exception 'Elige un área activa';
  end if;
  if not v_sin then
    if jsonb_typeof(p_adjuntos) <> 'array' then
      raise exception 'La lista de archivos no es válida';
    end if;
    if jsonb_array_length(p_adjuntos) > 20 then
      raise exception 'Máximo 20 archivos por radicado';
    end if;
    for a in select x from jsonb_array_elements(p_adjuntos) x loop
      if jsonb_typeof(a) <> 'object' or coalesce(a->>'ruta', '') not like p_id::text || '/_%' or position('..' in a->>'ruta') > 0 then
        raise exception 'Ruta de archivo no válida';
      end if;
      if not exists (select 1 from storage.objects o
                      where o.bucket_id = 'adjuntos' and o.name = a->>'ruta' and o.owner_id = auth.uid()::text) then
        raise exception 'El archivo «%» no terminó de subir: vuelve a intentarlo', left(coalesce(a->>'nombre', ''), 100);
      end if;
    end loop;
  end if;

  perform set_config('app.corr_sin_archivo', case when v_sin then '1' else '' end, true);
  insert into public.radicados (id, tipo, asunto, remitente, remitente_correo, destinatario, destinatario_correo,
                                medio_recepcion, area_actual_id, area_origen_id, observaciones)
  values (p_id, p_tipo, left(v_asunto, 500), left(v_rem, 300), v_rem_c, left(v_des, 300), v_des_c,
          v_medio, v_area, case when p_tipo = 'salida' then v_area end, left(v_obs, 2000))
  returning numero_radicado into v_num;
  perform set_config('app.corr_sin_archivo', '', true);

  if v_sin then
    -- Sin archivo: queda pendiente; la confirmación sale cuando se suba (corr_subir_pendiente)
    perform public._corr_registrar_correo(p_id,
      '📎 Radicado sin archivo: queda pendiente subirlo. La confirmación por correo a ' || v_rem_c || ' con copia a ' || v_des_c
      || ' sale cuando se suba.', false);
    return jsonb_build_object('id', p_id, 'numero_radicado', v_num, 'sin_archivo', true, 'enviado', false, 'para', v_rem_c, 'cc', v_des_c);
  end if;

  insert into public.radicado_adjuntos (radicado_id, nombre_archivo, ruta_storage, tipo_mime, tamano_bytes, categoria)
  select p_id, left(coalesce(nullif(btrim(x->>'nombre'), ''), 'archivo'), 255), x->>'ruta', left(nullif(x->>'mime', ''), 150),
         case when coalesce(x->>'tamano', '') ~ '^[0-9]{1,15}$' then (x->>'tamano')::bigint end, null
    from jsonb_array_elements(p_adjuntos) x;

  v_env := public._corr_confirmar(p_id,
    (select jsonb_agg(jsonb_build_object('nombre', x->>'nombre', 'url', x->>'url')) from jsonb_array_elements(p_adjuntos) x));
  return jsonb_build_object('id', p_id, 'numero_radicado', v_num, 'sin_archivo', false) || v_env;
end $function$;

-- @@ 6) Subir el archivo que faltaba (y enviar la confirmación si no ha salido) ----------------------------------------
create or replace function public.corr_subir_pendiente(p_id uuid, p_adjuntos jsonb)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  r record;
  a jsonb;
  n int;
  v_env jsonb := null;
begin
  if auth.uid() is null or not (public.corr_radica() or public.is_admin()) then
    raise exception 'Solo quien radica la correspondencia (o un administrador) sube el archivo' using errcode = '42501';
  end if;
  select * into r from public.radicados where id = p_id and tipo in ('entrada', 'salida') for update;
  if not found or not public.puede_gestionar_radicado(p_id) then
    raise exception 'Radicado no encontrado';
  end if;
  if p_adjuntos is null or jsonb_typeof(p_adjuntos) <> 'array' or jsonb_array_length(p_adjuntos) = 0 then
    raise exception 'Elige el archivo que vas a subir';
  end if;
  n := jsonb_array_length(p_adjuntos);
  if n > 20 then
    raise exception 'Máximo 20 archivos a la vez';
  end if;
  for a in select x from jsonb_array_elements(p_adjuntos) x loop
    if jsonb_typeof(a) <> 'object' or coalesce(a->>'ruta', '') not like p_id::text || '/_%' or position('..' in a->>'ruta') > 0 then
      raise exception 'Ruta de archivo no válida';
    end if;
    if not exists (select 1 from storage.objects o
                    where o.bucket_id = 'adjuntos' and o.name = a->>'ruta' and o.owner_id = auth.uid()::text) then
      raise exception 'El archivo «%» no terminó de subir: vuelve a intentarlo', left(coalesce(a->>'nombre', ''), 100);
    end if;
    if exists (select 1 from public.radicado_adjuntos x where x.ruta_storage = a->>'ruta') then
      raise exception 'Ese archivo ya está en el radicado';
    end if;
  end loop;

  insert into public.radicado_adjuntos (radicado_id, nombre_archivo, ruta_storage, tipo_mime, tamano_bytes, categoria)
  select p_id, left(coalesce(nullif(btrim(x->>'nombre'), ''), 'archivo'), 255), x->>'ruta', left(nullif(x->>'mime', ''), 150),
         case when coalesce(x->>'tamano', '') ~ '^[0-9]{1,15}$' then (x->>'tamano')::bigint end, null
    from jsonb_array_elements(p_adjuntos) x;               -- el disparador quita la marca «sin archivo»

  if r.sin_archivo_desde is not null then
    perform public._corr_registrar_correo(p_id,
      '📎 Se subió el archivo que faltaba (' || n || ' archivo' || case when n = 1 then '' else 's' end || ')', false);
  end if;
  -- La confirmación: si no ha salido y el radicado tiene los dos correos (los de antes de sql/239 no los tienen)
  if r.correo_enviado_at is null and public._corr_correo_ok(r.remitente_correo) and public._corr_correo_ok(r.destinatario_correo) then
    v_env := public._corr_confirmar(p_id,
      (select jsonb_agg(jsonb_build_object('nombre', x->>'nombre', 'url', x->>'url')) from jsonb_array_elements(p_adjuntos) x));
  end if;
  return jsonb_build_object('id', p_id, 'numero_radicado', r.numero_radicado, 'subidos', n,
                            'estaba_pendiente', r.sin_archivo_desde is not null, 'confirmacion', v_env);
end $function$;
revoke all on function public.corr_subir_pendiente(uuid, jsonb) from public, anon;
grant execute on function public.corr_subir_pendiente(uuid, jsonb) to authenticated;

-- @@ 7) Lo que la app recuerda: los radicados sin archivo de quien pregunta (administración: todos) --------------------
create or replace function public.corr_pendientes_archivo()
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path to 'public'
as $function$
begin
  if auth.uid() is null or not (public.corr_radica() or public.is_admin()) then
    return '[]'::jsonb;
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', r.id, 'numero_radicado', r.numero_radicado, 'tipo', r.tipo, 'asunto', left(r.asunto, 200),
             'desde', r.sin_archivo_desde, 'mio', r.creado_por = auth.uid(),
             'quien', (select p.nombre_completo from public.profiles p where p.id = r.creado_por))
           order by r.sin_archivo_desde)
      from public.radicados r
     where r.sin_archivo_desde is not null and r.tipo in ('entrada', 'salida')
       and (r.creado_por = auth.uid() or public.is_admin())), '[]'::jsonb);
end $function$;
revoke all on function public.corr_pendientes_archivo() from public, anon;
grant execute on function public.corr_pendientes_archivo() to authenticated;
