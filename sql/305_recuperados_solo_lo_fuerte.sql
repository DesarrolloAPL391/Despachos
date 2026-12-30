-- 305: de los días que trae tarde la recuperación (sql/304), al monitor solo van los viajes con un caso fuerte.
-- Pedido del usuario 29/12/2026 («dale»): la recuperación del 01/12 al 28/12 sumaba ~8.000 viajes por revisar al atraso de los
-- monitores (el 28/12 pasó de 355 a 639). De los días recuperados solo van al monitor los que, según el GPS del vigilante,
-- no hicieron la ruta, se saltaron una parte, se devolvieron o no llegaron al final (o un tramo o un sitio saltado); los demás
-- quedan registrados como «se revisó solo» con el porqué. Lo que ya estaba por revisar antes de la recuperación no se toca.
-- Cómo:
--   1) despachos_sonar_recuperados: los viajes que trajo la recuperación de un día viejo (los que quedan sin clasificar al
--      terminar el día: en los días viejos todo lo demás ya está clasificado). El 28/12 no cuenta: era «ayer», un día normal.
--   2) vigilante_cobertura (sql/226) solo compara con el GPS los viajes de hoy y ayer: los recuperados se le ponen en su
--      cola vig_rehacer, que toma después de los de hoy.
--   3) revision_viajes_auto: un recuperado que iría al monitor va solo si es fuerte; si el vigilante todavía no lo ha
--      comparado queda sin clasificar; si no, «se revisó solo». Mira también los casos del vigilante (el INCOMPLETO se crea
--      cuando el GPS muestra que no hizo la ruta), que no se borran a los 30 días como la comparación.
--   4) sync_despachos_sonar_recuperar: además de traer días, da la clasificación final al día cuyos recuperados ya pasaron
--      por el vigilante (sonar_recuperar_dias.final_en).
-- DESHACER: sync_despachos_sonar_recuperar y revision_viajes_auto como en sql/304; drop de despachos_sonar_recuperados y de
--   las columnas final_en y clasificado_final; delete de vig_rehacer de esos viajes.

create table if not exists public.despachos_sonar_recuperados (
  itl_id bigint primary key,
  fecha  date not null,
  en     timestamptz not null default now()
);
create index if not exists despachos_sonar_recuperados_fecha on public.despachos_sonar_recuperados (fecha);
alter table public.despachos_sonar_recuperados enable row level security;
revoke all on public.despachos_sonar_recuperados from anon, authenticated;

alter table public.sonar_recuperar_dias add column if not exists final_en timestamptz;
alter table public.sonar_recuperar_dias add column if not exists clasificado_final jsonb;
-- el 28/12 ya quedó con su clasificación (día normal)
update public.sonar_recuperar_dias set final_en = terminado_en, clasificado_final = clasificado
 where terminado_en is not null and final_en is null;

CREATE OR REPLACE FUNCTION public.revision_viajes_auto(p_desde date DEFAULT NULL::date, p_hasta date DEFAULT NULL::date)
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
  n_auto int := 0; n_pend int := 0; n_caso int := 0; n_curso int := 0; n_manual int := 0; n_rec int := 0;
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

  -- sql/305: los viajes que trajo TARDE la recuperación de días viejos (despachos_sonar_recuperados). Al monitor solo va lo
  -- fuerte: que el GPS del vigilante muestre que no hizo la ruta, se saltó parte, se devolvió o no llegó al final (o un tramo
  -- o un sitio saltado). Mientras el vigilante no lo haya comparado con el GPS (sigue en vig_rehacer) queda sin clasificar;
  -- lo demás queda registrado como «se revisó solo», con el porqué.
  update _rv v
     set nueva = case when g.fuerte then 'PENDIENTE' when g.espera then null else 'AUTO' end,
         auto_txt = case when g.fuerte or g.espera then v.auto_txt else
           'Traído tarde de SONAR (día recuperado): '
           || coalesce((select string_agg(case p when 'INCOMPLETO' then 'incompleto en SONAR' when 'CANCELADO' then 'cancelado en SONAR'
                                                 when 'SIN_CERRAR' then 'SONAR no lo cerró'
                                                 when 'VIGILANTE' then 'novedad del vigilante que no es de recorrido'
                                                 else lower(p) end, ', ') from unnest(v.por) p), 'sin novedad')
           || '; ' || case g.causa when 'HIZO_TODO' then 'el GPS del vigilante muestra que hizo toda la ruta'
                                   when 'SIN_GPS' then 'el GPS casi no reportó'
                                   else 'no se pudo comparar con el GPS' end
           || '. De los días recuperados solo van al monitor los que no hicieron la ruta o se saltaron una parte.' end
    from (select r.itl_id,
                 coalesce((c.resumen ->> 'causa') in ('NO_HIZO', 'SE_SALTO', 'SE_DEVOLVIO', 'NO_LLEGO'), false)
                   or exists (select 1 from _rv_k k join public.vigilancia_casos vc on vc.id = k.caso
                               where k.itl_id = r.itl_id and k.ruido is null
                                 and vc.tipo in ('TRAMO_NO_RECORRIDO', 'SITIO_SALTADO', 'INCOMPLETO')) as fuerte,
                 exists (select 1 from public.vig_rehacer q where q.regid = r.itl_id and q.en > now() - interval '2 days') as espera,
                 c.resumen ->> 'causa' as causa
            from public.despachos_sonar_recuperados r
            left join public.vig_viajes_cob c on c.regid = r.itl_id
           where r.fecha between v_desde and v_hasta) g
   where g.itl_id = v.itl_id and v.nueva = 'PENDIENTE';
  get diagnostics n_rec = row_count;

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
                            'por_caso', n_caso, 'en_curso', n_curso, 'manual', n_manual,
                            'recuperados', n_rec);
end $function$;

create or replace function public.sync_despachos_sonar_recuperar()
returns jsonb language plpgsql security definer set search_path to 'public', 'extensions'
as $$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_f date; v_g date; r jsonb; c jsonb; cf jsonb; n_rec int := 0; n_cola int := 0;
begin
  if auth.uid() is not null and not public.es_admin() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración.');
  end if;
  -- sql/305: 1) el día ya traído cuyos viajes recuperados ya comparó el vigilante con el GPS: su clasificación final
  select d.fecha into v_g from public.sonar_recuperar_dias d
   where d.terminado_en is not null and d.final_en is null
     and not exists (select 1 from public.despachos_sonar_recuperados x join public.vig_rehacer q on q.regid = x.itl_id
                      where x.fecha = d.fecha and q.en > now() - interval '2 days')
   order by d.fecha desc limit 1;
  if v_g is not null then
    cf := public.revision_viajes_auto(v_g, v_g);
    update public.sonar_recuperar_dias set final_en = now(), clasificado_final = cf where fecha = v_g;
  end if;

  -- 2) el día más reciente que falta traer (es el que más le sirve al monitor)
  select fecha into v_f from public.sonar_recuperar_dias where terminado_en is null order by fecha desc limit 1;
  if v_f is null then
    return jsonb_build_object('ok', true, 'nada', v_g is null, 'final', v_g, 'clasificado_final', cf);
  end if;
  r := public.sync_despachos_sonar_core(v_f, 40);
  if coalesce((r ->> 'pendientes')::int, 1) = 0 then
    if v_f < v_hoy - 1 then
      -- lo que trajo la recuperación: en un día viejo es lo único sin clasificar
      insert into public.despachos_sonar_recuperados (itl_id, fecha)
      select s.itl_id, s.fecha from public.despachos_sonar s where s.fecha = v_f and s.revision is null
      on conflict (itl_id) do nothing;
      get diagnostics n_rec = row_count;
      -- al vigilante, para que lo compare con el GPS (los mismos filtros de vigilante_cobertura), solo los que podrían ir
      -- al monitor: incompletos en SONAR o con alguna novedad del vigilante que no sea ruido (el completo sin novedad se
      -- revisa solo de todas formas)
      insert into public.vig_rehacer (regid)
      select s.itl_id from public.despachos_sonar_recuperados x join public.despachos_sonar s on s.itl_id = x.itl_id
       where x.fecha = v_f and s.lclose and not coalesce(s.lrunning, false) and not coalesce(s.lcanceledbyuser, false)
         and s.mid is not null and s.hora_inicio is not null
         and public._vig_kmz(s.ruta) in (select distinct kmz from public.vig_cuadras)
         and not exists (select 1 from public.vig_viajes_cob cv where cv.regid = s.itl_id and cv.resumen is not null)
         and (s.estado is distinct from 'Completo'
              or exists (select 1 from public.vigilancia_casos vc where vc.regid = s.itl_id and vc.estado in ('ABIERTO', 'CERRADO')
                           and public._vig_tipo_publicado(vc.tipo) and public._vig_ruido(vc) is null))
      on conflict (regid) do nothing;
      get diagnostics n_cola = row_count;
    end if;
    -- se clasifica ya; lo que espera al vigilante queda sin clasificar hasta la clasificación final
    c := public.revision_viajes_auto(v_f, v_f);
    update public.sonar_recuperar_dias
       set terminado_en = now(), clasificado = c,
           final_en = case when n_cola = 0 then now() end, clasificado_final = case when n_cola = 0 then c end
     where fecha = v_f;
  end if;
  return r || jsonb_build_object('clasificado', c, 'recuperados', n_rec, 'al_vigilante', n_cola, 'final', v_g, 'clasificado_final', cf);
end $$;
revoke all on function public.sync_despachos_sonar_recuperar() from public, anon, authenticated;
