-- 226: arreglo del vigilante (sql/219). Desde el 30/11/2026 la explicación de cada viaje contaba como "sitios de la
-- ruta" geocercas de SONAR por donde casi nadie pasa (lógica de tres valores: regla NULL → v_obl NULL → no se
-- descartaba). Salían miles de "se saltó …" falsos (PARQUE DEL AJEDREZ 192/190/191, CONSUMO BALSOS 135, OFICINA APL
-- 130…) y casos 🏁 INCOMPLETO de más. Los casos 📍 SITIO_SALTADO y ✂️ TRAMO_NO_RECORRIDO NO estaban afectados.
-- 1) _vig_sitios_eval: solo sitios >= 70 % o manuales.
-- 2) vig_rehacer: cola de viajes a volver a revisar (desde el 28/11). vigilante_cobertura los toma después de los
--    nuevos; al rehacer uno, su caso 🏁 viejo sin auditar se reemplaza. Cron temporal vigilante-rehacer (cada minuto,
--    se borra solo cuando la cola queda vacía). Solo lee de SONAR (GET_TrackerEventsHistory).
set lock_timeout = '5s';

create table if not exists public.vig_rehacer (regid bigint primary key, en timestamptz not null default now());
alter table public.vig_rehacer enable row level security;
revoke all on public.vig_rehacer from public, anon, authenticated;

create or replace function public._vig_sitios_eval(p_kmz text, p_fecha date, p_inicio timestamptz, p_fin timestamptz)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare
  v_ent jsonb; v_pri timestamptz; v_ult timestamptz; s record; e jsonb; v_entro boolean; v_obl boolean; v_ruta boolean;
  sx float8; sy float8; v_m float8; v_seg float8; v_est text; v_t timestamptz; v_dir text; v_cu int; v_donde text;
  v_sit jsonb := '[]'::jsonb; v_proh jsonb := '[]'::jsonb; v_ab jsonb := '[]'::jsonb; v_n int := 0;
begin
  -- los ingresos a geocercas de este viaje (el primero de cada una)
  select coalesce(jsonb_agg(jsonb_build_array(q.nombre, q.minuto, round(q.lat::numeric, 6), round(q.lng::numeric, 6)) order by q.k), '[]'::jsonb)
    into v_ent
    from (select distinct on (z.nombre) z.nombre, z.k, z.minuto, z.lat, z.lng
            from (select upper(btrim(substr(p.ev, 11))) nombre, p.k,
                         round(extract(epoch from (p.t at time zone 'UTC') - p_inicio) / 60)::int minuto, p.lat, p.lng
                    from _vcp p where p.ev like 'Ingreso a %') z
           where z.nombre <> '' order by z.nombre, z.k) q;
  select min(p.t at time zone 'UTC'), max(p.t at time zone 'UTC') into v_pri, v_ult from _vcp p;
  -- por dónde anduvo sobre todo (para decir dónde estaba el que no anduvo por la ruta)
  select z.dd into v_donde
    from (select array_to_string((string_to_array(p.dir, ','))[1:2], ',') dd from _vcp p where coalesce(p.dir, '') <> '') z
   group by z.dd order by count(*) desc limit 1;

  for s in select * from public._vig_sitios_consenso(p_kmz, p_fecha) c order by c.minuto, c.nombre loop
    v_n := greatest(v_n, s.viajes);
    if s.regla in ('NO_CUENTA', 'PROHIBIDO') then continue; end if;
    -- 226: con regla null, (s.regla = 'OBLIGATORIO' and ...) da NULL, no false; el NULL pasaba el "if not v_ruta" y el
    --      viaje se comparaba también contra geocercas por donde casi nadie pasa (desde el 30/11: "se saltó PARQUE DEL
    --      AJEDREZ" con el 3 % de los buses entrando). Ahora solo cuentan los sitios de la ruta (>= 70 %) y los manuales.
    v_obl := coalesce(s.regla = 'OBLIGATORIO' and s.entran >= 3, false) or (s.regla is null and s.viajes >= 8 and s.pct >= 90);
    v_ruta := v_obl or (s.regla is null and s.viajes >= 8 and s.pct >= 70);
    if not coalesce(v_ruta, false) then continue; end if;
    v_entro := v_ent @> jsonb_build_array(jsonb_build_array(s.nombre));
    sx := s.lng * 110659; sy := s.lat * 110540;
    -- lo más cerca que pasó: un reporte, o la línea entre dos reportes seguidos a <= 400 m
    select sqrt(power(p.x - sx, 2) + power(p.y - sy, 2)), p.t at time zone 'UTC', p.dir into v_m, v_t, v_dir
      from _vcp p order by power(p.x - sx, 2) + power(p.y - sy, 2) limit 1;
    select min(public._vig_dseg(sx, sy, g.ax, g.ay, g.bx, g.by_)) into v_seg from _vcs g where g.d <= 400;
    v_m := least(v_m, coalesce(v_seg, v_m));
    if v_entro then
      v_est := 'OK'; v_m := 0;
      select p_inicio + make_interval(mins => (en->>1)::int) into v_t from jsonb_array_elements(v_ent) en where en->>0 = s.nombre limit 1;
    elsif v_m <= 100 then v_est := 'OK';
    elsif exists (select 1 from _vcs g where (g.d > 400 or g.dt >= 150) and public._vig_dseg(sx, sy, g.ax, g.ay, g.bx, g.by_) <= 300) then
      v_est := 'SIN_DATOS';                                  -- justo ahí el GPS brincó o calló: no se sabe
    elsif (p_inicio + make_interval(mins => s.minuto) > v_ult and p_fin - v_ult > interval '20 minutes')
       or (p_inicio + make_interval(mins => s.minuto) < v_pri and v_pri - p_inicio > interval '20 minutes') then
      v_est := 'SIN_DATOS';                                  -- el GPS dejó de reportar antes (o empezó después)
    else v_est := 'NO_PASO';
    end if;
    -- la cuadra del trazo más cercana (a <= 150 m), para saber si el sitio cae en un tramo sin pasar
    select q.cuadra into v_cu from public.vig_cuadras q
     where q.kmz = p_kmz and q.cx between floor(sx / 100)::int - 2 and floor(sx / 100)::int + 2
       and q.cy between floor(sy / 100)::int - 2 and floor(sy / 100)::int + 2
       and sqrt(power(q.x - sx, 2) + power(q.y - sy, 2)) <= 150
     order by power(q.x - sx, 2) + power(q.y - sy, 2) limit 1;
    v_sit := v_sit || jsonb_build_array(jsonb_build_object('n', s.nombre, 'pct', s.pct, 'viajes', s.viajes, 'min', s.minuto,
      'obl', v_obl, 'manual', s.regla is not null, 'estado', v_est, 'm', round(v_m),
      'lat', round(s.lat::numeric, 6), 'lng', round(s.lng::numeric, 6), 'cuadra', v_cu,
      'hora', to_char(v_t at time zone 'America/Bogota', 'HH24:MI'), 'dir', left(v_dir, 80)));
  end loop;

  -- geocercas que operaciones marcó como PROHIBIDAS, y las "ABANDONO …" de SONAR que la ruta no toca (solo se informan)
  for e in select * from jsonb_array_elements(v_ent) loop
    if exists (select 1 from public.vig_sitios_manual m where m.kmz = p_kmz and m.nombre = e->>0 and m.regla = 'PROHIBIDO') then
      v_proh := v_proh || jsonb_build_array(jsonb_build_object('n', e->>0, 'min', (e->>1)::int, 'lat', e->2, 'lng', e->3,
        'hora', to_char((p_inicio + make_interval(mins => (e->>1)::int)) at time zone 'America/Bogota', 'HH24:MI')));
    elsif e->>0 like 'ABANDONO%'
          and not exists (select 1 from public.vig_sitios_manual m where m.kmz = p_kmz and m.nombre = e->>0)
          and not exists (select 1 from jsonb_array_elements(v_sit) z where z->>'n' = e->>0) then
      v_ab := v_ab || jsonb_build_array(jsonb_build_object('n', e->>0, 'min', (e->>1)::int, 'lat', e->2, 'lng', e->3,
        'hora', to_char((p_inicio + make_interval(mins => (e->>1)::int)) at time zone 'America/Bogota', 'HH24:MI')));
    end if;
  end loop;
  return jsonb_build_object('comparados', v_n, 'entradas', v_ent, 'sitios', v_sit, 'prohibidos', v_proh, 'abandono', v_ab,
    'primer_rep', to_char(v_pri at time zone 'America/Bogota', 'HH24:MI'), 'ultimo_rep', to_char(v_ult at time zone 'America/Bogota', 'HH24:MI'),
    'donde', v_donde);
end $$;
revoke all on function public._vig_sitios_eval(text, date, timestamptz, timestamptz) from public, anon, authenticated;

create or replace function public.vigilante_cobertura(p_max int default 15, p_seg int default 70, p_regid bigint default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'extensions', 'vault' as $fn$
declare
  v_user text; v_pass text; v_url text; v_ns text; v_resp extensions.http_response; v_doc xml;
  v_t0 timestamptz := clock_timestamp(); v record; v_pts jsonb; r jsonb; t jsonb; k record;
  v_hechos int := 0; v_err int := 0; v_casos int := 0; v_otros int; v_causa text; v_idx int[];
  ev jsonb; res jsonb; v_inc boolean; v_tc int[]; v_salt jsonb; v_ult timestamptz; v_ruta_mapa text;
  v_finr timestamptz; v_fin timestamptz; v_absonar jsonb;
begin
  if not pg_try_advisory_xact_lock(724217) then return jsonb_build_object('ok', true, 'nota', 'otra corrida en curso'); end if;
  select decrypted_secret into v_user from vault.decrypted_secrets where name = 'SONAR_USER';
  select decrypted_secret into v_pass from vault.decrypted_secrets where name = 'SONAR_PASSWORD';
  select decrypted_secret into v_url  from vault.decrypted_secrets where name = 'SONAR_URL';
  select decrypted_secret into v_ns   from vault.decrypted_secrets where name = 'SONAR_NAMESPACE';
  v_ns := coalesce(v_ns, 'http://sonaravl.com/webservices/');
  if v_url is null then return jsonb_build_object('ok', false, 'error', 'Falta SONAR_URL'); end if;
  -- lo revisado se guarda 30 días (el consenso usa 14)
  delete from public.vig_viajes_cob where fecha < (now() at time zone 'America/Bogota')::date - 30;

  for v in
    with d as (
      select s.itl_id regid, s.fecha, btrim(s.movil) movil, s.mid, s.ruta, s.estado,
             ((s.fecha + s.hora_inicio) at time zone 'America/Bogota') inicio,
             (select min((x.fecha + x.hora_inicio) at time zone 'America/Bogota') from public.despachos_sonar x
               where x.mid = s.mid and x.fecha = s.fecha and x.hora_inicio > s.hora_inicio) siguiente
        from public.despachos_sonar s
       where (s.fecha >= (now() at time zone 'America/Bogota')::date - 1
              or s.itl_id in (select q.regid from public.vig_rehacer q))        -- 226: los que hay que volver a revisar
         and (p_regid is null or s.itl_id = p_regid)
         and s.lclose and not coalesce(s.lrunning, false) and not coalesce(s.lcanceledbyuser, false)
         and s.mid is not null and s.hora_inicio is not null
         and (exists (select 1 from public.vig_rehacer q where q.regid = s.itl_id)
              or not exists (select 1 from public.vig_viajes_cob c where c.regid = s.itl_id and (c.error is null or c.intentos >= 3))))
    select d.*, public._vig_kmz(d.ruta) kmz,
           least(coalesce(d.siguiente, d.inicio + interval '3 hours'), d.inicio + interval '3 hours') fin
      from d
     where public._vig_kmz(d.ruta) in (select distinct kmz from public.vig_cuadras)
       and least(coalesce(d.siguiente, d.inicio + interval '3 hours'), d.inicio + interval '3 hours') <= now()
     order by d.inicio desc
     limit p_max
  loop
    exit when clock_timestamp() - v_t0 > make_interval(secs => p_seg);
    begin
      perform set_config('http.timeout_msec', '9000', true);
      select * into v_resp from extensions.http(('POST', v_url,
        array[extensions.http_header('SOAPAction', '"' || rtrim(v_ns, '/') || '/ServiceSoap/GET_TrackerEventsHistory"')],
        'text/xml; charset=utf-8',
        '<?xml version="1.0" encoding="utf-8"?><soap:Envelope xmlns:soap="http://schemas.xmlsoap.org/soap/envelope/"><soap:Body><GET_TrackerEventsHistory xmlns="' || v_ns || '">'
        || '<User>' || public._xmlesc(v_user) || '</User><Password>' || public._xmlesc(v_pass) || '</Password><mId>' || public._xmlesc(v.mid) || '</mId><eventID></eventID>'
        || '<UTC_datetime_init>' || to_char((v.inicio - interval '2 minutes') at time zone 'UTC', 'YYYY-MM-DD HH24:MI:SS') || '</UTC_datetime_init>'
        || '<UTC_datetime_end>' || to_char((v.fin + interval '1 minute') at time zone 'UTC', 'YYYY-MM-DD HH24:MI:SS') || '</UTC_datetime_end>'
        || '</GET_TrackerEventsHistory></soap:Body></soap:Envelope>')::extensions.http_request);
      if v_resp.status <> 200 then raise exception 'SONAR HTTP %', v_resp.status; end if;
      v_doc := xmlparse(document v_resp.content);
      select coalesce(jsonb_agg(jsonb_build_array(g, lat, lon, vel, des, dir) order by g), '[]'::jsonb) into v_pts
        from xmltable(xmlnamespaces('http://sonaravl.com/webservices/' as n), '//n:TrackerEvent' passing v_doc
               columns lat float8 path 'n:Latitude', lon float8 path 'n:Longitude', g text path 'n:GpsGMT',
                       vel float8 path 'n:Speed', dir text path 'n:Address', des text path 'n:eventDescription') x
       where lat is not null and lon is not null;
      -- 219: el viaje termina donde SONAR dice "Fín de ruta" (el primero después de 10 min, + 3 min); sin ese evento,
      -- en la salida del siguiente viaje del bus (o 3 h). Así no cuenta lo de después (ir al patio, otra vuelta).
      -- Estudio del 27/11: en 139 de 145 completos ese evento cae a <= 2 min del cierre de SONAR. Y un incompleto que
      -- SONAR cerró a mitad de camino (marcó "Abandono de ruta") pero el bus siguió, se ve completo por GPS.
      select min((e->>0)::timestamp at time zone 'UTC') into v_finr from jsonb_array_elements(v_pts) e
       where (e->>4) ~ '^F.n de ruta' and (e->>0)::timestamp at time zone 'UTC' > v.inicio + interval '10 minutes';
      v_fin := least(v.fin, coalesce(v_finr + interval '3 minutes', v.fin));
      select coalesce(jsonb_agg(e order by e->>0), '[]'::jsonb) into v_pts
        from jsonb_array_elements(v_pts) e where (e->>0)::timestamp at time zone 'UTC' <= v_fin;
      -- lo que SONAR mismo marcó como "Abandono de ruta" durante el viaje
      select coalesce(jsonb_agg(jsonb_build_object('hora', to_char((e->>0)::timestamp at time zone 'UTC' at time zone 'America/Bogota', 'HH24:MI'),
               'dir', left(e->>5, 80), 'lat', e->1, 'lng', e->2) order by e->>0), '[]'::jsonb) into v_absonar
        from jsonb_array_elements(v_pts) e
       where (e->>4) like 'Abandono de ruta%' and (e->>0)::timestamp at time zone 'UTC' >= v.inicio;
      r := public._vig_cobertura_calc(v.kmz, v_pts);
      if r ? 'error' then raise exception '%', r->>'error'; end if;
      v_inc := coalesce(v.estado, '') ilike 'incompleto%';
      if exists (select 1 from public.vig_rehacer q where q.regid = v.regid) then    -- 226
        delete from public.vigilancia_casos c where c.tipo = 'INCOMPLETO' and c.regid = v.regid and c.decision is null;
      end if;
      ev := public._vig_sitios_eval(v.kmz, v.fecha, v.inicio, v_fin)
            || jsonb_build_object('abandono_sonar', v_absonar, 'fin_ruta', to_char(v_finr at time zone 'America/Bogota', 'HH24:MI'));
      res := public._vig_explicar(ev, r, v.estado);
      select max(p.t at time zone 'UTC') into v_ult from _vcp p;
      v_ruta_mapa := (select u.ruta from public.ubicaciones u where btrim(u.movil) = v.movil limit 1);
      v_tc := '{}';

      -- ✂️ cada tramo sin pasar contra lo que hacen los demás viajes de la ruta (sql/217)
      select * into k from public._vig_consenso(v.kmz, v.fecha);
      for t in select * from jsonb_array_elements(r->'tramos') loop
        if t->>'clase' <> 'NO_PASO' or coalesce(k.n, 0) < 8 then
          r := jsonb_set(r, '{tramos}', (select jsonb_agg(case when x = t then x || jsonb_build_object('otros_pct', null, 'tipo',
                 case when t->>'clase' = 'SIN_DATOS' then 'SIN_DATOS' else 'SIN_COMPARAR' end) else x end) from jsonb_array_elements(r->'tramos') x));
          continue;
        end if;
        select array_agg(cu.v::int) into v_idx from jsonb_array_elements_text(t->'cuadras') cu(v);
        select round(100 * avg(k.pct[i + 1]))::int into v_otros from unnest(v_idx) i where i + 1 <= cardinality(k.pct);
        v_causa := case when v_otros >= 70 then 'POCOS_LO_SALTAN' when v_otros >= 40 then 'VARIOS_LO_SALTAN' end;
        r := jsonb_set(r, '{tramos}', (select jsonb_agg(case when x = t then x || jsonb_build_object('otros_pct', v_otros, 'tipo',
               coalesce(v_causa, 'TRAMO_QUE_NADIE_HACE')) else x end) from jsonb_array_elements(r->'tramos') x));
        if v_causa is null or v_inc then continue; end if;       -- 219: el incompleto va en un solo caso 🏁 (abajo)
        v_tc := v_tc || v_idx;
        insert into public.vigilancia_casos
          (fecha, tipo, estado, ruta, ruta_mapa, kmz, movil, regid, inicio_viaje, causa, causas, desde, visto_en, hasta,
           lecturas, punto_desde, punto_hasta, max_dist, evidencia)
        select v.fecha, 'TRAMO_NO_RECORRIDO', 'CERRADO', v.ruta, v_ruta_mapa,
               v.kmz, v.movil, v.regid, v.inicio, v_causa, array[v_causa],
               coalesce((t->>'t')::timestamp at time zone 'UTC', v.inicio), coalesce((t->>'t')::timestamp at time zone 'UTC', v.inicio),
               coalesce((t->>'t')::timestamp at time zone 'UTC', v.inicio), 1,
               (t->>'desde')::int, (t->>'hasta')::int, (t->>'largo')::int,
               jsonb_build_array((t - 'cuadras') || jsonb_build_object('otros_pct', v_otros, 'viajes_comparados', k.n,
                 'cob_pct', r->'cob_pct', 'estado_sonar', v.estado, 'ruta_largo_m', (r->>'cuadras')::int * 100,
                 -- 219: los sitios de la ruta que quedan en ese tramo
                 'sitios', (select coalesce(jsonb_agg(x->'n'), '[]'::jsonb) from jsonb_array_elements(ev->'sitios') x
                             where x->>'estado' = 'NO_PASO' and (x->>'cuadra')::int = any(v_idx))))
         where not exists (select 1 from public.vigilancia_casos c where c.tipo = 'TRAMO_NO_RECORRIDO' and c.regid = v.regid
                             and c.punto_desde = (t->>'desde')::int);
        if found then v_casos := v_casos + 1; end if;
      end loop;

      if not v_inc then
        -- 📍 sitios obligatorios que se saltó (y que no quedaron ya dentro de un ✂️ tramo) o geocercas prohibidas
        select coalesce(jsonb_agg(x order by (x->>'min')::int), '[]'::jsonb) into v_salt
          from jsonb_array_elements(ev->'sitios') x
         where x->>'estado' = 'NO_PASO' and (x->>'obl')::boolean
           and not (x->>'cuadra' is not null and (x->>'cuadra')::int = any(v_tc));
        if jsonb_array_length(v_salt) > 0 or jsonb_array_length(ev->'prohibidos') > 0 then
          insert into public.vigilancia_casos
            (fecha, tipo, estado, ruta, ruta_mapa, kmz, movil, regid, inicio_viaje, causa, causas, desde, visto_en, hasta,
             lecturas, max_dist, evidencia)
          select v.fecha, 'SITIO_SALTADO', 'CERRADO', v.ruta, v_ruta_mapa, v.kmz, v.movil, v.regid, v.inicio, z.cau, array[z.cau],
                 v.inicio + make_interval(mins => z.m0), v.inicio + make_interval(mins => z.m1), v.inicio + make_interval(mins => z.m1),
                 1, z.maxm,
                 jsonb_build_array(jsonb_build_object('saltados', v_salt, 'prohibidos', ev->'prohibidos', 'sitios', ev->'sitios',
                   'viajes_comparados', ev->'comparados', 'cob_pct', r->'cob_pct', 'estado_sonar', v.estado,
                   'texto', res->>'texto', 'corto', res->>'corto', 'ruta_largo_m', (r->>'cuadras')::int * 100))
            from (select case when exists (select 1 from jsonb_array_elements(v_salt) x where (x->>'manual')::boolean) then 'SITIO_OBLIGATORIO'
                              when jsonb_array_length(v_salt) > 0 then 'POCOS_LO_SALTAN' else 'SITIO_PROHIBIDO' end cau,
                         coalesce((select min((x->>'min')::int) from jsonb_array_elements(v_salt || (ev->'prohibidos')) x), 0) m0,
                         coalesce((select max((x->>'min')::int) from jsonb_array_elements(v_salt || (ev->'prohibidos')) x), 0) m1,
                         coalesce((select max((x->>'m')::int) from jsonb_array_elements(v_salt) x), 0) maxm) z
           where not exists (select 1 from public.vigilancia_casos c where c.tipo = 'SITIO_SALTADO' and c.regid = v.regid);
          if found then v_casos := v_casos + 1; end if;
        end if;
      elsif res->>'causa' in ('NO_LLEGO', 'SE_DEVOLVIO', 'SE_SALTO', 'NO_HIZO')
            and ((res->>'comparado')::boolean or res->>'causa' = 'NO_HIZO') then
        -- 🏁 el incompleto que abandonó: un solo caso con el porqué, los sitios y los tramos sin pasar
        insert into public.vigilancia_casos
          (fecha, tipo, estado, ruta, ruta_mapa, kmz, movil, regid, inicio_viaje, causa, causas, desde, visto_en, hasta,
           lecturas, max_dist, evidencia)
        select v.fecha, 'INCOMPLETO', 'CERRADO', v.ruta, v_ruta_mapa, v.kmz, v.movil, v.regid, v.inicio, res->>'causa', array[res->>'causa'],
               v.inicio, least(v_fin, coalesce(v_ult, v_fin)), least(v_fin, coalesce(v_ult, v_fin)), 1,
               greatest(0, ((r->>'cuadras')::int - (r->>'cubiertas')::int) * 100),
               jsonb_build_array(res || jsonb_build_object('sitios', ev->'sitios', 'prohibidos', ev->'prohibidos', 'abandono', ev->'abandono',
                 'tramos', (select coalesce(jsonb_agg(x - 'cuadras'), '[]'::jsonb) from jsonb_array_elements(r->'tramos') x where x->>'clase' = 'NO_PASO'),
                 'viajes_comparados', ev->'comparados', 'ruta_largo_m', (r->>'cuadras')::int * 100))
         where not exists (select 1 from public.vigilancia_casos c where c.tipo = 'INCOMPLETO' and c.regid = v.regid);
        if found then v_casos := v_casos + 1; end if;
      end if;

      insert into public.vig_viajes_cob (regid, fecha, movil, mid, ruta, kmz, inicio, fin_ventana, estado_sonar, cuadras, cubiertas,
                                         cob_pct, mapa, reportes, brincos, gap_max, tramos, casos, intentos, error, procesado_en, sitios, resumen)
      values (v.regid, v.fecha, v.movil, v.mid, v.ruta, v.kmz, v.inicio, v_fin, v.estado, (r->>'cuadras')::int, (r->>'cubiertas')::int,
              (r->>'cob_pct')::int, r->>'mapa', (r->>'reportes')::int, (r->>'brincos')::int, (r->>'gap_max')::int,
              (select coalesce(jsonb_agg(x - 'cuadras' - 'linea'), '[]'::jsonb) from jsonb_array_elements(r->'tramos') x),
              (select count(*) from public.vigilancia_casos c where c.regid = v.regid
                 and c.tipo in ('TRAMO_NO_RECORRIDO', 'SITIO_SALTADO', 'INCOMPLETO')), 1, null, now(), ev->'entradas', res)
      on conflict (regid) do update set cuadras = excluded.cuadras, cubiertas = excluded.cubiertas, cob_pct = excluded.cob_pct,
        mapa = excluded.mapa, reportes = excluded.reportes, brincos = excluded.brincos, gap_max = excluded.gap_max,
        tramos = excluded.tramos, casos = excluded.casos, intentos = vig_viajes_cob.intentos + 1, error = null,
        fin_ventana = excluded.fin_ventana, procesado_en = now(), sitios = excluded.sitios, resumen = excluded.resumen;
      v_hechos := v_hechos + 1;
      delete from public.vig_rehacer where regid = v.regid;                          -- 226
    exception when others then
      v_err := v_err + 1;
      insert into public.vig_viajes_cob (regid, fecha, movil, mid, ruta, kmz, inicio, fin_ventana, estado_sonar, intentos, error, procesado_en, resumen)
      values (v.regid, v.fecha, v.movil, v.mid, v.ruta, v.kmz, v.inicio, v.fin, v.estado, 1, left(SQLERRM, 300), now(),
              case when SQLERRM like 'pocos reportes%' then jsonb_build_object('causa', 'SIN_GPS', 'corto', 'El GPS casi no reportó',
                'texto', 'El GPS casi no reportó en este viaje: no se puede saber por dónde fue.', 'comparado', false, 'estado_sonar', v.estado) end)
      on conflict (regid) do update set intentos = vig_viajes_cob.intentos + 1, error = excluded.error, procesado_en = now(),
        resumen = coalesce(excluded.resumen, vig_viajes_cob.resumen);
      delete from public.vig_rehacer where regid = v.regid;                          -- 226: si SONAR falla, no insiste
    end;
  end loop;
  return jsonb_build_object('ok', true, 'revisados', v_hechos, 'errores', v_err, 'casos', v_casos,
                            'segundos', round(extract(epoch from clock_timestamp() - v_t0)));
end $fn$;
revoke all on function public.vigilante_cobertura(int, int, bigint) from public, anon, authenticated;
alter function public.vigilante_cobertura(int, int, bigint) set statement_timeout = '110s';

-- 3) la cola: todo lo revisado desde el 28/11 (el día que arrancó sql/219)
insert into public.vig_rehacer (regid)
select c.regid from public.vig_viajes_cob c where c.fecha >= date '2026-11-28' and c.resumen is not null
on conflict (regid) do nothing;

select cron.schedule('vigilante-rehacer', '* * * * *',
  $c$do $d$ begin if not exists (select 1 from public.vig_rehacer) then perform cron.unschedule('vigilante-rehacer');
  else perform public.vigilante_cobertura(25); end if; end $d$;$c$);
