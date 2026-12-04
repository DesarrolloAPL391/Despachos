-- ============================================================================================
-- 227) ✍️ ACUERDO DE VACACIONES FRACCIONADAS: EL AFILIADO APRUEBA ANTES QUE EL CONDUCTOR (sobre sql/225)
--
-- Pedido (03/12/2026): "para los afiliados también debe de estar la aprobación". Decisión del usuario
-- (AskUserQuestion, 03/12/2026): el afiliado aprueba las fechas ANTES de que el conductor vea el acuerdo.
--
-- CÓMO QUEDA
--   * Conductor de la flota de la empresa: igual que antes (Gestión Humana publica → el conductor lo ve).
--   * Conductor del bus de un afiliado (el mismo criterio de vacaciones: _vac_area_tipo = 'AFILIADO'):
--       Gestión Humana publica → estado POR_AFILIADO (el conductor todavía NO lo ve)
--       → el afiliado del bus aprueba desde su cuenta («🏖️ Vacaciones de mis conductores»), o Gestión Humana
--         en su nombre con la fecha y el soporte de la autorización (como en vacaciones, sql/169)
--       → PENDIENTE: el conductor lo ve, lo lee y firma (o no).
--     Si el afiliado no aprueba (con motivo), vuelve a BORRADOR para que Gestión Humana lo cambie.
--     Si Gestión Humana cambia las fechas de uno ya aprobado, vuelve al afiliado (y el conductor deja de verlo).
--     Mientras el conductor no responda, el afiliado puede quitar su aprobación.
--   * Las solicitudes FO-GH-82 que salen de un acuerdo aprobado por el afiliado ya llevan esa aprobación en la
--     casilla del área (no se le pide dos veces).
-- Al aplicar no hay ningún acuerdo creado (sql/225 se aplicó el 03/12): no hay nada que migrar.
-- ============================================================================================
set lock_timeout = '5s';

-- 1) Columnas y estado nuevo ---------------------------------------------------------------------------
alter table public.vac_acuerdos
  add column if not exists req_afiliado   boolean not null default false,  -- conductor del bus de un afiliado
  add column if not exists afiliado       text,                            -- nombre del afiliado (del Perfil)
  add column if not exists afil_estado    text check (afil_estado in ('APROBADO', 'NEGADO')),
  add column if not exists afil_nota      text,                            -- el motivo si no aprobó
  add column if not exists afil_por       text,
  add column if not exists afil_en        timestamptz,
  add column if not exists afil_en_nombre boolean,                         -- true = lo marcó Gestión Humana en su nombre
  add column if not exists afil_fecha     date,                            -- cuándo autorizó, si lo registró Gestión Humana
  add column if not exists afil_doc       jsonb;                           -- soporte {path, nombre} en el bucket 'vacaciones'
alter table public.vac_acuerdos drop constraint if exists vac_acuerdos_estado_check;
alter table public.vac_acuerdos add constraint vac_acuerdos_estado_check
  check (estado in ('BORRADOR', 'POR_AFILIADO', 'PENDIENTE', 'ACEPTADO', 'NO_ACEPTADO', 'ANULADO'));
drop index if exists public.vac_acuerdos_vivo_uq;
create unique index vac_acuerdos_vivo_uq on public.vac_acuerdos (cedula, lower(temporada))
  where estado in ('BORRADOR', 'POR_AFILIADO', 'PENDIENTE', 'ACEPTADO');

-- El soporte cuando Gestión Humana marca en nombre del afiliado (misma bolsa privada de vacaciones).
drop policy if exists vaa_docs_ins on storage.objects;
create policy vaa_docs_ins on storage.objects for insert to authenticated
  with check (bucket_id = 'vacaciones' and (select public.es_talento_humano())
              and name ~ '^a/[0-9]+/afiliado-[0-9]+\.(pdf|jpg|png|webp)$');

-- 2) Guardar: decide si pasa por el afiliado -------------------------------------------------------------
create or replace function public._vaa_guardar(
  p_id bigint, p_cedula text, p_temporada text, p_periodo text, p_bloques jsonb, p_nota text,
  p_publicar boolean, p_por text)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  v_a public.vac_acuerdos; v_p jsonb; v_b jsonb; v_ced text; v_otro bigint;
  v_temp text := nullif(left(trim(coalesce(p_temporada, '')), 80), '');
  v_per text := nullif(left(trim(coalesce(p_periodo, '')), 60), '');
  v_nota text := nullif(left(trim(coalesce(p_nota, '')), 400), '');
  v_pub boolean := coalesce(p_publicar, false);
  v_cambio boolean; v_req boolean; v_sigue_aprobado boolean; v_est text; v_antes text;
begin
  if v_temp is null then
    return jsonb_build_object('ok', false, 'error', 'Escribe la temporada (p. ej. «Diciembre 2026 – enero 2027»).');
  end if;
  if p_id is not null then
    select * into v_a from public.vac_acuerdos where id = p_id for update;
    if not found then return jsonb_build_object('ok', false, 'error', 'No existe ese acuerdo.'); end if;
    if v_a.estado not in ('BORRADOR', 'POR_AFILIADO', 'PENDIENTE') then
      return jsonb_build_object('ok', false, 'error',
        'Este acuerdo ya fue respondido o está anulado: no se edita. Para cambiarlo, reprográmalo.');
    end if;
    v_ced := v_a.cedula;
  else
    v_ced := regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g');
    select p.cedula into v_ced from public.perfilsociodemografico p
     where regexp_replace(p.cedula, '\D', '', 'g') = v_ced order by (p.estado = 'ACTIVO') desc limit 1;
  end if;
  v_p := public._vac_persona(v_ced);
  if v_p is null then return jsonb_build_object('ok', false, 'error', 'Esa cédula no está en el Perfil.'); end if;
  if v_p ->> 'estado' <> 'ACTIVO' then
    return jsonb_build_object('ok', false, 'error', 'La persona aparece inactiva en el Perfil.');
  end if;
  -- 227: el mismo criterio de vacaciones para saber si el área es el afiliado.
  v_req := public._vac_area_tipo(v_p ->> 'tipo', (v_p ->> 'flota_propia')::boolean) = 'AFILIADO';
  v_b := public._vaa_bloques(p_bloques, coalesce((v_p ->> 'sabado_habil')::boolean, true));
  if v_pub and not (v_b ->> 'completo')::boolean then
    return jsonb_build_object('ok', false, 'faltan', v_b -> 'faltan', 'error',
      'No se puede publicar: ' || (select string_agg(x, ' ') from jsonb_array_elements_text(v_b -> 'faltan') x));
  end if;
  select a.id into v_otro from public.vac_acuerdos a
   where a.cedula = v_p ->> 'cedula' and lower(a.temporada) = lower(v_temp)
     and a.estado in ('BORRADOR', 'POR_AFILIADO', 'PENDIENTE', 'ACEPTADO') and a.id is distinct from p_id limit 1;
  if v_otro is not null then
    return jsonb_build_object('ok', false, 'id_otro', v_otro, 'error',
      'Esta persona ya tiene un acuerdo vivo de esa temporada (# ' || v_otro || ').');
  end if;

  if p_id is null then
    v_est := case when not v_pub then 'BORRADOR' when v_req then 'POR_AFILIADO' else 'PENDIENTE' end;
    insert into public.vac_acuerdos (cedula, nombre, cargo, codigo, vehiculo, temporada, periodo, sabado_habil,
                                     bloques, nota, estado, publicado_en, publicado_por, creado_por, req_afiliado, afiliado)
    values (v_p ->> 'cedula', v_p ->> 'nombre', v_p ->> 'cargo', v_p ->> 'codigo', v_p ->> 'vehiculo', v_temp, v_per,
            coalesce((v_p ->> 'sabado_habil')::boolean, true), v_b -> 'bloques', v_nota, v_est,
            case when v_est = 'PENDIENTE' then now() end, case when v_pub then p_por end, p_por, v_req, v_p ->> 'afiliado')
    returning * into v_a;
    perform public._vaa_evento(v_a.id, 'CREADO',
      jsonb_build_object('temporada', v_temp, 'periodo', v_per, 'bloques', v_b -> 'bloques'), p_por);
    if v_est = 'POR_AFILIADO' then perform public._vaa_evento(v_a.id, 'AL_AFILIADO', null, p_por); end if;
    if v_est = 'PENDIENTE' then perform public._vaa_evento(v_a.id, 'PUBLICADO', null, p_por); end if;
  else
    v_antes := v_a.estado;
    -- Si cambia lo que el conductor ve, cuenta como no visto (tiene que volver a abrirlo).
    v_cambio := v_a.bloques is distinct from (v_b -> 'bloques') or v_a.temporada is distinct from v_temp
                or v_a.periodo is distinct from v_per;
    -- Lo que aprobó el afiliado vale mientras no cambien las fechas.
    v_sigue_aprobado := v_req and v_a.afil_estado = 'APROBADO' and not v_cambio;
    v_est := case when v_antes = 'BORRADOR' and not v_pub then 'BORRADOR'
                  when v_req and not v_sigue_aprobado then 'POR_AFILIADO'
                  else 'PENDIENTE' end;
    update public.vac_acuerdos
       set temporada = v_temp, periodo = v_per, bloques = v_b -> 'bloques', nota = v_nota,
           nombre = v_p ->> 'nombre', cargo = v_p ->> 'cargo', codigo = v_p ->> 'codigo', vehiculo = v_p ->> 'vehiculo',
           sabado_habil = coalesce((v_p ->> 'sabado_habil')::boolean, true),
           req_afiliado = v_req, afiliado = v_p ->> 'afiliado',
           visto_en = case when v_cambio then null else visto_en end,
           estado = v_est,
           publicado_en = case when v_est <> 'PENDIENTE' then null when v_antes = 'PENDIENTE' then publicado_en else now() end,
           publicado_por = case when v_antes = 'BORRADOR' and v_pub then p_por else publicado_por end,
           -- vuelve al afiliado: su decisión anterior ya no aplica (queda en el historial)
           afil_estado    = case when v_est = 'PENDIENTE' and v_sigue_aprobado then afil_estado
                                 when v_est = 'BORRADOR' then afil_estado end,
           afil_nota      = case when v_est = 'PENDIENTE' and v_sigue_aprobado then afil_nota
                                 when v_est = 'BORRADOR' then afil_nota end,
           afil_por       = case when v_est = 'PENDIENTE' and v_sigue_aprobado then afil_por
                                 when v_est = 'BORRADOR' then afil_por end,
           afil_en        = case when v_est = 'PENDIENTE' and v_sigue_aprobado then afil_en
                                 when v_est = 'BORRADOR' then afil_en end,
           afil_en_nombre = case when v_est = 'PENDIENTE' and v_sigue_aprobado then afil_en_nombre
                                 when v_est = 'BORRADOR' then afil_en_nombre end,
           afil_fecha     = case when v_est = 'PENDIENTE' and v_sigue_aprobado then afil_fecha
                                 when v_est = 'BORRADOR' then afil_fecha end,
           afil_doc       = case when v_est = 'PENDIENTE' and v_sigue_aprobado then afil_doc
                                 when v_est = 'BORRADOR' then afil_doc end,
           actualizado_en = now()
     where id = p_id
    returning * into v_a;
    if v_cambio then
      perform public._vaa_evento(p_id, 'MODIFICADO', jsonb_build_object('temporada', v_temp, 'periodo', v_per,
        'bloques', v_b -> 'bloques'), p_por);
    end if;
    if v_est = 'POR_AFILIADO' and v_antes <> 'POR_AFILIADO' then
      perform public._vaa_evento(p_id, 'AL_AFILIADO', case when v_antes = 'PENDIENTE'
        then jsonb_build_object('motivo', 'Cambiaron las fechas: el afiliado las vuelve a aprobar') end, p_por);
    end if;
    if v_est = 'PENDIENTE' and v_antes <> 'PENDIENTE' then
      perform public._vaa_evento(p_id, 'PUBLICADO', null, p_por);
    end if;
  end if;
  return jsonb_build_object('ok', true, 'id', v_a.id, 'estado', v_a.estado, 'completo', v_b -> 'completo',
                            'faltan', v_b -> 'faltan', 'alertas', v_b -> 'alertas', 'bloques', v_b -> 'bloques',
                            'req_afiliado', v_a.req_afiliado);
exception when unique_violation then
  return jsonb_build_object('ok', false, 'error', 'Esta persona ya tiene un acuerdo vivo de esa temporada.');
end $$;
revoke all on function public._vaa_guardar(bigint, text, text, text, jsonb, text, boolean, text) from public, anon, authenticated;

-- 3) Cargue desde Excel: el borrador o el que está con el afiliado o publicado se puede cambiar ---------------
create or replace function public.vac_acuerdo_importar(p_temporada text, p_filas jsonb, p_publicar boolean default false)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  f jsonb; v_r jsonb; v_out jsonb := '[]'::jsonb; v_ced text; v_a public.vac_acuerdos;
  v_por text := lower(coalesce(auth.email(), '')); v_temp text := nullif(trim(coalesce(p_temporada, '')), '');
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana carga los acuerdos de vacaciones.');
  end if;
  if v_temp is null then return jsonb_build_object('ok', false, 'error', 'Escribe la temporada.'); end if;
  if p_filas is null or jsonb_typeof(p_filas) <> 'array' or jsonb_array_length(p_filas) = 0 then
    return jsonb_build_object('ok', false, 'error', 'El archivo no trae filas.');
  end if;
  if jsonb_array_length(p_filas) > 1500 then
    return jsonb_build_object('ok', false, 'error', 'Son demasiadas filas (máximo 1.500).');
  end if;
  for f in select x from jsonb_array_elements(p_filas) x loop
    v_ced := regexp_replace(coalesce(f ->> 'cedula', ''), '\D', '', 'g');
    begin
      select a.* into v_a from public.vac_acuerdos a
       where regexp_replace(a.cedula, '\D', '', 'g') = v_ced and lower(a.temporada) = lower(v_temp)
         and a.estado in ('BORRADOR', 'POR_AFILIADO', 'PENDIENTE', 'ACEPTADO') limit 1;
      if v_ced = '' then
        v_r := jsonb_build_object('ok', false, 'error', 'Fila sin cédula.');
      elsif v_a.id is not null and v_a.estado = 'ACEPTADO' then
        v_r := jsonb_build_object('ok', false, 'id', v_a.id, 'error', 'Ya aceptó el acuerdo de esa temporada: no se cambió (reprográmalo si hace falta).');
      else
        v_r := public._vaa_guardar(v_a.id, v_ced, v_temp, f ->> 'periodo', f -> 'bloques', null, p_publicar, v_por);
      end if;
    exception when others then
      v_r := jsonb_build_object('ok', false, 'error', 'No se pudo: ' || sqlerrm);
    end;
    v_out := v_out || (jsonb_build_object('cedula', v_ced, 'fila', f -> 'fila') || v_r);
    v_a := null;
  end loop;
  return jsonb_build_object('ok', true, 'filas', v_out,
    'creados_o_cambiados', (select count(*) from jsonb_array_elements(v_out) x where (x ->> 'ok')::boolean),
    'con_error', (select count(*) from jsonb_array_elements(v_out) x where not (x ->> 'ok')::boolean));
end $$;
revoke all on function public.vac_acuerdo_importar(text, jsonb, boolean) from public, anon;
grant execute on function public.vac_acuerdo_importar(text, jsonb, boolean) to authenticated;

-- 4) Publicar varios borradores: los de conductores de afiliados van primero al afiliado -------------------
create or replace function public.vac_acuerdo_publicar(p_ids bigint[])
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare v_a public.vac_acuerdos; v_b jsonb; v_pub int := 0; v_afi int := 0; v_inc bigint[] := '{}';
        v_por text := lower(coalesce(auth.email(), '')); v_est text;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana publica los acuerdos.');
  end if;
  for v_a in select * from public.vac_acuerdos where id = any (coalesce(p_ids, '{}')) and estado = 'BORRADOR' for update loop
    v_b := public._vaa_bloques(v_a.bloques, v_a.sabado_habil);
    if not (v_b ->> 'completo')::boolean then v_inc := array_append(v_inc, v_a.id); continue; end if;
    v_est := case when v_a.req_afiliado then 'POR_AFILIADO' else 'PENDIENTE' end;
    update public.vac_acuerdos set estado = v_est, bloques = v_b -> 'bloques',
           publicado_en = case when v_est = 'PENDIENTE' then now() end, publicado_por = v_por, visto_en = null,
           afil_estado = null, afil_nota = null, afil_por = null, afil_en = null, afil_en_nombre = null,
           afil_fecha = null, afil_doc = null, actualizado_en = now()
     where id = v_a.id;
    if v_est = 'POR_AFILIADO' then
      perform public._vaa_evento(v_a.id, 'AL_AFILIADO', null, v_por); v_afi := v_afi + 1;
    else
      perform public._vaa_evento(v_a.id, 'PUBLICADO', null, v_por);
    end if;
    v_pub := v_pub + 1;
  end loop;
  return jsonb_build_object('ok', true, 'publicados', v_pub, 'al_afiliado', v_afi, 'incompletos', to_jsonb(v_inc));
end $$;
revoke all on function public.vac_acuerdo_publicar(bigint[]) from public, anon;
grant execute on function public.vac_acuerdo_publicar(bigint[]) to authenticated;

-- 5) Reprogramar: el nuevo hereda si pasa por el afiliado (y vuelve a pasar) ----------------------------------
create or replace function public.vac_acuerdo_reprogramar(p_id bigint, p_motivo text)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare v_a public.vac_acuerdos; v_m text := nullif(left(trim(coalesce(p_motivo, '')), 300), ''); v_viv int[];
        v_por text := lower(coalesce(auth.email(), '')); v_nuevo bigint;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana reprograma un acuerdo.');
  end if;
  if v_m is null or length(v_m) < 5 then return jsonb_build_object('ok', false, 'error', 'Escribe el motivo.'); end if;
  select * into v_a from public.vac_acuerdos where id = p_id for update;
  if not found or v_a.estado not in ('PENDIENTE', 'ACEPTADO', 'NO_ACEPTADO') then
    return jsonb_build_object('ok', false, 'error', 'Solo se reprograma un acuerdo publicado o respondido.');
  end if;
  v_viv := public._vaa_solicitudes_vivas(p_id);
  if cardinality(v_viv) > 0 then
    return jsonb_build_object('ok', false, 'error', 'Primero anula en 🏖️ Vacaciones las solicitudes que salieron de este acuerdo (radicado # '
      || array_to_string(v_viv, ', # ') || ').');
  end if;
  update public.vac_acuerdos set estado = 'ANULADO', anulado_en = now(), anulado_por = v_por,
         anulado_motivo = 'Reprogramado: ' || v_m, actualizado_en = now()
   where id = p_id;
  insert into public.vac_acuerdos (cedula, nombre, cargo, codigo, vehiculo, temporada, periodo, sabado_habil, bloques,
                                   nota, estado, reemplaza_a, creado_por, req_afiliado, afiliado)
  values (v_a.cedula, v_a.nombre, v_a.cargo, v_a.codigo, v_a.vehiculo, v_a.temporada, v_a.periodo, v_a.sabado_habil,
          v_a.bloques, v_a.nota, 'BORRADOR', v_a.id, v_por, v_a.req_afiliado, v_a.afiliado)
  returning id into v_nuevo;
  perform public._vaa_evento(p_id, 'ANULADO', jsonb_build_object('motivo', 'Reprogramado: ' || v_m, 'nuevo', v_nuevo), v_por);
  perform public._vaa_evento(v_nuevo, 'CREADO', jsonb_build_object('reprograma', p_id, 'motivo', v_m, 'bloques', v_a.bloques), v_por);
  return jsonb_build_object('ok', true, 'id', v_nuevo);
end $$;
revoke all on function public.vac_acuerdo_reprogramar(bigint, text) from public, anon;
grant execute on function public.vac_acuerdo_reprogramar(bigint, text) to authenticated;

-- 6) La decisión del afiliado (desde su cuenta) o de Gestión Humana en su nombre ------------------------------
--    p_estado: APROBADO (pasa al conductor), NEGADO (con motivo: vuelve a borrador) o PENDIENTE (quitar la
--    aprobación mientras el conductor no haya respondido: deja de verlo).
create or replace function public.vac_acuerdo_afiliado_decidir(
  p_id bigint, p_estado text, p_nota text default null,
  p_fecha date default null, p_doc_path text default null, p_doc_nombre text default null)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  v_a public.vac_acuerdos;
  v_yo text := lower(coalesce(auth.email(), ''));
  v_nota text := nullif(left(btrim(coalesce(p_nota, '')), 300), '');
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_propia boolean;
  v_doc jsonb;
begin
  if p_estado is null or p_estado not in ('APROBADO', 'NEGADO', 'PENDIENTE') then
    return jsonb_build_object('ok', false, 'error', 'Decisión no válida.');
  end if;
  if p_estado = 'NEGADO' and (v_nota is null or length(v_nota) < 5) then
    return jsonb_build_object('ok', false, 'error', 'Escribe por qué no apruebas esas fechas: Gestión Humana lo lee para cambiarlas.');
  end if;
  select * into v_a from public.vac_acuerdos where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe ese acuerdo.'); end if;
  if not v_a.req_afiliado then
    return jsonb_build_object('ok', false, 'error', 'Este acuerdo no pasa por el afiliado (conductor de la flota de la empresa).');
  end if;
  v_propia := public.es_vac_afiliado_de(v_a.vehiculo);
  if not v_propia and not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Este acuerdo lo aprueba el afiliado del bus, o Gestión Humana en su nombre.');
  end if;

  if p_estado = 'PENDIENTE' then
    if v_a.estado <> 'PENDIENTE' or v_a.afil_estado is distinct from 'APROBADO' or v_a.respuesta_en is not null then
      return jsonb_build_object('ok', false, 'error', 'Ya no se puede quitar: el conductor ya respondió o el acuerdo cambió.');
    end if;
    update public.vac_acuerdos
       set estado = 'POR_AFILIADO', publicado_en = null, afil_estado = null, afil_nota = null, afil_por = null,
           afil_en = null, afil_en_nombre = null, afil_fecha = null, afil_doc = null, actualizado_en = now()
     where id = p_id;
    perform public._vaa_evento(p_id, 'AFILIADO_QUITADO', jsonb_build_object('en_nombre', not v_propia), v_yo);
    return jsonb_build_object('ok', true, 'estado', 'POR_AFILIADO');
  end if;

  if v_a.estado <> 'POR_AFILIADO' then
    return jsonb_build_object('ok', false, 'error', 'Este acuerdo ya no está esperando la aprobación del afiliado.');
  end if;
  if p_estado = 'APROBADO' and public._vaa_incompleto(v_a.bloques) then
    return jsonb_build_object('ok', false, 'error', 'Al acuerdo le falta información de algún bloque.');
  end if;
  if not v_propia and coalesce(p_fecha, v_hoy) > v_hoy then
    return jsonb_build_object('ok', false, 'error', 'La fecha de la autorización no puede ser futura.');
  end if;
  if p_doc_path is not null then
    if v_propia or p_doc_path !~ ('^a/' || p_id || '/afiliado-[0-9]+\.(pdf|jpg|png|webp)$')
       or not exists (select 1 from storage.objects where bucket_id = 'vacaciones' and name = p_doc_path) then
      return jsonb_build_object('ok', false, 'error', 'El soporte no se subió bien. Intenta de nuevo.');
    end if;
    v_doc := jsonb_build_object('path', p_doc_path, 'nombre', left(coalesce(nullif(btrim(p_doc_nombre), ''), 'soporte'), 120));
  end if;

  update public.vac_acuerdos
     set afil_estado = p_estado, afil_nota = v_nota, afil_por = v_yo, afil_en = now(), afil_en_nombre = not v_propia,
         afil_fecha = case when v_propia then null else coalesce(p_fecha, v_hoy) end, afil_doc = v_doc,
         estado = case when p_estado = 'APROBADO' then 'PENDIENTE' else 'BORRADOR' end,
         publicado_en = case when p_estado = 'APROBADO' then now() end,
         visto_en = null, actualizado_en = now()
   where id = p_id
  returning * into v_a;
  perform public._vaa_evento(p_id, case when p_estado = 'APROBADO' then 'AFILIADO_APROBADO' else 'AFILIADO_NEGADO' end,
    jsonb_strip_nulls(jsonb_build_object('motivo', case when p_estado = 'NEGADO' then v_nota end,
      'nota', case when p_estado = 'APROBADO' then v_nota end, 'en_nombre', not v_propia,
      'fecha', case when v_propia then null else v_a.afil_fecha end)), v_yo);
  if p_estado = 'APROBADO' then perform public._vaa_evento(p_id, 'PUBLICADO', null, v_yo); end if;
  return jsonb_build_object('ok', true, 'estado', v_a.estado);
end $$;
revoke all on function public.vac_acuerdo_afiliado_decidir(bigint, text, text, date, text, text) from public, anon;
grant execute on function public.vac_acuerdo_afiliado_decidir(bigint, text, text, date, text, text) to authenticated;

-- 7) Lo que ve el afiliado: los acuerdos de los conductores de SUS buses (sin la nota interna, la evidencia del
--    conductor ni correos). Los borradores no los ve, salvo los que él mismo no aprobó.
create or replace function public.vac_acuerdo_afiliado()
returns jsonb
language sql stable security definer set search_path to 'public'
as $$
  select case when not public.es_afiliado() then jsonb_build_object('ok', false)
    else jsonb_build_object('ok', true, 'filas', coalesce((
      select jsonb_agg(jsonb_build_object('id', a.id, 'nombre', a.nombre, 'cargo', a.cargo, 'codigo', a.codigo,
               'vehiculo', a.vehiculo, 'temporada', a.temporada, 'periodo', a.periodo, 'bloques', a.bloques,
               'estado', a.estado, 'afil_estado', a.afil_estado, 'afil_nota', a.afil_nota, 'afil_en', a.afil_en,
               'afil_en_nombre', a.afil_en_nombre, 'respuesta_en', a.respuesta_en) order by a.id desc)
        from (select * from public.vac_acuerdos x
               where x.req_afiliado and btrim(coalesce(x.vehiculo, '')) = any (public.mis_moviles_afiliado())
                 and (x.estado in ('POR_AFILIADO', 'PENDIENTE', 'ACEPTADO', 'NO_ACEPTADO')
                      or (x.estado = 'BORRADOR' and x.afil_estado = 'NEGADO'))
               order by x.id desc limit 300) a), '[]'::jsonb))
  end;
$$;
revoke all on function public.vac_acuerdo_afiliado() from public, anon;
grant execute on function public.vac_acuerdo_afiliado() to authenticated;

-- 8) Contadores: Gestión Humana ve cuántos esperan al afiliado y cuántos no aprobó; el afiliado, lo suyo ------
create or replace function public.vac_acuerdo_estado()
returns jsonb
language sql stable security definer set search_path to 'public'
as $$
  select case when not public.es_talento_humano() then jsonb_build_object('ok', false)
    else (select jsonb_build_object('ok', true,
      'borradores', count(*) filter (where a.estado = 'BORRADOR'),
      'por_afiliado', count(*) filter (where a.estado = 'POR_AFILIADO'),
      'afiliado_no', count(*) filter (where a.estado = 'BORRADOR' and a.afil_estado = 'NEGADO'),
      'pendientes', count(*) filter (where a.estado = 'PENDIENTE'),
      'no_aceptados', count(*) filter (where a.estado = 'NO_ACEPTADO'),
      'sin_solicitud', count(*) filter (where a.estado = 'ACEPTADO'
                                          and not exists (select 1 from public.vacaciones v where v.acuerdo_id = a.id
                                                             and v.estado not in ('ANULADO', 'NEGADO'))))
      from public.vac_acuerdos a)
  end;
$$;
revoke all on function public.vac_acuerdo_estado() from public, anon;
grant execute on function public.vac_acuerdo_estado() to authenticated;

-- vacaciones_estado (sql/169) + 'acuerdos_afiliado': los acuerdos que esperan al afiliado que está mirando.
create or replace function public.vacaciones_estado()
returns jsonb
language sql stable security definer set search_path to 'public'
as $$
  select case when not public.es_vac_ver() and not public.es_afiliado() then jsonb_build_object('ok', false)
    else jsonb_build_object(
      'ok', true,
      'es_gh', public.es_talento_humano(),
      'es_gerencia', public.es_permiso_gerencia(),
      'es_nomina', public.es_vac_nomina(),
      'es_afiliado', public.es_afiliado() and not public.es_vac_ver(),
      -- lo que le falta hacer a QUIEN está mirando, en el orden de las aprobaciones
      'mios', (select count(1) from public.vacaciones v
                where v.anulado_en is null and v.estado <> 'NEGADO'
                  and ((public.es_talento_humano() and v.gh_estado is null
                        and (v.area_estado = 'APROBADO' or v.area_tipo is null
                             or (v.area_tipo in ('JEFE', 'COORDINADOR') and v.area_estado is null)))
                    or (public.es_permiso_gerencia() and v.req_gerencia and v.ger_estado is null and v.gh_estado = 'APROBADO')
                    or (public.es_vac_nomina() and v.estado = 'APROBADO' and v.nom_en is null)
                    or (v.area_tipo = 'AFILIADO' and v.area_estado is null
                        and btrim(coalesce(v.vehiculo, '')) = any (public.mis_moviles_afiliado())
                        and public.es_afiliado()))),
      -- 227: acuerdos de vacaciones fraccionadas que esperan a este afiliado
      'acuerdos_afiliado', case when public.es_afiliado() then (select count(1) from public.vac_acuerdos a
                where a.estado = 'POR_AFILIADO' and a.req_afiliado
                  and btrim(coalesce(a.vehiculo, '')) = any (public.mis_moviles_afiliado())) else 0 end,
      'total', (select count(1) from public.vacaciones))
  end;
$$;

-- 9) Crear las solicitudes FO-GH-82: si el afiliado ya aprobó el acuerdo, la casilla del área nace aprobada ---
create or replace function public.vac_acuerdo_crear_solicitudes(p_id bigint, p_periodo text default null)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  v_a public.vac_acuerdos; b jsonb; v_r jsonb; v_rad int[] := '{}'; v_ids bigint[] := '{}';
  v_por text := lower(coalesce(auth.email(), '')); v_per text; v_n int;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Gestión Humana crea las solicitudes.');
  end if;
  select * into v_a from public.vac_acuerdos where id = p_id for update;
  if not found or v_a.estado <> 'ACEPTADO' then
    return jsonb_build_object('ok', false, 'error', 'Solo se crean las solicitudes de un acuerdo ACEPTADO por el conductor.');
  end if;
  if cardinality(public._vaa_solicitudes_vivas(p_id)) > 0 then
    return jsonb_build_object('ok', false, 'error', 'Las solicitudes de este acuerdo ya están creadas.');
  end if;
  v_per := coalesce(nullif(left(trim(coalesce(p_periodo, '')), 60), ''), v_a.periodo);
  if v_per is null then return jsonb_build_object('ok', false, 'error', 'Elige el período de vacaciones.'); end if;
  v_n := jsonb_array_length(v_a.bloques);
  begin
    for b in select x from jsonb_array_elements(v_a.bloques) x order by (x ->> 'n')::int loop
      v_r := public._vac_crear(v_a.cedula, v_per, (b ->> 'inicio')::date, (b ->> 'dias')::int, 0, null, 'EMPRESA',
               v_a.sabado_habil, null,
               'Acuerdo de vacaciones fraccionadas # ' || v_a.id || ' · bloque ' || (b ->> 'n') || ' de ' || v_n
               || ' · aceptado por el conductor el ' || to_char(v_a.respuesta_en at time zone 'America/Bogota', 'DD/MM/YYYY HH24:MI'),
               'APP', v_por);
      if not coalesce((v_r ->> 'ok')::boolean, false) then
        raise exception 'Bloque %: %', b ->> 'n', coalesce(v_r ->> 'error', 'no se pudo crear');
      end if;
      update public.vacaciones set acuerdo_id = v_a.id, acuerdo_bloque = (b ->> 'n')::int where id = (v_r ->> 'id')::bigint;
      v_rad := array_append(v_rad, (v_r ->> 'radicado')::int);
      v_ids := array_append(v_ids, (v_r ->> 'id')::bigint);
    end loop;
  exception when others then
    return jsonb_build_object('ok', false, 'error', 'No se creó ninguna solicitud. ' || sqlerrm);
  end;
  -- "Menos de 8 días" y "período repetido" son lo esperado en un acuerdo fraccionado firmado: no se marcan,
  -- salvo que el período ya tuviera otra solicitud que NO salió de este acuerdo.
  update public.vacaciones v
     set alertas = array_remove(case when exists (select 1 from public.vacaciones o
                                                   where o.cedula = v.cedula and o.periodo = v.periodo
                                                     and o.estado not in ('ANULADO', 'NEGADO')
                                                     and o.acuerdo_id is distinct from v_a.id)
                                     then v.alertas else array_remove(v.alertas, 'PERIODO_REPETIDO') end, 'MENOS_8')
   where v.id = any (v_ids);
  -- 227: el afiliado ya aprobó estas fechas en el acuerdo: no se le pide otra vez en cada solicitud.
  if v_a.req_afiliado and v_a.afil_estado = 'APROBADO' then
    update public.vacaciones v
       set area_estado = 'APROBADO', area_por = v_a.afil_por, area_en = v_a.afil_en, area_en_nombre = v_a.afil_en_nombre,
           area_fecha = v_a.afil_fecha, area_doc = v_a.afil_doc,
           area_nota = concat_ws(' · ', 'Aprobó las fechas en el acuerdo de vacaciones fraccionadas # ' || v_a.id
                                         || ', antes de que lo firmara el conductor', v_a.afil_nota)
     where v.id = any (v_ids) and v.area_tipo = 'AFILIADO' and v.area_estado is null;
    insert into public.aprobaciones_log (modulo, registro_id, instancia, estado, nota, por)
    select 'VACACIONES', v.id, 'AFILIADO', 'APROBADO', 'Aprobado en el acuerdo de vacaciones fraccionadas # ' || v_a.id, v_por
      from public.vacaciones v where v.id = any (v_ids) and v.area_tipo = 'AFILIADO' and v.area_estado = 'APROBADO';
  end if;
  update public.vac_acuerdos set periodo = v_per, actualizado_en = now() where id = p_id;
  perform public._vaa_evento(p_id, 'SOLICITUDES', jsonb_build_object('radicados', to_jsonb(v_rad), 'periodo', v_per), v_por);
  return jsonb_build_object('ok', true, 'radicados', to_jsonb(v_rad));
end $$;
revoke all on function public.vac_acuerdo_crear_solicitudes(bigint, text) from public, anon;
grant execute on function public.vac_acuerdo_crear_solicitudes(bigint, text) to authenticated;
