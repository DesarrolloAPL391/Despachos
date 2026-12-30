-- 304: arreglos de la auditoría de los monitores (pedido del usuario 29/12/2026: «haz los arreglos»).
-- Lo encontrado al revisar la auditoría de control (29/12):
--   A) El barrido de cada noche (sync-sonar-nocturno) fallaba TODAS las noches desde el 28/10: pedía a SONAR los 338 buses en
--      una sola corrida, pasaba de los 120 s del cron y se deshacía entero. Sin él no entran a la revisión los viajes que se
--      despachan directo en SONAR: 287, 313, Circular Sur y 136ii (~450-500 viajes por día).
--   B) La regla de «probable ruido» (_vig_ruido) tomaba los tramos no recorridos y los sitios saltados (sql/217-219) como
--      'CORTO' (duran 0 min), así que esos viajes se cerraban solos. La app (vigRuido) ya los tenía como «por revisar».
--   C) Los nombres que pone SONAR no casan con la lista de rutas del monitor: '287 AB-26', '313 Terminal Sur-Norte…',
--      '190/191/192 Madrugada', 'Santafé Directo' (379 viajes por revisar que ningún monitor veía) y 'Circular Sur' (= la 302,
--      que no estaba asignada a nadie).
--   D) El líder de control (sql/303) audita a los monitores: ve las revisiones que contradicen al GPS del vigilante («Falla de
--      GPS», u «Otro» como falsa alarma, cuando el GPS sí funcionó y mostró que se saltó un tramo, se devolvió, no llegó o no
--      hizo la ruta), las da por buenas o las corrige; la corrección queda con lo que había respondido el monitor.
-- DESHACER: A) cron.alter_job del 'sync-sonar-nocturno' a '10 6 * * *', cron.unschedule('sync-sonar-recuperar'), drop de
--   sync_despachos_sonar_recuperar y sonar_recuperar_dias (la función nocturna con 500 vuelve a fallar). B) _vig_ruido sin las
--   dos ramas nuevas. C) las dos políticas de despachos_sonar con la expresión de antes (en el comentario de abajo),
--   _rev_puede, revision_viajes_dia, revision_por_viajes y _vig_puede de antes; quitar ',302' de auditores.rutas.
--   D) revisar_viaje sin v_corrige ni el insert en revision_lider; drop de revision_contra_gps, revision_lider_bien y
--   revision_lider.

-- A) El barrido de cada noche, por tandas ------------------------------------------------------------------------------
create or replace function public.sync_despachos_sonar_nocturno()
returns jsonb language plpgsql security definer set search_path to 'public', 'extensions'
as $$
declare
  v_ayer date := (now() at time zone 'America/Bogota')::date - 1;
begin
  -- sql/304: de a 40 buses por corrida (~16 s). Cada tanda queda guardada aunque la siguiente falle; el cron corre cada
  -- 3 min de 1:00 a 3:57 a. m. y, cuando ya no falta ningún bus, solo cuenta (no llama a SONAR).
  return public.sync_despachos_sonar_core(v_ayer, 40);
end $$;
revoke all on function public.sync_despachos_sonar_nocturno() from public, anon, authenticated;
select cron.alter_job((select jobid from cron.job where jobname = 'sync-sonar-nocturno'), schedule := '*/3 6-8 * * *');

-- Días que hay que volver a traer de SONAR (los que el barrido no trajo). Se llenan a mano con las fechas que pida el usuario.
create table if not exists public.sonar_recuperar_dias (
  fecha        date primary key,
  pedido_en    timestamptz not null default now(),
  terminado_en timestamptz,
  clasificado  jsonb
);
alter table public.sonar_recuperar_dias enable row level security;
revoke all on public.sonar_recuperar_dias from anon, authenticated;

create or replace function public.sync_despachos_sonar_recuperar()
returns jsonb language plpgsql security definer set search_path to 'public', 'extensions'
as $$
declare
  v_f date; r jsonb; c jsonb;
begin
  if auth.uid() is not null and not public.es_admin() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración.');
  end if;
  -- el día más reciente primero: es el que más le sirve al monitor
  select fecha into v_f from public.sonar_recuperar_dias where terminado_en is null order by fecha desc limit 1;
  if v_f is null then return jsonb_build_object('ok', true, 'nada', true); end if;
  r := public.sync_despachos_sonar_core(v_f, 40);
  if coalesce((r ->> 'pendientes')::int, 1) = 0 then
    -- el día ya está completo: se clasifica (se revisa solo / por revisar) con las reglas de hoy
    c := public.revision_viajes_auto(v_f, v_f);
    update public.sonar_recuperar_dias set terminado_en = now(), clasificado = c where fecha = v_f;
  end if;
  return r || jsonb_build_object('clasificado', c);
end $$;
revoke all on function public.sync_despachos_sonar_recuperar() from public, anon, authenticated;
-- de 9:00 p. m. a 12:58 a. m. (hora Colombia), cada 2 min: ~13 días por noche
select cron.schedule('sync-sonar-recuperar', '*/2 2-5 * * *', 'select public.sync_despachos_sonar_recuperar();');

-- B) Probable ruido: los casos «al terminar» no son ruido por duración ---------------------------------------------------
create or replace function public._vig_ruido(c vigilancia_casos)
 returns text
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select case
    when c.tipo = 'FUERA_RUTA' then
      case when c.punto_desde is null then 'SIN_PUNTO' when c.punto_desde = 0 then 'SALIDA' when k.fin then 'TERMINO' end
    when c.tipo = 'APAGADO' then
      case when c.punto_desde is not null and (
             select count(distinct x.movil) >= 4 and count(distinct x.fecha) >= 3
               from public.vigilancia_casos x
              where x.tipo = 'APAGADO' and x.ruta = c.ruta and x.punto_desde = c.punto_desde
                and x.fecha between c.fecha - 6 and c.fecha and x.estado in ('ABIERTO', 'CERRADO')) then 'ESPERA' end
    -- sql/304: los casos que se miran al terminar el viaje (sql/217-219) duran 0 min y caían en 'CORTO'. Como en la app
    -- (vigRuido): el tramo que casi todos hacen, el sitio saltado y el incompleto son para revisar; el tramo que varios
    -- buses tampoco hacen (40-70 %) puede ser el trazo y queda como ruido.
    when c.tipo = 'TRAMO_NO_RECORRIDO' then case when c.causa = 'VARIOS_LO_SALTAN' then 'VARIOS' end
    when c.tipo in ('SITIO_SALTADO', 'INCOMPLETO', 'SIN_DESPACHO') then null
    else
      case when c.causa = 'ADELANTE_SIN_GPS' then 'SIN_GPS'
           when k.sale is not null and k.sale_rel is not null and k.sale - k.sale_rel < 5 then 'JUNTOS'
           when coalesce(k.minutos, 0) < 10 then 'CORTO'
           when k.fin then 'FINAL' end
  end
  from (select coalesce(c.par_total, 0) <> 0 and c.punto_desde is not null and c.punto_desde >= c.par_total - 3 as fin,
               (extract(hour from c.inicio_viaje at time zone 'America/Bogota') * 60
                 + extract(minute from c.inicio_viaje at time zone 'America/Bogota'))::int as sale,
               (extract(hour from c.inicio_rel at time zone 'America/Bogota') * 60
                 + extract(minute from c.inicio_rel at time zone 'America/Bogota'))::int as sale_rel,
               round(extract(epoch from coalesce(c.hasta, c.visto_en) - c.desde) / 60) as minutos) k;
$function$;

create or replace function public.revision_viajes_auto(p_desde date DEFAULT NULL::date, p_hasta date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
 SET statement_timeout TO '60s'
AS $function$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_ahora timestamp := (now() at time zone 'America/Bogota');
  v_desde date := coalesce(p_desde, (now() at time zone 'America/Bogota')::date - 1);
  v_hasta date := coalesce(p_hasta, (now() at time zone 'America/Bogota')::date);
  n_auto int := 0; n_pend int := 0; n_caso int := 0; n_curso int := 0; n_manual int := 0;
begin
  if auth.uid() is not null and not public.es_admin() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración.');
  end if;
  if v_hasta < v_desde or v_hasta - v_desde > 31 then
    return jsonb_build_object('ok', false, 'error', 'Rango de fechas no válido (máximo 31 días).');
  end if;
  perform set_config('app.revision', 'si', true);

  -- casos del vigilante de los viajes por revisar, con su "probable ruido"
  create temp table if not exists _rv_k (itl_id bigint, caso bigint, ruido text, decision text, auditado_por text,
                                         auditado_en timestamptz, nota text) on commit drop;
  truncate _rv_k;
  insert into _rv_k
  select t.itl_id, c.id, public._vig_ruido(c), c.decision, c.auditado_por, c.auditado_en, c.nota
    from public.despachos_sonar t
    join public.vigilancia_casos c on c.regid = t.itl_id and c.estado in ('ABIERTO', 'CERRADO') and public._vig_tipo_publicado(c.tipo)
   where t.fecha between v_desde and v_hasta and t.revision is distinct from 'REVISADO'
  union
  select t.itl_id, c.id, public._vig_ruido(c), c.decision, c.auditado_por, c.auditado_en, c.nota
    from public.despachos_sonar t
    join public.vigilancia_casos c on c.regid_rel = t.itl_id and c.estado in ('ABIERTO', 'CERRADO')
                                  and c.tipo = 'ADELANTAMIENTO' and c.causa like 'ADELANTE%'
   where t.fecha between v_desde and v_hasta and t.revision is distinct from 'REVISADO';

  create temp table if not exists _rv (itl_id bigint primary key, nueva text, por text[], auto_txt text, caso_dec text,
                                       caso_por text, caso_en timestamptz, caso_nota text) on commit drop;
  truncate _rv;
  insert into _rv
  select x.itl_id,
         case when x.manual then 'MANUAL'
              when x.estado = 'Completo' and cardinality(x.por) = 0 then 'AUTO'
              when x.estado = 'Completo' and x.por = array['VIGILANTE'] and x.sin_decidir = 0 then 'CASO'
              when cardinality(x.por) > 0 then 'PENDIENTE'
         end,
         x.por,
         case when x.ruidos is null then 'Completo en SONAR y sin novedad del vigilante.'
              else 'Completo en SONAR; lo que vio el vigilante es probable ruido ('
                   || (select string_agg(case q
                         when 'SIN_PUNTO' then 'el bus no iba haciendo la ruta'
                         when 'SALIDA' then 'en la salida, antes de arrancar'
                         when 'TERMINO' then 'ya había terminado el recorrido'
                         when 'ESPERA' then 'sitio de espera de muchos buses'
                         when 'JUNTOS' then 'salieron casi juntos'
                         when 'CORTO' then 'duró menos de 10 min'
                         when 'VARIOS' then 'tramo que varios buses tampoco hacen'
                         when 'FINAL' then 'llegando al final'
                         when 'SIN_GPS' then 'el de adelante no tenía GPS'
                         else lower(q) end, '; ' order by q)
                       from unnest(string_to_array(x.ruidos, ',')) q) || ').' end,
         (select k.decision from _rv_k k where k.itl_id = x.itl_id and k.ruido is null and k.decision is not null
           order by case k.decision when 'CONFIRMADO' then 1 when 'JUSTIFICADO' then 2 else 3 end limit 1),
         (select k.auditado_por from _rv_k k where k.itl_id = x.itl_id and k.ruido is null and k.decision is not null
           order by k.auditado_en desc nulls last limit 1),
         (select max(k.auditado_en) from _rv_k k where k.itl_id = x.itl_id and k.ruido is null and k.decision is not null),
         (select string_agg(k.nota, ' · ' order by k.auditado_en) from _rv_k k
           where k.itl_id = x.itl_id and k.ruido is null and k.decision is not null and coalesce(k.nota, '') <> '')
    from (
      select t.itl_id, t.estado,
             (t.revision is null and t.auditado) as manual,     -- auditado a mano antes de sql/206: se respeta
             array_remove(array[
               case when t.estado = 'Incompleto' then 'INCOMPLETO' end,
               case when t.estado = 'Cancelado' then 'CANCELADO' end,
               case when t.estado = 'En progreso'
                     and (t.fecha < v_hoy or t.fecha + coalesce(t.hora_inicio, time '00:00') < v_ahora - interval '4 hours')
                    then 'SIN_CERRAR' end,
               case when exists (select 1 from _rv_k k where k.itl_id = t.itl_id and k.ruido is null) then 'VIGILANTE' end
             ], null) as por,
             (select count(*) from _rv_k k where k.itl_id = t.itl_id and k.ruido is null and k.decision is null) as sin_decidir,
             (select string_agg(distinct k.ruido, ',') from _rv_k k where k.itl_id = t.itl_id and k.ruido is not null) as ruidos
        from public.despachos_sonar t
       where t.fecha between v_desde and v_hasta and t.revision is distinct from 'REVISADO') x;

  -- a) auditado a mano antes de sql/206
  update public.despachos_sonar d set revision = 'REVISADO', revision_por = coalesce(d.revision_por, '{}')
    from _rv v where v.itl_id = d.itl_id and v.nueva = 'MANUAL' and d.revision is null and d.auditado;
  get diagnostics n_manual = row_count;

  -- b) completo y sin novedad (o solo ruido del vigilante): se revisa solo
  update public.despachos_sonar d
     set revision = 'AUTO', revision_por = '{}', motivo = null, decision = null, revision_auto = v.auto_txt,
         auditado = true, auditor_email = 'revisión automática',
         auditado_en = case when d.revision = 'AUTO' then d.auditado_en else now() end
    from _rv v
   where v.itl_id = d.itl_id and v.nueva = 'AUTO' and d.revision is distinct from 'REVISADO'
     and (d.revision is distinct from 'AUTO' or d.revision_auto is distinct from v.auto_txt);
  get diagnostics n_auto = row_count;

  -- c) completo cuya única novedad son casos del vigilante YA respondidos (en la fila, en el vigilante o desde otro viaje)
  update public.despachos_sonar d
     set revision = 'REVISADO', revision_por = v.por, revision_auto = null, motivo = 'CASO_VIGILANTE', decision = v.caso_dec,
         observacion = coalesce(nullif(btrim(d.observacion), ''), v.caso_nota),
         auditado = true, auditor_email = coalesce(nullif(v.caso_por, ''), 'caso del vigilante'), auditado_en = coalesce(v.caso_en, now())
    from _rv v
   where v.itl_id = d.itl_id and v.nueva = 'CASO' and d.revision is distinct from 'REVISADO';
  get diagnostics n_caso = row_count;

  -- d) para el monitor
  update public.despachos_sonar d
     set revision = 'PENDIENTE', revision_por = v.por, revision_auto = null,
         auditado = false, auditor_email = null, auditado_en = null
    from _rv v
   where v.itl_id = d.itl_id and v.nueva = 'PENDIENTE' and d.revision is distinct from 'REVISADO'
     and (d.revision is distinct from 'PENDIENTE' or d.revision_por is distinct from v.por);
  get diagnostics n_pend = row_count;

  -- e) todavía en curso (o volvió a estarlo): sin revisión
  update public.despachos_sonar d
     set revision = null, revision_por = null, revision_auto = null, auditado = false, auditor_email = null, auditado_en = null
    from _rv v
   where v.itl_id = d.itl_id and v.nueva is null and d.revision in ('AUTO', 'PENDIENTE');
  get diagnostics n_curso = row_count;

  return jsonb_build_object('ok', true, 'desde', v_desde, 'hasta', v_hasta, 'auto', n_auto, 'pendientes', n_pend,
                            'por_caso', n_caso, 'en_curso', n_curso, 'manual', n_manual);
end $function$;

-- C) La ruta del viaje (como la escribe SONAR) contra las rutas del monitor ---------------------------------------------
-- Los nombres de SONAR que no empiezan por el número de la ruta. Los que sí ('287 AB-26', '190 Madrugada') casan solos por
-- la primera palabra.
create table if not exists public.ruta_alias_sonar (
  sonar text primary key,     -- en minúscula y sin espacios a los lados
  ruta  text not null,        -- el nombre en public.rutas
  nota  text
);
alter table public.ruta_alias_sonar enable row level security;
revoke all on public.ruta_alias_sonar from anon, authenticated;
insert into public.ruta_alias_sonar (sonar, ruta, nota) values
  ('circular sur', '302', 'KMZ 302 del vigilante'),
  ('santafé directo', 'SANTA FE DIRECTA', 'así sale en SONAR')
on conflict (sonar) do nothing;

-- Las rutas del monitor en minúscula + los nombres de SONAR de esas rutas
create or replace function public.rutas_auditor_nombres()
returns text[] language sql stable security definer set search_path to 'public'
as $$
  select coalesce(array_agg(distinct n), '{}') from (
    select lower(btrim(r.nombre)) as n from public.rutas r where r.id = any (public.rutas_auditor())
    union
    select a.sonar from public.ruta_alias_sonar a
      join public.rutas r on lower(btrim(r.nombre)) = lower(btrim(a.ruta))
     where r.id = any (public.rutas_auditor())) x;
$$;
revoke all on function public.rutas_auditor_nombres() from public, anon;
grant execute on function public.rutas_auditor_nombres() to authenticated;

-- ¿La ruta del viaje es de esa lista? Por el nombre entero o por la primera palabra ('287 AB-26' → 287).
create or replace function public._rev_ruta_ok(p_ruta text, p_nombres text[])
returns boolean language sql immutable
as $$
  select lower(btrim(coalesce(p_ruta, ''))) = any (p_nombres)
      or lower(split_part(btrim(coalesce(p_ruta, '')), ' ', 1)) = any (p_nombres);
$$;
revoke all on function public._rev_ruta_ok(text, text[]) from public, anon;
grant execute on function public._rev_ruta_ok(text, text[]) to authenticated;

create or replace function public._rev_puede(p_ruta text)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select (select public.es_admin())
      or ((select public.es_auditor()) and public._rev_ruta_ok(p_ruta, public.rutas_auditor_nombres()));
$function$;

create or replace function public.revision_viajes_dia(p_fecha date, p_grupo text DEFAULT 'PENDIENTE'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_grupo text := upper(coalesce(p_grupo, 'PENDIENTE'));
  v_admin boolean := (select public.es_admin());
  v_rutas text[];
  v_res jsonb; v_viajes jsonb;
begin
  if not (v_admin or (select public.es_auditor())) then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y monitores.');
  end if;
  -- las rutas del monitor una sola vez (la misma regla de _rev_puede)
  if not v_admin then
    v_rutas := public.rutas_auditor_nombres();   -- sql/304: con los nombres de SONAR que no son iguales
  end if;
  if p_fecha is null then return jsonb_build_object('ok', false, 'error', 'Elige la fecha.'); end if;
  if v_grupo not in ('PENDIENTE', 'REVISADO', 'AUTO', 'SIN', 'TODOS') then
    return jsonb_build_object('ok', false, 'error', 'Grupo no válido.');
  end if;

  select jsonb_build_object(
           'total', count(*),
           'auto', count(*) filter (where d.revision = 'AUTO'),
           'pendiente', count(*) filter (where d.revision = 'PENDIENTE'),
           'revisado', count(*) filter (where d.revision = 'REVISADO'),
           'sin', count(*) filter (where d.revision is null),
           'incompleto', count(*) filter (where d.revision = 'PENDIENTE' and 'INCOMPLETO' = any (d.revision_por)),
           'vigilante', count(*) filter (where d.revision = 'PENDIENTE' and 'VIGILANTE' = any (d.revision_por)),
           'sin_cerrar', count(*) filter (where d.revision = 'PENDIENTE' and 'SIN_CERRAR' = any (d.revision_por)),
           'cancelado', count(*) filter (where d.revision = 'PENDIENTE' and 'CANCELADO' = any (d.revision_por)),
           'confirmados', count(*) filter (where d.revision = 'REVISADO' and d.decision = 'CONFIRMADO'),
           'auto_ruido', count(*) filter (where d.revision = 'AUTO' and d.revision_auto like '%probable ruido%'))
    into v_res
    from public.despachos_sonar d
   where d.fecha = p_fecha and (v_admin or public._rev_ruta_ok(d.ruta, v_rutas));

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', d.itl_id::text, 'fecha', d.fecha, 'hora', left(d.hora_inicio::text, 5), 'ruta', d.ruta, 'movil', d.movil,
           'placa', d.placa, 'conductor', d.conductor, 'mid', d.mid, 'estado', d.estado,
           'revision', d.revision, 'por', coalesce(to_jsonb(d.revision_por), '[]'::jsonb), 'auto', d.revision_auto,
           'motivo', d.motivo, 'decision', d.decision, 'nota', d.observacion,
           'quien', case when d.revision = 'REVISADO' then d.auditor_email end,
           'cuando', case when d.revision = 'REVISADO' then to_char(d.auditado_en at time zone 'America/Bogota', 'DD/MM HH24:MI') end,
           'det', case when w.regid is not null then jsonb_build_object(
               'estado', w.estado,
               'inicio', to_char(w.inicio at time zone 'America/Bogota', 'HH24:MI'),
               'fin', to_char(w.fin at time zone 'America/Bogota', 'HH24:MI'),
               'seg', round(extract(epoch from w.fin - w.inicio)),
               'total', w.puntos_total, 'marcados', cardinality(coalesce(w.marcados, '{}')),
               'faltan', (select coalesce(jsonb_agg(jsonb_build_object('i', ip.point_index, 'n', ip.geofence_name) order by ip.point_index), '[]'::jsonb)
                            from public.itinerario_puntos ip
                           where ip.it_id = w.it_id and not (ip.point_index = any (coalesce(w.marcados, '{}')))),
               'ultimo', (select jsonb_build_object('i', ip.point_index, 'n', ip.geofence_name)
                            from public.itinerario_puntos ip
                           where ip.it_id = w.it_id and ip.point_index = (select max(m) from unnest(w.marcados) m)),
               'tarde', cardinality(coalesce(w.tarde, '{}')), 'antes', cardinality(coalesce(w.antes, '{}')),
               'atraso_fin', w.atraso_fin, 'atraso_max', w.atraso_max,
               'salio_ruta', w.salio_ruta, 'cancelo_usuario', w.cancelo_usuario,
               'revisado', to_char(w.revisado at time zone 'America/Bogota', 'HH24:MI')) end,
           'casos', (select coalesce(jsonb_agg(jsonb_build_object(
                 'id', c.id, 'fecha', c.fecha, 'tipo', c.tipo, 'estado', c.estado, 'ruta', c.ruta,
                 'movil', c.movil, 'movil_rel', c.movil_rel, 'regid', c.regid::text, 'regid_rel', c.regid_rel::text,
                 'rol', case when c.regid = d.itl_id then 'PROPIO' else 'ADELANTE' end,
                 'causa', c.causa,
                 'desde', to_char(c.desde at time zone 'America/Bogota', 'HH24:MI'),
                 'hasta', to_char(coalesce(c.hasta, c.visto_en) at time zone 'America/Bogota', 'HH24:MI'),
                 'minutos', round(extract(epoch from coalesce(c.hasta, c.visto_en) - c.desde) / 60),
                 'sale', to_char(c.inicio_viaje at time zone 'America/Bogota', 'HH24:MI'),
                 'sale_rel', to_char(c.inicio_rel at time zone 'America/Bogota', 'HH24:MI'),
                 'par_total', c.par_total, 'punto_desde', c.punto_desde, 'punto_hasta', c.punto_hasta, 'max_dist', c.max_dist,
                 'decision', c.decision, 'responsable', c.responsable, 'nota', c.nota, 'auditado_por', c.auditado_por,
                 'ruido', public._vig_ruido(c)) order by c.desde), '[]'::jsonb)
               from public._rev_casos(d.itl_id) c)
         ) order by d.hora_inicio, d.ruta, d.movil), '[]'::jsonb)
    into v_viajes
    from public.despachos_sonar d
    left join public.viajes_sonar_detalle w on w.regid = d.itl_id
   where d.fecha = p_fecha and (v_admin or public._rev_ruta_ok(d.ruta, v_rutas))
     and (v_grupo = 'TODOS' or (v_grupo = 'SIN' and d.revision is null) or d.revision = v_grupo);

  return jsonb_build_object('ok', true, 'fecha', p_fecha, 'grupo', v_grupo, 'resumen', v_res, 'viajes', v_viajes,
                            'motivos', public._rev_motivos(), 'admin', (select public.es_admin()));
end $function$;

create or replace function public.revision_por_viajes(p_regids text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ids bigint[];
  v_admin boolean := (select public.es_admin());
  v_rutas text[];
begin
  if not (v_admin or (select public.es_auditor())) then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y monitores.');
  end if;
  select array_agg(distinct x::bigint) into v_ids from unnest(coalesce(p_regids, '{}')) x where x ~ '^[0-9]{1,18}$';
  if v_ids is null then return jsonb_build_object('ok', true, 'viajes', '[]'::jsonb); end if;
  if cardinality(v_ids) > 2000 then return jsonb_build_object('ok', false, 'error', 'Demasiados viajes.'); end if;
  if not v_admin then
    v_rutas := public.rutas_auditor_nombres();   -- sql/304: con los nombres de SONAR que no son iguales
  end if;
  return jsonb_build_object('ok', true, 'viajes', (
    select coalesce(jsonb_agg(jsonb_build_object(
           'id', d.itl_id::text, 'fecha', d.fecha, 'hora', left(d.hora_inicio::text, 5), 'ruta', d.ruta, 'movil', d.movil,
           'placa', d.placa, 'conductor', d.conductor, 'mid', d.mid, 'estado', d.estado,
           'revision', d.revision, 'por', coalesce(to_jsonb(d.revision_por), '[]'::jsonb), 'auto', d.revision_auto,
           'motivo', d.motivo, 'decision', d.decision, 'nota', d.observacion,
           'quien', case when d.revision = 'REVISADO' then d.auditor_email end,
           'cuando', case when d.revision = 'REVISADO' then to_char(d.auditado_en at time zone 'America/Bogota', 'DD/MM HH24:MI') end,
           'det', case when w.regid is not null then jsonb_build_object(
               'estado', w.estado,
               'inicio', to_char(w.inicio at time zone 'America/Bogota', 'HH24:MI'),
               'fin', to_char(w.fin at time zone 'America/Bogota', 'HH24:MI'),
               'seg', round(extract(epoch from w.fin - w.inicio)),
               'total', w.puntos_total, 'marcados', cardinality(coalesce(w.marcados, '{}')),
               'faltan', (select coalesce(jsonb_agg(jsonb_build_object('i', ip.point_index, 'n', ip.geofence_name) order by ip.point_index), '[]'::jsonb)
                            from public.itinerario_puntos ip
                           where ip.it_id = w.it_id and not (ip.point_index = any (coalesce(w.marcados, '{}')))),
               'ultimo', (select jsonb_build_object('i', ip.point_index, 'n', ip.geofence_name)
                            from public.itinerario_puntos ip
                           where ip.it_id = w.it_id and ip.point_index = (select max(m) from unnest(w.marcados) m)),
               'tarde', cardinality(coalesce(w.tarde, '{}')), 'antes', cardinality(coalesce(w.antes, '{}')),
               'atraso_fin', w.atraso_fin, 'atraso_max', w.atraso_max,
               'salio_ruta', w.salio_ruta, 'cancelo_usuario', w.cancelo_usuario,
               'revisado', to_char(w.revisado at time zone 'America/Bogota', 'HH24:MI')) end,
           'casos', (select coalesce(jsonb_agg(jsonb_build_object(
                 'id', c.id, 'fecha', c.fecha, 'tipo', c.tipo, 'estado', c.estado, 'ruta', c.ruta,
                 'movil', c.movil, 'movil_rel', c.movil_rel, 'regid', c.regid::text, 'regid_rel', c.regid_rel::text,
                 'rol', case when c.regid = d.itl_id then 'PROPIO' else 'ADELANTE' end,
                 'causa', c.causa,
                 'desde', to_char(c.desde at time zone 'America/Bogota', 'HH24:MI'),
                 'hasta', to_char(coalesce(c.hasta, c.visto_en) at time zone 'America/Bogota', 'HH24:MI'),
                 'minutos', round(extract(epoch from coalesce(c.hasta, c.visto_en) - c.desde) / 60),
                 'sale', to_char(c.inicio_viaje at time zone 'America/Bogota', 'HH24:MI'),
                 'sale_rel', to_char(c.inicio_rel at time zone 'America/Bogota', 'HH24:MI'),
                 'par_total', c.par_total, 'punto_desde', c.punto_desde, 'punto_hasta', c.punto_hasta, 'max_dist', c.max_dist,
                 'decision', c.decision, 'responsable', c.responsable, 'nota', c.nota, 'auditado_por', c.auditado_por,
                 'ruido', public._vig_ruido(c)) order by c.desde), '[]'::jsonb)
               from public._rev_casos(d.itl_id) c)
         ) order by d.hora_inicio, d.ruta, d.movil), '[]'::jsonb)
      from public.despachos_sonar d
      left join public.viajes_sonar_detalle w on w.regid = d.itl_id
     where d.itl_id = any (v_ids) and (v_admin or public._rev_ruta_ok(d.ruta, v_rutas))));
end $function$;

create or replace function public._vig_puede(p_ruta text, p_ruta_mapa text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select (select public.es_admin())
      or ((select public.es_auditor())
          and (lower(btrim(coalesce(p_ruta, ''))) = any (public.mis_ruta_nombres())
               or lower(btrim(coalesce(p_ruta_mapa, ''))) = any (public.mis_ruta_nombres())
               -- sql/304: '287 AB-26' y '313 Terminal Sur-Norte…' (SONAR) son la 287 y la 313
               or lower(split_part(btrim(coalesce(p_ruta, '')), ' ', 1)) = any (public.mis_ruta_nombres())));
$function$;

-- Las políticas de despachos_sonar (antes: es_admin() OR (es_auditor() AND lower(trim(ruta)) IN (rutas del monitor))).
-- Se aplican aparte, con lock_timeout corto: la tabla está en uso.
-- @@POLITICAS
alter policy dsonar_select on public.despachos_sonar
  using ((select public.es_admin()) or ((select public.es_auditor()) and public._rev_ruta_ok(ruta, (select public.rutas_auditor_nombres()))));
alter policy dsonar_update on public.despachos_sonar
  using ((select public.es_admin()) or ((select public.es_auditor()) and public._rev_ruta_ok(ruta, (select public.rutas_auditor_nombres()))))
  with check ((select public.es_admin()) or ((select public.es_auditor()) and public._rev_ruta_ok(ruta, (select public.rutas_auditor_nombres()))));
-- @@FIN_POLITICAS

-- Circular Sur es la 302 (su KMZ): se le asigna a los monitores, que hoy tienen todas las rutas
update public.auditores a set rutas = a.rutas || ',302'
 where a.rutas is not null
   and not exists (select 1 from unnest(string_to_array(a.rutas, ',')) s where lower(btrim(s)) = '302');

-- D) El líder de control audita a los monitores ------------------------------------------------------------------------
create table if not exists public.revision_lider (
  itl_id     bigint primary key references public.despachos_sonar(itl_id) on delete cascade,
  resultado  text not null check (resultado in ('BIEN', 'CORREGIDO')),
  nota       text,
  antes      jsonb not null,      -- lo que había respondido el monitor (motivo, decision, observacion, auditor_email, auditado_en)
  por_email  text,
  por_nombre text,
  en         timestamptz not null default now()
);
alter table public.revision_lider enable row level security;
revoke all on public.revision_lider from anon, authenticated;
grant select on public.revision_lider to authenticated;
drop policy if exists revision_lider_ver on public.revision_lider;
create policy revision_lider_ver on public.revision_lider for select to authenticated
  using ((select public.es_admin()) or (select public.restr_es_lider_control()));

create or replace function public.revisar_viaje(p_itl_id bigint, p_motivo text, p_decision text, p_nota text, p_casos jsonb DEFAULT '[]'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  d public.despachos_sonar; c public.vigilancia_casos; e jsonb; r jsonb;
  v_motivo text := upper(btrim(coalesce(p_motivo, '')));
  v_dec text := upper(btrim(coalesce(p_decision, '')));
  v_nota text := btrim(coalesce(p_nota, ''));
  v_admin boolean := (select public.es_admin());
  -- sql/304: el líder de control (el que audita a los monitores) también corrige una revisión hecha
  v_corrige boolean := (select public.es_admin()) or (select public.restr_es_lider_control());
  v_n int := 0;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'No autenticado.'); end if;
  select * into d from public.despachos_sonar where itl_id = p_itl_id for update;
  if d.itl_id is null or not public._rev_puede(d.ruta) then
    return jsonb_build_object('ok', false, 'error', 'No se encontró el viaje.');
  end if;
  if d.revision is distinct from 'PENDIENTE' and not (v_corrige and d.revision = 'REVISADO') then
    return jsonb_build_object('ok', false, 'error', case
      when d.revision = 'REVISADO' then 'Este viaje ya lo revisó ' || coalesce(d.auditor_email, 'otra persona') || '.'
      when d.revision = 'AUTO' then 'Este viaje se revisó solo: terminó completo y sin novedad.'
      else 'Este viaje todavía está en curso: se revisa cuando SONAR lo cierre.' end);
  end if;
  if not (public._rev_motivos() ? v_motivo) then
    return jsonb_build_object('ok', false, 'error', 'Elige qué pasó.');
  end if;
  if v_dec not in ('CONFIRMADO', 'JUSTIFICADO', 'FALSA_ALARMA') then
    return jsonb_build_object('ok', false, 'error', 'Di si es falta del conductor, si se justifica o si no pasó.');
  end if;
  if char_length(v_nota) < 10 then
    return jsonb_build_object('ok', false, 'error', 'Escribe qué pasó (mínimo 10 letras).');
  end if;
  if jsonb_typeof(coalesce(p_casos, '[]'::jsonb)) <> 'array' then
    return jsonb_build_object('ok', false, 'error', 'Respuesta de los casos no válida.');
  end if;

  perform set_config('app.revision', 'si', true);
  begin
    for c in select * from public._rev_casos(d.itl_id) order by desde loop
      e := null;
      select x.value into e from jsonb_array_elements(coalesce(p_casos, '[]'::jsonb)) as x where (x.value ->> 'id') = c.id::text limit 1;
      -- un caso ya respondido solo lo cambia el admin; los que no son ruido hay que responderlos todos
      if c.decision is not null and not v_admin then continue; end if;
      if e is null then
        if c.decision is null and public._vig_ruido(c) is null then
          raise exception 'Falta responder el caso del vigilante de las %.', to_char(c.desde at time zone 'America/Bogota', 'HH24:MI')
            using errcode = 'P0001';
        end if;
        continue;
      end if;
      r := public.vigilancia_auditar(c.id, e ->> 'decision', e ->> 'responsable', null, v_nota);
      if not coalesce((r ->> 'ok')::boolean, false) then
        raise exception 'Caso del vigilante de las %: %', to_char(c.desde at time zone 'America/Bogota', 'HH24:MI'), r ->> 'error'
          using errcode = 'P0001';
      end if;
      v_n := v_n + 1;
    end loop;

    -- sql/304: corregir una revisión deja la huella en revision_lider, con lo que había respondido el monitor
    if d.revision = 'REVISADO' then
      insert into public.revision_lider as l (itl_id, resultado, nota, antes, por_email, por_nombre)
      values (d.itl_id, 'CORREGIDO', v_nota,
              jsonb_build_object('motivo', d.motivo, 'decision', d.decision, 'observacion', d.observacion,
                                 'auditor_email', d.auditor_email, 'auditado_en', d.auditado_en),
              lower(coalesce(auth.email(), '')), (select p.nombre from public.perfiles p where p.id = auth.uid()))
      on conflict (itl_id) do update set resultado = 'CORREGIDO', nota = excluded.nota, por_email = excluded.por_email,
        por_nombre = excluded.por_nombre, en = now();
    end if;

    update public.despachos_sonar
       set revision = 'REVISADO', motivo = v_motivo, decision = v_dec, observacion = v_nota, revision_auto = null,
           auditado = true, auditor_email = lower(coalesce(auth.email(), '')), auditado_en = now()
     where itl_id = d.itl_id;
  exception when sqlstate 'P0001' then
    return jsonb_build_object('ok', false, 'error', sqlerrm);
  end;
  return jsonb_build_object('ok', true, 'casos', v_n);
end $function$;

-- Las revisiones que contradicen al GPS del vigilante, y las que ya auditó el líder, de los viajes entre dos fechas
create or replace function public.revision_contra_gps(p_desde date, p_hasta date)
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $$
declare
  v_filas jsonb; v_mon jsonb;
begin
  if auth.uid() is null or not ((select public.es_admin()) or (select public.restr_es_lider_control())) then
    return jsonb_build_object('ok', false, 'error', 'Solo el líder de control o administración.');
  end if;
  if not public.es_sesion_vigente() then
    return jsonb_build_object('ok', false, 'error', 'Tu sesión ya no está vigente: vuelve a entrar.');
  end if;
  if p_desde is null or p_hasta is null or p_hasta < p_desde or p_hasta - p_desde > 62 then
    return jsonb_build_object('ok', false, 'error', 'Rango de fechas no válido (máximo 63 días).');
  end if;

  select coalesce(jsonb_agg(to_jsonb(x) order by x.fecha desc, x.hora desc), '[]'::jsonb) into v_filas
  from (
    select d.itl_id::text as id, d.fecha, left(d.hora_inicio::text, 5) as hora, d.ruta, d.movil, d.estado,
           coalesce(l.antes ->> 'motivo', d.motivo) as motivo,
           coalesce(l.antes ->> 'decision', d.decision) as decision,
           coalesce(l.antes ->> 'observacion', d.observacion) as nota,
           lower(coalesce(l.antes ->> 'auditor_email', d.auditor_email)) as monitor,
           coalesce((l.antes ->> 'auditado_en')::timestamptz, d.auditado_en) as revisado_en,
           v.resumen ->> 'causa' as gps_causa, v.resumen ->> 'corto' as gps_corto, v.resumen ->> 'texto' as gps_texto,
           l.resultado, l.nota as lider_nota, l.por_nombre as lider_por, l.en as lider_en,
           case when l.resultado = 'CORREGIDO' then d.motivo end as ahora_motivo,
           case when l.resultado = 'CORREGIDO' then d.decision end as ahora_decision
      from public.despachos_sonar d
      left join public.vig_viajes_cob v on v.regid = d.itl_id
      left join public.revision_lider l on l.itl_id = d.itl_id
     where d.fecha between p_desde and p_hasta
       and (l.itl_id is not null
            or (d.revision = 'REVISADO'
                and coalesce(d.auditor_email, '') not in ('', 'revisión automática', 'caso del vigilante')
                and v.resumen ->> 'causa' in ('SE_SALTO', 'SE_DEVOLVIO', 'NO_LLEGO', 'NO_HIZO')
                and (d.motivo = 'FALLA_GPS' or (d.motivo = 'OTRO' and d.decision = 'FALSA_ALARMA'))))
  ) x;

  -- lo que revisó cada monitor en esos días (para el % que contradice al GPS) y su nombre
  select coalesce(jsonb_agg(jsonb_build_object('monitor', m.monitor, 'revisados', m.n,
           'nombre', (select a.nombre from public.auditores a where lower(btrim(a.email)) = m.monitor limit 1)) order by m.n desc), '[]'::jsonb)
    into v_mon
  from (select lower(d.auditor_email) as monitor, count(*) as n
          from public.despachos_sonar d
         where d.fecha between p_desde and p_hasta and d.revision = 'REVISADO'
           and coalesce(d.auditor_email, '') not in ('', 'revisión automática', 'caso del vigilante')
         group by 1) m;

  return jsonb_build_object('ok', true, 'desde', p_desde, 'hasta', p_hasta, 'filas', v_filas, 'monitores', v_mon);
end $$;
revoke all on function public.revision_contra_gps(date, date) from public, anon;
grant execute on function public.revision_contra_gps(date, date) to authenticated;

-- «✅ Está bien»: el líder revisó la respuesta del monitor y la deja como está
create or replace function public.revision_lider_bien(p_itl_id bigint, p_nota text default null)
returns jsonb language plpgsql security definer set search_path to 'public'
as $$
declare
  d public.despachos_sonar;
begin
  if auth.uid() is null or not ((select public.es_admin()) or (select public.restr_es_lider_control())) then
    return jsonb_build_object('ok', false, 'error', 'Solo el líder de control o administración.');
  end if;
  if not public.es_sesion_vigente() then
    return jsonb_build_object('ok', false, 'error', 'Tu sesión ya no está vigente: vuelve a entrar.');
  end if;
  select * into d from public.despachos_sonar where itl_id = p_itl_id;
  if d.itl_id is null then return jsonb_build_object('ok', false, 'error', 'No se encontró el viaje.'); end if;
  if d.revision is distinct from 'REVISADO' then
    return jsonb_build_object('ok', false, 'error', 'Ese viaje no está revisado.');
  end if;
  insert into public.revision_lider as l (itl_id, resultado, nota, antes, por_email, por_nombre)
  values (d.itl_id, 'BIEN', nullif(btrim(coalesce(p_nota, '')), ''),
          jsonb_build_object('motivo', d.motivo, 'decision', d.decision, 'observacion', d.observacion,
                             'auditor_email', d.auditor_email, 'auditado_en', d.auditado_en),
          lower(coalesce(auth.email(), '')), (select p.nombre from public.perfiles p where p.id = auth.uid()))
  on conflict (itl_id) do update set resultado = 'BIEN', nota = excluded.nota, por_email = excluded.por_email,
    por_nombre = excluded.por_nombre, en = now();
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.revision_lider_bien(bigint, text) from public, anon;
grant execute on function public.revision_lider_bien(bigint, text) to authenticated;
