-- ============================================================================
-- 217_vigilante_cobertura.sql
-- 🚨 Vigilante "como IA" (pedido del 28/11/2026): tres cosas nuevas que el vigilante no veía.
--
-- 1) TRAMO_NO_RECORRIDO: el bus se salta un pedazo de la ruta SIN alejarse 300 m (corta un lazo, se devuelve por
--    una calle cercana). SONAR lo da por "Completo" si no hay un punto de control justo ahí. Estudio del 27/11
--    (scratchpad/vig2): la 134 se salta el lazo de Las Lomas (~1,3 km, la mitad de los buses), la 135 corta la
--    vuelta de San Lucas (~500-600 m). Se mide por COBERTURA (no por el orden del trazo: varios KMZ tienen colas
--    y lazos y van al revés del sentido operado, y el avance ordenado daba saltos falsos de 6-9 km):
--      - el trazo se parte en "cuadras" de 100 m (muestras cada 25 m, tabla vig_cuadras);
--      - al terminar un viaje se le pide a SONAR su rastro GPS (GET_TrackerEventsHistory) y se marca cada cuadra
--        por la que el bus pasó a <= 70 m (sus reportes, o la línea entre dos reportes seguidos a <= 400 m);
--      - lo no cubierto de >= 400 m: SIN_DATOS si justo ahí el GPS brincó (dejó de reportar); si no, se compara
--        con los demás viajes de la ruta de los últimos 14 días (consenso):
--          los demás lo hacen >= 70 %  → caso, causa POCOS_LO_SALTAN (abandono claro)
--          entre 40 y 70 %              → caso, causa VARIOS_LO_SALTAN (varios se lo saltan: revisar la ruta)
--          < 40 %                       → NO es caso de un bus: tramo que casi nadie hace (trazo desactualizado
--                                          o recorte de toda la ruta) → pantalla "Trazos a revisar".
-- 2) PARADO: motor ENCENDIDO, quieto (<= 3 km/h) en el mismo sitio (<= 80 m) 5 min o más a mitad de viaje.
--    Hasta hoy solo se veía el APAGADO. Los sitios de espera (4+ buses en 3+ días) se marcan como probable ruido.
-- 3) SIN_DESPACHO: el bus anda por una ruta que se despacha en SONAR, con el motor encendido y abriendo puertas,
--    y NO tiene viaje abierto (caso 8152, 27-28/11). Se abre a los 15 min, con 2+ lecturas de puertas y 1 km
--    recorrido. Lleva cuántos despachos le rechazó SONAR ese día (sonar_rechazos, sql/216).
--
-- Al CONFIRMAR: TRAMO_NO_RECORRIDO marca abandono_ruta; PARADO marca perdida_deliberada_tiempo; SIN_DESPACHO no
-- marca nada (no hay viaje). Solo lee de SONAR (métodos GET_). Pantalla: solo administración (sql/173).
--
-- DESHACER: cron.unschedule('vigilante-cobertura'); volver vigilante_ruta, vigilancia_auditar y
-- vigilancia_por_viajes a sql/174, sql/172 y sql/193; borrar los casos de los tipos nuevos; el check de tipo a los
-- 3 de antes; drop vig_viajes_cob, vig_cuadras y las funciones _vig_* nuevas.
-- ============================================================================
set lock_timeout = '8s';

-- 1) Los tipos nuevos ----------------------------------------------------------------------------
alter table public.vigilancia_casos drop constraint if exists vigilancia_casos_tipo_check;
alter table public.vigilancia_casos add constraint vigilancia_casos_tipo_check
  check (tipo in ('ADELANTAMIENTO', 'APAGADO', 'FUERA_RUTA', 'TRAMO_NO_RECORRIDO', 'PARADO', 'SIN_DESPACHO'));

-- El INTERRUPTOR: lo PUBLICADO (filas de los despachos, revisión de viajes de los monitores y la pantalla del
-- vigilante) no conoce los tipos nuevos y falla con un tipo que no conoce (VIG_TIPOS[c.tipo][0]). Mientras la
-- pantalla nueva no se publique, solo los ve quien los pide explícito (p_nuevos = true, la app LOCAL).
-- Al publicar: cambiar esta función para que devuelva true siempre.
create or replace function public._vig_tipo_publicado(p_tipo text)
returns boolean language sql immutable as $$ select p_tipo in ('ADELANTAMIENTO', 'APAGADO', 'FUERA_RUTA') $$;
revoke all on function public._vig_tipo_publicado(text) from public, anon;

-- 2) Geometría plana (Medellín, lat ~6,25°): metros = grados × constante. A escala de ciudad sobra. -------
create or replace function public._vig_dseg(px float8, py float8, ax float8, ay float8, bx float8, by_ float8)
returns float8 language sql immutable as $$
  select sqrt(power(px - (ax + t * (bx - ax)), 2) + power(py - (ay + t * (by_ - ay)), 2))
    from (select coalesce(greatest(0, least(1, ((px - ax) * (bx - ax) + (py - ay) * (by_ - ay))
                 / nullif(power(bx - ax, 2) + power(by_ - ay, 2), 0))), 0) t) z;
$$;
revoke all on function public._vig_dseg(float8, float8, float8, float8, float8, float8) from public, anon, authenticated;

-- 3) Las cuadras de cada trazo (muestras cada 25 m agrupadas de a 100 m) ---------------------------------
create table if not exists public.vig_cuadras (
  kmz    text not null,
  k      int  not null,          -- n.º de muestra a lo largo del trazo
  cuadra int  not null,          -- cada 100 m
  lat    float8 not null, lng float8 not null,
  x      float8 not null, y float8 not null,     -- metros
  cx     int not null, cy int not null,          -- celda de 100 m
  primary key (kmz, k));
create index if not exists vig_cuadras_celda on public.vig_cuadras (kmz, cx, cy);
alter table public.vig_cuadras enable row level security;
revoke all on public.vig_cuadras from public, anon, authenticated;

create or replace function public._vig_cuadras_armar(p_kmz text)
returns int language plpgsql security definer set search_path to 'public' as $$
declare v_n int;
begin
  delete from public.vig_cuadras where kmz = p_kmz;
  with p as (
    select (e.v->>0)::float8 lat, (e.v->>1)::float8 lng, e.i
      from public.rutas_recorrido r, jsonb_array_elements(r.puntos) with ordinality e(v, i) where r.codigo = p_kmz),
  s as (select lat, lng, lead(lat) over (order by i) lat2, lead(lng) over (order by i) lng2, i from p),
  s2 as (select *, sqrt(power((lng2 - lng) * 110659, 2) + power((lat2 - lat) * 110540, 2)) l from s where lat2 is not null),
  s3 as (select *, coalesce(sum(l) over (order by i rows between unbounded preceding and 1 preceding), 0) s0,
                greatest(1, floor(l / 25))::int n from s2),
  m as (select s3.*, g.j from s3, generate_series(0, s3.n - 1) g(j)),
  q as (select row_number() over (order by i, j)::int k, floor((s0 + j::float8 / n * l) / 100)::int cuadra,
               lat + (lat2 - lat) * j / n la, lng + (lng2 - lng) * j / n lo from m)
  insert into public.vig_cuadras (kmz, k, cuadra, lat, lng, x, y, cx, cy)
  select p_kmz, k, cuadra, la, lo, lo * 110659, la * 110540, floor(lo * 110659 / 100)::int, floor(la * 110540 / 100)::int from q;
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke all on function public._vig_cuadras_armar(text) from public, anon, authenticated;
select public._vig_cuadras_armar(codigo) from public.rutas_recorrido;

-- 4) La cobertura de cada viaje revisado --------------------------------------------------------------
create table if not exists public.vig_viajes_cob (
  regid        bigint primary key,
  fecha        date not null,
  movil        text, mid text, ruta text, kmz text,
  inicio       timestamptz, fin_ventana timestamptz,
  estado_sonar text,                         -- Completo / Incompleto (lo que dijo SONAR)
  cuadras      int, cubiertas int, cob_pct int,
  mapa         text,                         -- una letra por cuadra: 1 pasó, 0 no
  reportes     int, brincos int, gap_max int,
  tramos       jsonb not null default '[]'::jsonb,
  casos        int not null default 0,
  intentos     int not null default 0,
  error        text,
  procesado_en timestamptz not null default now());
create index if not exists vig_viajes_cob_kmz on public.vig_viajes_cob (kmz, fecha);
alter table public.vig_viajes_cob enable row level security;
revoke all on public.vig_viajes_cob from public, anon, authenticated;

-- El cálculo, puro: el trazo y los reportes GPS ([gps_utc, lat, lng, vel, evento, dirección]) → cobertura y tramos.
create or replace function public._vig_cobertura_calc(p_kmz text, p_pts jsonb)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare
  v_n int; v_mapa text; v_tramos jsonb := '[]'::jsonb; v_run int[] := '{}'; v_runs int[][];
  i int; r int[]; v_mid int; m record; v_hueco boolean; c record; v_linea jsonb; v_rep int; v_br int; v_gap int;
  runs jsonb := '[]'::jsonb; ru jsonb;
begin
  select max(cuadra) + 1 into v_n from public.vig_cuadras where kmz = p_kmz;
  if v_n is null then return jsonb_build_object('error', 'sin trazo'); end if;

  drop table if exists _vcp;
  create temp table _vcp on commit drop as
  select row_number() over (order by t) k, t, lat, lng, lng * 110659 x, lat * 110540 y, vel, ev, dir
    from (select (e->>0)::timestamp t, (e->>1)::float8 lat, (e->>2)::float8 lng, coalesce((e->>3)::float8, 0) vel,
                 coalesce(e->>4, '') ev, coalesce(e->>5, '') dir
            from jsonb_array_elements(p_pts) e
           where (e->>1) is not null and (e->>2) is not null and not ((e->>1)::float8 = 0 and (e->>2)::float8 = 0)) z;
  select count(*) into v_rep from _vcp;
  if v_rep < 8 then return jsonb_build_object('error', 'pocos reportes', 'reportes', v_rep); end if;

  drop table if exists _vcs;
  create temp table _vcs on commit drop as
  select a.k, a.x ax, a.y ay, b.x bx, b.y by_, sqrt(power(b.x - a.x, 2) + power(b.y - a.y, 2)) d,
         extract(epoch from b.t - a.t)::int dt
    from _vcp a join _vcp b on b.k = a.k + 1;
  select count(*) filter (where d > 400), coalesce(max(dt), 0) into v_br, v_gap from _vcs;

  -- cuadras cubiertas: muestras a <= 70 m de un tramo bueno del recorrido (o de un reporte suelto)
  drop table if exists _vcc;
  create temp table _vcc on commit drop as
  with seg as (select ax, ay, bx, by_ from _vcs where d <= 400
               union all select x, y, x, y from _vcp),
  g as (select s.*, cx, cy from seg s,
          generate_series(floor((least(s.ax, s.bx) - 70) / 100)::int, floor((greatest(s.ax, s.bx) + 70) / 100)::int) cx,
          generate_series(floor((least(s.ay, s.by_) - 70) / 100)::int, floor((greatest(s.ay, s.by_) + 70) / 100)::int) cy)
  select distinct q.cuadra from public.vig_cuadras q join g on q.kmz = p_kmz and q.cx = g.cx and q.cy = g.cy
   where public._vig_dseg(q.x, q.y, g.ax, g.ay, g.bx, g.by_) <= 70;

  select string_agg(case when c2.cuadra is null then '0' else '1' end, '' order by gs)
    into v_mapa from generate_series(0, v_n - 1) gs left join _vcc c2 on c2.cuadra = gs;

  -- tramos sin pasar (circular: el que toca el final se une con el que toca el inicio)
  for i in 0 .. v_n - 1 loop
    if substr(v_mapa, i + 1, 1) = '0' then v_run := v_run || i;
    elsif cardinality(v_run) > 0 then runs := runs || jsonb_build_array(to_jsonb(v_run)); v_run := '{}';
    end if;
  end loop;
  if cardinality(v_run) > 0 then
    if jsonb_array_length(runs) > 0 and (runs->0->>0)::int = 0 then
      runs := jsonb_set(runs, '{0}', to_jsonb(v_run) || (runs->0));
    else runs := runs || jsonb_build_array(to_jsonb(v_run)); end if;
  end if;

  for ru in select * from jsonb_array_elements(runs) loop
    if jsonb_array_length(ru) * 100 < 400 then continue; end if;
    v_mid := (ru->>(jsonb_array_length(ru) / 2))::int;
    select x, y, lat, lng into m from public.vig_cuadras where kmz = p_kmz and cuadra = v_mid order by k limit 1;
    v_hueco := exists (select 1 from _vcs where d > 400 and public._vig_dseg(m.x, m.y, ax, ay, bx, by_) <= 300);
    select t, dir, sqrt(power(x - m.x, 2) + power(y - m.y, 2)) dd into c from _vcp order by power(x - m.x, 2) + power(y - m.y, 2) limit 1;
    select jsonb_agg(jsonb_build_array(round(q.lat::numeric, 6), round(q.lng::numeric, 6)) order by q.k) into v_linea
      from public.vig_cuadras q
     where q.kmz = p_kmz and q.cuadra in (select cu.v::int from jsonb_array_elements_text(ru) cu(v));
    v_tramos := v_tramos || jsonb_build_array(jsonb_build_object(
      'desde', (ru->>0)::int, 'hasta', (ru->>(jsonb_array_length(ru) - 1))::int, 'cuadras', ru,
      'largo', jsonb_array_length(ru) * 100, 'clase', case when v_hueco then 'SIN_DATOS' else 'NO_PASO' end,
      'lat', round(m.lat::numeric, 6), 'lng', round(m.lng::numeric, 6), 'linea', coalesce(v_linea, '[]'::jsonb),
      'cerca_m', round(c.dd), 't', c.t, 'hora', to_char(c.t - interval '5 hours', 'HH24:MI'), 'dir', left(c.dir, 80)));
  end loop;

  return jsonb_build_object('cuadras', v_n, 'cubiertas', length(replace(v_mapa, '0', '')),
    'cob_pct', round(100.0 * length(replace(v_mapa, '0', '')) / v_n), 'mapa', v_mapa, 'tramos', v_tramos,
    'reportes', v_rep, 'brincos', v_br, 'gap_max', v_gap);
end $$;
revoke all on function public._vig_cobertura_calc(text, jsonb) from public, anon, authenticated;

-- Qué tanto pasan los demás viajes de la ruta por cada cuadra (últimos 14 días, viajes que hicieron >= 60 %).
create or replace function public._vig_consenso(p_kmz text, p_hasta date)
returns table (n int, pct float8[]) language sql stable security definer set search_path to 'public' as $$
  with v as (select mapa from public.vig_viajes_cob
              where kmz = p_kmz and fecha between p_hasta - 13 and p_hasta and error is null and cob_pct >= 60 and mapa is not null),
  c as (select i, avg((substr(v.mapa, i, 1) = '1')::int)::float8 f
          from v, generate_series(1, (select max(length(mapa)) from v)) i group by i)
  select (select count(*)::int from v), array_agg(f order by i) from c;
$$;
revoke all on function public._vig_consenso(text, date) from public, anon, authenticated;

-- 5) La revisión de los viajes terminados (cron cada 4 min) ---------------------------------------------
-- Ventana del viaje: desde 2 min antes de la salida hasta la salida del siguiente viaje del mismo bus (o 3 h).
-- Solo viajes cerrados en SONAR, de rutas con trazo, no cancelados por un usuario. Los más recientes primero.
create or replace function public.vigilante_cobertura(p_max int default 15, p_seg int default 70, p_regid bigint default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'extensions', 'vault' as $fn$
declare
  v_user text; v_pass text; v_url text; v_ns text; v_resp extensions.http_response; v_doc xml;
  v_t0 timestamptz := clock_timestamp(); v record; v_pts jsonb; r jsonb; t jsonb; k record;
  v_hechos int := 0; v_err int := 0; v_casos int := 0; v_otros int; v_causa text; v_idx int[];
begin
  if not pg_try_advisory_xact_lock(724217) then return jsonb_build_object('ok', true, 'nota', 'otra corrida en curso'); end if;
  select decrypted_secret into v_user from vault.decrypted_secrets where name = 'SONAR_USER';
  select decrypted_secret into v_pass from vault.decrypted_secrets where name = 'SONAR_PASSWORD';
  select decrypted_secret into v_url  from vault.decrypted_secrets where name = 'SONAR_URL';
  select decrypted_secret into v_ns   from vault.decrypted_secrets where name = 'SONAR_NAMESPACE';
  v_ns := coalesce(v_ns, 'http://sonaravl.com/webservices/');
  if v_url is null then return jsonb_build_object('ok', false, 'error', 'Falta SONAR_URL'); end if;

  for v in
    with d as (
      select s.itl_id regid, s.fecha, btrim(s.movil) movil, s.mid, s.ruta, s.estado,
             ((s.fecha + s.hora_inicio) at time zone 'America/Bogota') inicio,
             (select min((x.fecha + x.hora_inicio) at time zone 'America/Bogota') from public.despachos_sonar x
               where x.mid = s.mid and x.fecha = s.fecha and x.hora_inicio > s.hora_inicio) siguiente
        from public.despachos_sonar s
       where s.fecha >= (now() at time zone 'America/Bogota')::date - 1
         and (p_regid is null or s.itl_id = p_regid)
         and s.lclose and not coalesce(s.lrunning, false) and not coalesce(s.lcanceledbyuser, false)
         and s.mid is not null and s.hora_inicio is not null
         and not exists (select 1 from public.vig_viajes_cob c where c.regid = s.itl_id and (c.error is null or c.intentos >= 3)))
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
      r := public._vig_cobertura_calc(v.kmz, v_pts);
      if r ? 'error' then raise exception '%', r->>'error'; end if;

      -- cada tramo sin pasar contra lo que hacen los demás viajes de la ruta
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
        if v_causa is null then continue; end if;
        insert into public.vigilancia_casos
          (fecha, tipo, estado, ruta, ruta_mapa, kmz, movil, regid, inicio_viaje, causa, causas, desde, visto_en, hasta,
           lecturas, punto_desde, punto_hasta, max_dist, evidencia)
        select v.fecha, 'TRAMO_NO_RECORRIDO', 'CERRADO', v.ruta, (select u.ruta from public.ubicaciones u where btrim(u.movil) = v.movil limit 1),
               v.kmz, v.movil, v.regid, v.inicio, v_causa, array[v_causa],
               coalesce((t->>'t')::timestamp at time zone 'UTC', v.inicio), coalesce((t->>'t')::timestamp at time zone 'UTC', v.inicio),
               coalesce((t->>'t')::timestamp at time zone 'UTC', v.inicio), 1,
               (t->>'desde')::int, (t->>'hasta')::int, (t->>'largo')::int,
               jsonb_build_array((t - 'cuadras') || jsonb_build_object('otros_pct', v_otros, 'viajes_comparados', k.n,
                 'cob_pct', r->'cob_pct', 'estado_sonar', v.estado, 'ruta_largo_m', (r->>'cuadras')::int * 100))
         where not exists (select 1 from public.vigilancia_casos c where c.tipo = 'TRAMO_NO_RECORRIDO' and c.regid = v.regid
                             and c.punto_desde = (t->>'desde')::int);
        if found then v_casos := v_casos + 1; end if;
      end loop;

      insert into public.vig_viajes_cob (regid, fecha, movil, mid, ruta, kmz, inicio, fin_ventana, estado_sonar, cuadras, cubiertas,
                                         cob_pct, mapa, reportes, brincos, gap_max, tramos, casos, intentos, error, procesado_en)
      values (v.regid, v.fecha, v.movil, v.mid, v.ruta, v.kmz, v.inicio, v.fin, v.estado, (r->>'cuadras')::int, (r->>'cubiertas')::int,
              (r->>'cob_pct')::int, r->>'mapa', (r->>'reportes')::int, (r->>'brincos')::int, (r->>'gap_max')::int,
              (select coalesce(jsonb_agg(x - 'cuadras' - 'linea'), '[]'::jsonb) from jsonb_array_elements(r->'tramos') x),
              (select count(*) from public.vigilancia_casos c where c.tipo = 'TRAMO_NO_RECORRIDO' and c.regid = v.regid), 1, null, now())
      on conflict (regid) do update set cuadras = excluded.cuadras, cubiertas = excluded.cubiertas, cob_pct = excluded.cob_pct,
        mapa = excluded.mapa, reportes = excluded.reportes, brincos = excluded.brincos, gap_max = excluded.gap_max,
        tramos = excluded.tramos, casos = excluded.casos, intentos = vig_viajes_cob.intentos + 1, error = null,
        fin_ventana = excluded.fin_ventana, procesado_en = now();
      v_hechos := v_hechos + 1;
    exception when others then
      v_err := v_err + 1;
      insert into public.vig_viajes_cob (regid, fecha, movil, mid, ruta, kmz, inicio, fin_ventana, estado_sonar, intentos, error, procesado_en)
      values (v.regid, v.fecha, v.movil, v.mid, v.ruta, v.kmz, v.inicio, v.fin, v.estado, 1, left(SQLERRM, 300), now())
      on conflict (regid) do update set intentos = vig_viajes_cob.intentos + 1, error = excluded.error, procesado_en = now();
    end;
  end loop;
  return jsonb_build_object('ok', true, 'revisados', v_hechos, 'errores', v_err, 'casos', v_casos,
                            'segundos', round(extract(epoch from clock_timestamp() - v_t0)));
end $fn$;
revoke all on function public.vigilante_cobertura(int, int, bigint) from public, anon, authenticated;
alter function public.vigilante_cobertura(int, int, bigint) set statement_timeout = '110s';

-- 6) La vigilancia en vivo (cada 2 min) con PARADO y SIN_DESPACHO ------------------------------------------
-- Es la de sql/174 con: (a) PARADO: motor encendido, <= 3 km/h, a mitad del viaje, en el mismo sitio (<= 80 m de
-- la primera lectura del caso); (b) SIN_DESPACHO: bus con motor encendido cerca (<= p_sd_dist m) del trazo de una
-- ruta que se despacha en SONAR (tuvo viajes en los últimos 7 días), moviéndose o abriendo puertas, SIN viaje
-- abierto; abre a los p_min_sin_despacho min con 2+ lecturas de puertas y 1 km recorrido desde la primera lectura.
-- (c) los datos de ruta de cada caso viajan en _vc (el SIN_DESPACHO no tiene fila en _vop).
drop function if exists public.vigilante_ruta(int, int, int, int, int, int, int);

create function public.vigilante_ruta(
  p_min_apagado int default 10, p_min_fuera int default 6, p_min_adelanto int default 4, p_dist int default 300,
  p_min_salida int default 2, p_puntos_final int default 2, p_hueco int default 10,
  p_min_parado int default 5, p_min_sin_despacho int default 15, p_sd_dist int default 120)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $fn$
declare
  v_op int; v_cerrados int; v_borrados int; v_nuevos int; v_abiertos int; v_sd int;
  v_t text := to_char(now() at time zone 'America/Bogota', 'HH24:MI');
  v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  if not pg_try_advisory_xact_lock(724172) then
    return jsonb_build_object('ok', true, 'nota', 'otra corrida en curso');
  end if;

  -- Los buses en viaje (lo que dice SONAR) con su última posición y su motor.
  drop table if exists _vop;
  create temp table _vop on commit drop as
  select btrim(m.movil) movil, m.ruta, u.ruta ruta_mapa, public._vig_kmz(m.ruta) kmz, m.it_id, m.regid, m.inicio,
         m.par_idx idx, m.par_total, m.atraso, m.ultima_parada parada,
         u.latitude lat, u.longitude lon, u.speed vel, u.motor, (u.gps_gmt at time zone 'UTC') gps,
         null::int dist
    from public.moviles_operacion m
    left join public.ubicaciones u on btrim(coalesce(u.movil, '')) = btrim(m.movil)
   where btrim(coalesce(m.movil, '')) <> '' and m.inicio is not null
     and (m.inicio at time zone 'America/Bogota')::date = v_hoy
     and m.inicio > now() - interval '4 hours';
  get diagnostics v_op = row_count;

  -- Guardia: si SONAR respondió mal y vino casi vacío, no se abre ni se cierra nada.
  if v_op < 5 then
    return jsonb_build_object('ok', true, 'en_viaje', v_op, 'nota', 'muy pocos buses en viaje: no se vigila');
  end if;

  -- Qué tan lejos va cada bus de su trazo KMZ (solo con GPS fresco).
  update _vop o set dist = s.d
    from (select o2.movil, round(min(public._vig_dist_seg(o2.lat, o2.lon,
                   (p.v->>0)::float8, (p.v->>1)::float8, (p.n->>0)::float8, (p.n->>1)::float8)))::int d
            from _vop o2
            join lateral (select e.v, lead(e.v) over (order by e.i) n
                            from public.rutas_recorrido r, jsonb_array_elements(r.puntos) with ordinality e(v, i)
                           where r.codigo = o2.kmz) p on p.n is not null
           where o2.kmz is not null and o2.lat is not null and o2.gps > now() - interval '5 minutes'
           group by o2.movil) s
   where s.movil = o.movil;

  -- 217: los buses SIN viaje abierto que andan por el trazo de una ruta que se despacha en SONAR.
  drop table if exists _vsd;
  create temp table _vsd on commit drop as
  with rutas_sonar as (
    select distinct public._vig_kmz(r) kmz from (select distinct ruta r from public.despachos_sonar where fecha >= v_hoy - 7) x),
  u as (
    select btrim(u.movil) movil, u.ruta ruta_mapa, u.latitude lat, u.longitude lon, u.speed vel, u.motor,
           coalesce(u.evento, '') evento, (u.gps_gmt at time zone 'UTC') gps,
           u.longitude * 110659 x, u.latitude * 110540 y
      from public.ubicaciones u
     where btrim(coalesce(u.movil, '')) <> '' and u.motor = 'Encendido'
       and (u.gps_gmt at time zone 'UTC') > now() - interval '4 minutes'
       and (coalesce(u.speed, 0) >= 5 or coalesce(u.evento, '') ilike '%puerta%')
       and not exists (select 1 from public.moviles_operacion m where btrim(m.movil) = btrim(u.movil)
                         and m.inicio is not null and m.inicio > now() - interval '4 hours'))
  select u.*, k.kmz, k.d::int dist,
         (select count(*) from public.sonar_rechazos s
           where split_part(btrim(coalesce(s.movil, '')), ' ', 1) = u.movil
             and (s.creado_en at time zone 'America/Bogota')::date = v_hoy)::int rechazos,
         (select s.motivo from public.sonar_rechazos s
           where split_part(btrim(coalesce(s.movil, '')), ' ', 1) = u.movil
             and (s.creado_en at time zone 'America/Bogota')::date = v_hoy order by s.creado_en desc limit 1) rechazo
    from u
    join lateral (select q.kmz, min(sqrt(power(q.x - u.x, 2) + power(q.y - u.y, 2))) d
                    from public.vig_cuadras q
                   where q.cx between floor(u.x / 100)::int - 2 and floor(u.x / 100)::int + 2
                     and q.cy between floor(u.y / 100)::int - 2 and floor(u.y / 100)::int + 2
                     and q.kmz in (select kmz from rutas_sonar)
                   group by q.kmz order by 2 limit 1) k on k.d <= p_sd_dist;
  get diagnostics v_sd = row_count;

  -- Lo que se ve en esta pasada.
  drop table if exists _vc;
  create temp table _vc on commit drop as
  with l as (
    select o.*, lag(o.movil) over w r_movil, lag(o.regid) over w r_regid, lag(o.inicio) over w r_inicio,
           lag(o.idx) over w r_idx, lag(o.motor) over w r_motor, lag(o.dist) over w r_dist,
           lag(o.vel) over w r_vel, lag(o.atraso) over w r_atraso, lag(o.gps) over w r_gps,
           lag(o.lat) over w r_lat, lag(o.lon) over w r_lon
      from _vop o
     where coalesce(o.it_id, 0) <> 0
    window w as (partition by o.it_id order by o.inicio, o.movil))
  select 'APAGADO'::text tipo, o.movil, o.regid, null::text movil_rel, null::bigint regid_rel,
         null::timestamptz inicio_rel, null::text causa, o.idx, o.dist,
         jsonb_build_object('t', v_t, 'lat', o.lat, 'lon', o.lon, 'idx', o.idx, 'vel', o.vel, 'motor', o.motor,
                            'dist', o.dist, 'atraso', o.atraso, 'parada', o.parada) lectura,
         o.ruta, o.ruta_mapa, o.kmz, o.it_id, o.inicio, o.par_total
    from _vop o
   where o.motor = 'Apagado' and coalesce(o.idx, 0) >= 1 and o.gps > now() - interval '30 minutes'
     and not (o.par_total is not null and o.idx + 1 >= o.par_total - p_puntos_final)   -- 174: la espera del final
  union all
  -- 217: PARADO con el motor encendido, en el mismo sitio
  select 'PARADO', o.movil, o.regid, null, null, null, null, o.idx, o.dist,
         jsonb_build_object('t', v_t, 'lat', o.lat, 'lon', o.lon, 'idx', o.idx, 'vel', o.vel, 'motor', o.motor,
                            'dist', o.dist, 'atraso', o.atraso, 'parada', o.parada),
         o.ruta, o.ruta_mapa, o.kmz, o.it_id, o.inicio, o.par_total
    from _vop o
   where o.motor = 'Encendido' and coalesce(o.vel, 99) <= 3 and coalesce(o.idx, 0) >= 1
     and o.gps > now() - interval '6 minutes' and o.lat is not null
     and not (o.par_total is not null and o.idx + 1 >= o.par_total - p_puntos_final)
     and not exists (select 1 from public.vigilancia_casos c
                      where c.estado in ('CANDIDATO', 'ABIERTO') and c.tipo = 'PARADO' and c.movil = o.movil
                        and coalesce(c.regid, 0) = coalesce(o.regid, 0)
                        and sqrt(power((o.lon - (c.evidencia->0->>'lon')::float8) * 110659, 2)
                               + power((o.lat - (c.evidencia->0->>'lat')::float8) * 110540, 2)) > 80)
  union all
  select 'FUERA_RUTA', o.movil, o.regid, null, null, null, null, o.idx, o.dist,
         jsonb_build_object('t', v_t, 'lat', o.lat, 'lon', o.lon, 'idx', o.idx, 'vel', o.vel, 'motor', o.motor,
                            'dist', o.dist, 'atraso', o.atraso, 'parada', o.parada),
         o.ruta, o.ruta_mapa, o.kmz, o.it_id, o.inicio, o.par_total
    from _vop o
   where o.dist > p_dist
  union all
  select 'ADELANTAMIENTO', l.movil, l.regid, l.r_movil, l.r_regid, l.r_inicio,
         case when l.r_motor = 'Apagado' then 'ADELANTE_APAGADO'
              when l.r_dist > p_dist then 'ADELANTE_FUERA_RUTA'
              when l.r_gps is null or l.r_gps < now() - interval '20 minutes' then 'ADELANTE_SIN_GPS'
              when l.r_idx = 0 then 'ADELANTE_SIN_AVANCE'
              else 'ATRAS_ADELANTO' end,
         l.idx, l.dist,
         jsonb_build_object('t', v_t, 'lat', l.lat, 'lon', l.lon, 'idx', l.idx, 'vel', l.vel, 'motor', l.motor,
                            'dist', l.dist, 'atraso', l.atraso, 'parada', l.parada,
                            'r_lat', l.r_lat, 'r_lon', l.r_lon, 'r_idx', l.r_idx, 'r_vel', l.r_vel,
                            'r_motor', l.r_motor, 'r_dist', l.r_dist, 'r_atraso', l.r_atraso),
         l.ruta, l.ruta_mapa, l.kmz, l.it_id, l.inicio, l.par_total
    from l
   where l.r_movil is not null and l.idx is not null and l.r_idx is not null and l.idx > l.r_idx
     and l.inicio >= l.r_inicio + make_interval(mins => p_min_salida)   -- 174: salidas casi juntas no dicen quién iba adelante
  union all
  -- 217: SIN_DESPACHO
  select 'SIN_DESPACHO', s.movil, null, null, null, null,
         case when s.rechazos > 0 then 'SONAR_RECHAZA' end, null, s.dist,
         jsonb_build_object('t', v_t, 'lat', s.lat, 'lon', s.lon, 'vel', s.vel, 'motor', s.motor, 'dist', s.dist,
                            'kmz', s.kmz, 'evento', left(s.evento, 60), 'puerta', s.evento ilike '%puerta%',
                            'rechazos', s.rechazos, 'rechazo', left(s.rechazo, 120)),
         s.kmz, s.ruta_mapa, s.kmz, null, null, null
    from _vsd s;

  -- Se cierra lo que dejó de verse hace más de p_hueco minutos (un reporte perdido no parte el caso).
  with c as (
    update public.vigilancia_casos set estado = 'CERRADO', hasta = visto_en
     where estado = 'ABIERTO' and visto_en <= now() - make_interval(mins => p_hueco) returning 1)
  select count(*) into v_cerrados from c;
  with b as (
    delete from public.vigilancia_casos
     where estado = 'CANDIDATO' and visto_en <= now() - make_interval(mins => p_hueco) returning 1)
  select count(*) into v_borrados from b;

  -- Lo que sigue: una lectura más de evidencia.
  update public.vigilancia_casos c
     set visto_en = now(), lecturas = c.lecturas + 1,
         evidencia = case when jsonb_array_length(c.evidencia) >= 150 then c.evidencia
                          else c.evidencia || jsonb_build_array(x.lectura) end,
         punto_hasta = coalesce(x.idx, c.punto_hasta),
         max_dist = greatest(c.max_dist, x.dist),
         causa = case when c.estado = 'CANDIDATO' then coalesce(x.causa, c.causa) else c.causa end,
         causas = case when x.causa is null or x.causa = any (c.causas) then c.causas else c.causas || x.causa end
    from _vc x
   where c.estado in ('CANDIDATO', 'ABIERTO') and c.tipo = x.tipo and c.movil = x.movil
     and coalesce(c.regid, 0) = coalesce(x.regid, 0) and coalesce(c.movil_rel, '') = coalesce(x.movil_rel, '');

  -- Lo nuevo nace como candidato.
  with n as (
    insert into public.vigilancia_casos
      (tipo, ruta, ruta_mapa, kmz, it_id, movil, regid, inicio_viaje, movil_rel, regid_rel, inicio_rel,
       causa, causas, par_total, punto_desde, punto_hasta, max_dist, evidencia)
    select x.tipo, x.ruta, x.ruta_mapa, x.kmz, x.it_id, x.movil, x.regid, x.inicio, x.movil_rel, x.regid_rel,
           x.inicio_rel, x.causa, case when x.causa is null then '{}'::text[] else array[x.causa] end,
           x.par_total, x.idx, x.idx, x.dist, jsonb_build_array(x.lectura)
      from _vc x
     where not exists (select 1 from public.vigilancia_casos c
                        where c.estado in ('CANDIDATO', 'ABIERTO') and c.tipo = x.tipo and c.movil = x.movil
                          and coalesce(c.regid, 0) = coalesce(x.regid, 0)
                          and coalesce(c.movil_rel, '') = coalesce(x.movil_rel, ''))
    on conflict do nothing
    returning 1)
  select count(*) into v_nuevos from n;

  -- Lo que ya duró el umbral pasa a ABIERTO: es lo que ve el auditor.
  with a as (
    update public.vigilancia_casos c set estado = 'ABIERTO'
     where c.estado = 'CANDIDATO'
       and c.visto_en - c.desde >= make_interval(mins => case c.tipo when 'APAGADO' then p_min_apagado
                                                                  when 'FUERA_RUTA' then p_min_fuera
                                                                  when 'PARADO' then p_min_parado
                                                                  when 'SIN_DESPACHO' then p_min_sin_despacho
                                                                  else p_min_adelanto end)
       -- 217: un SIN_DESPACHO es de verdad si abrió puertas (2 lecturas) y anduvo 1 km desde que se vio
       and (c.tipo <> 'SIN_DESPACHO' or (
             (select count(*) from jsonb_array_elements(c.evidencia) e where (e->>'puerta')::boolean) >= 2
             and (select max(sqrt(power(((e->>'lon')::float8 - (c.evidencia->0->>'lon')::float8) * 110659, 2)
                                + power(((e->>'lat')::float8 - (c.evidencia->0->>'lat')::float8) * 110540, 2)))
                    from jsonb_array_elements(c.evidencia) e) >= 1000))
    returning 1)
  select count(*) into v_abiertos from a;

  return jsonb_build_object('ok', true, 'en_viaje', v_op, 'sin_viaje_en_ruta', v_sd, 'vistos', (select count(*) from _vc),
    'nuevos_candidatos', v_nuevos, 'abiertos_ahora', v_abiertos, 'cerrados', v_cerrados,
    'candidatos_descartados', v_borrados,
    'abiertos', (select count(*) from public.vigilancia_casos where estado = 'ABIERTO'));
exception when others then
  return jsonb_build_object('ok', false, 'error', SQLERRM);
end $fn$;
revoke all on function public.vigilante_ruta(int, int, int, int, int, int, int, int, int, int) from public, anon, authenticated;
alter function public.vigilante_ruta(int, int, int, int, int, int, int, int, int, int) set statement_timeout = '90s';

-- 7) Auditar: qué marca cada tipo nuevo (es la de sql/172 con los tipos de 217) ----------------------------
create or replace function public.vigilancia_auditar(
  p_id bigint, p_decision text, p_responsable text default null, p_medida text default null, p_nota text default null)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  c public.vigilancia_casos; m jsonb; d record; v_n int; v_marcas jsonb := '[]'::jsonb;
  v_dec text := upper(btrim(coalesce(p_decision, '')));
  v_resp text := nullif(upper(btrim(coalesce(p_responsable, ''))), '');
  v_regid bigint; v_campo text; v_valor text;
begin
  select * into c from public.vigilancia_casos where id = p_id and estado in ('ABIERTO', 'CERRADO') for update;
  if c.id is null or not public._vig_puede(c.ruta, c.ruta_mapa) then
    return jsonb_build_object('ok', false, 'error', 'No se encontró el caso.');
  end if;
  if v_dec not in ('CONFIRMADO', 'JUSTIFICADO', 'FALSA_ALARMA') then
    return jsonb_build_object('ok', false, 'error', 'Elige la decisión.');
  end if;
  if v_dec = 'CONFIRMADO' and c.tipo = 'ADELANTAMIENTO' and coalesce(v_resp, '') not in ('ADELANTE', 'ATRAS') then
    return jsonb_build_object('ok', false, 'error', 'Di quién incumplió: el de adelante o el de atrás.');
  end if;
  if v_dec <> 'CONFIRMADO' then v_resp := 'NINGUNO'; end if;
  if v_dec = 'CONFIRMADO' and c.tipo <> 'ADELANTAMIENTO' then v_resp := null; end if;   -- es el mismo bus del caso
  if v_dec <> 'CONFIRMADO' and coalesce(btrim(p_nota), '') = '' then
    return jsonb_build_object('ok', false, 'error', 'Escribe por qué se justifica o por qué es falsa alarma.');
  end if;

  -- Primero se deshace lo que el vigilante había marcado (si la decisión cambia): cada campo vuelve
  -- al valor que tenía antes, y solo si nadie lo cambió después.
  for m in select * from jsonb_array_elements(c.marcado) loop
    if m->>'campo' = 'estado' then
      execute format('update public.%I set estado = $2 where id::text = $1 and estado = %L', m->>'tabla', 'ADELANTADO')
        using m->>'id', m->>'antes';
    else
      execute format('update public.%I set %I = $2::boolean where id::text = $1 and %I is true', m->>'tabla', m->>'campo', m->>'campo')
        using m->>'id', m->>'antes';
    end if;
  end loop;

  -- Lo que se marca al confirmar.
  if v_dec = 'CONFIRMADO' then
    if c.tipo in ('FUERA_RUTA', 'TRAMO_NO_RECORRIDO') then v_regid := c.regid; v_campo := 'abandono_ruta';
    elsif c.tipo in ('APAGADO', 'PARADO') then v_regid := c.regid; v_campo := 'perdida_deliberada_tiempo';
    elsif c.tipo = 'SIN_DESPACHO' then v_regid := null; v_campo := null;           -- no hay viaje que marcar
    elsif v_resp = 'ADELANTE' then v_regid := c.regid_rel; v_campo := 'perdida_deliberada_tiempo';
    else v_regid := c.regid; v_campo := 'estado';
    end if;
    for d in select * from public._vig_despachos(v_regid) loop
      execute format('select %I::text from public.%I where id::text = $1', v_campo, d.tabla) into v_valor using d.id;
      if v_campo = 'estado' then
        execute format('update public.%I set estado = %L where id::text = $1 and coalesce(btrim(estado), %L) = %L',
                       d.tabla, 'ADELANTADO', '', '') using d.id;
      else
        execute format('update public.%I set %I = true where id::text = $1 and %I is not true', d.tabla, v_campo, v_campo)
          using d.id;
      end if;
      get diagnostics v_n = row_count;
      if v_n > 0 then
        v_marcas := v_marcas || jsonb_build_array(jsonb_build_object('tabla', d.tabla, 'id', d.id, 'campo', v_campo, 'antes', v_valor));
      end if;
    end loop;
  end if;

  update public.vigilancia_casos
     set decision = v_dec, responsable = v_resp, medida = nullif(btrim(coalesce(p_medida, '')), ''),
         nota = nullif(btrim(coalesce(p_nota, '')), ''), auditado_por = lower(coalesce(auth.email(), '')),
         auditado_en = now(), marcado = v_marcas
   where id = c.id;

  return jsonb_build_object('ok', true, 'marcados', jsonb_array_length(v_marcas),
    'sin_despacho', v_dec = 'CONFIRMADO' and not exists (select 1 from public._vig_despachos(v_regid)));
end $$;
revoke all on function public.vigilancia_auditar(bigint, text, text, text, text) from public, anon;
grant execute on function public.vigilancia_auditar(bigint, text, text, text, text) to authenticated;

-- 8) Casos en las filas de los despachos: el "sitio de espera" vale también para PARADO -------------------
drop function if exists public.vigilancia_por_viajes(text[]);
create or replace function public.vigilancia_por_viajes(p_regids text[], p_nuevos boolean default false)
returns jsonb
language plpgsql stable security definer set search_path to 'public'
as $function$
declare v_ids bigint[];
begin
  if not ((select public.es_admin()) or (select public.es_auditor())) then
    return jsonb_build_object('ok', false, 'error', 'Solo administración y monitores.');
  end if;
  select array_agg(distinct x::bigint) into v_ids from unnest(coalesce(p_regids, '{}')) x where x ~ '^[0-9]{1,18}$';
  if v_ids is null then return jsonb_build_object('ok', true, 'casos', '[]'::jsonb); end if;
  if cardinality(v_ids) > 5000 then return jsonb_build_object('ok', false, 'error', 'Demasiados viajes.'); end if;
  return jsonb_build_object('ok', true, 'casos', (
    select coalesce(jsonb_agg(jsonb_build_object(
        'id', c.id, 'fecha', c.fecha, 'tipo', c.tipo, 'estado', c.estado, 'ruta', c.ruta,
        'movil', c.movil, 'movil_rel', c.movil_rel, 'regid', c.regid::text, 'regid_rel', c.regid_rel::text,
        'causa', c.causa,
        'desde', to_char(c.desde at time zone 'America/Bogota', 'HH24:MI'),
        'hasta', to_char(coalesce(c.hasta, c.visto_en) at time zone 'America/Bogota', 'HH24:MI'),
        'minutos', round(extract(epoch from coalesce(c.hasta, c.visto_en) - c.desde) / 60),
        'sale', to_char(c.inicio_viaje at time zone 'America/Bogota', 'HH24:MI'),
        'sale_rel', to_char(c.inicio_rel at time zone 'America/Bogota', 'HH24:MI'),
        'par_total', c.par_total, 'punto_desde', c.punto_desde, 'punto_hasta', c.punto_hasta, 'max_dist', c.max_dist,
        'decision', c.decision, 'responsable', c.responsable, 'medida', c.medida,
        'viaje', public._vig_viaje_json(c.regid),
        'viaje_rel', public._vig_viaje_json(c.regid_rel),
        -- APAGADO o PARADO en un "sitio de espera": misma ruta y punto con 4+ buses en 3+ días de la última semana
        'espera', case when c.tipo in ('APAGADO', 'PARADO') and c.punto_desde is not null then (
            select count(distinct x.movil) >= 4 and count(distinct x.fecha) >= 3
              from public.vigilancia_casos x
             where x.tipo = c.tipo and x.ruta = c.ruta and x.punto_desde = c.punto_desde
               and x.fecha between c.fecha - 6 and c.fecha and x.estado in ('ABIERTO', 'CERRADO')) end,
        -- TRAMO_NO_RECORRIDO: lo esencial de la evidencia para decirlo en la fila
        'tramo', case when c.tipo = 'TRAMO_NO_RECORRIDO' then (c.evidencia->0) - 'linea' end)
        order by c.desde), '[]'::jsonb)
      from public.vigilancia_casos c
     where (c.regid = any(v_ids) or c.regid_rel = any(v_ids))
       and c.estado in ('ABIERTO', 'CERRADO')
       and (p_nuevos or public._vig_tipo_publicado(c.tipo))
       and public._vig_puede(c.ruta, c.ruta_mapa)));
end $function$;
revoke all on function public.vigilancia_por_viajes(text[], boolean) from public, anon;
grant execute on function public.vigilancia_por_viajes(text[], boolean) to authenticated;

-- 9) "Trazos a revisar": tramos del trazo oficial que casi nadie hace o que varios se saltan (solo admin) --
create or replace function public.vigilancia_trazos(p_hasta date default null)
returns jsonb
language plpgsql stable security definer set search_path to 'public'
as $$
declare
  v_hasta date := coalesce(p_hasta, (now() at time zone 'America/Bogota')::date);
  k record; c record; i int; v_ini int; v_tipo text; v_cur text; v_out jsonb := '[]'::jsonb; v_tramos jsonb;
  v_rev jsonb;
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  for k in select distinct kmz from public.vig_viajes_cob where fecha between v_hasta - 13 and v_hasta and kmz is not null order by 1 loop
    select * into c from public._vig_consenso(k.kmz, v_hasta);
    if coalesce(c.n, 0) < 8 then continue; end if;
    v_tramos := '[]'::jsonb; v_ini := null; v_cur := null;
    for i in 1 .. cardinality(c.pct) + 1 loop
      v_tipo := case when i > cardinality(c.pct) then null when c.pct[i] < 0.4 then 'NADIE' when c.pct[i] < 0.7 then 'VARIOS' end;
      if v_tipo is distinct from v_cur then
        if v_cur is not null and (i - v_ini) * 100 >= 400 then
          v_tramos := v_tramos || jsonb_build_array(jsonb_build_object('tipo', v_cur, 'desde', v_ini - 1, 'hasta', i - 2,
            'largo', (i - v_ini) * 100,
            'pct', (select round(100 * avg(c.pct[j]))::int from generate_series(v_ini, i - 1) j),
            'linea', (select jsonb_agg(jsonb_build_array(round(q.lat::numeric, 6), round(q.lng::numeric, 6)) order by q.k)
                        from public.vig_cuadras q where q.kmz = k.kmz and q.cuadra between v_ini - 1 and i - 2)));
        end if;
        v_cur := v_tipo; v_ini := i;
      end if;
    end loop;
    select jsonb_build_object('viajes', count(*), 'con_caso', count(*) filter (where casos > 0),
                              'cob_mediana', percentile_cont(0.5) within group (order by cob_pct))
      into v_rev from public.vig_viajes_cob where kmz = k.kmz and fecha between v_hasta - 13 and v_hasta and error is null;
    v_out := v_out || jsonb_build_array(jsonb_build_object('kmz', k.kmz,
      'nombre', (select nombre from public.rutas_recorrido where codigo = k.kmz), 'comparados', c.n,
      'revisados', v_rev, 'tramos', v_tramos));
  end loop;
  return jsonb_build_object('ok', true, 'hasta', v_hasta, 'rutas', v_out,
    'hoy', (select jsonb_build_object('revisados', count(*) filter (where error is null), 'errores', count(*) filter (where error is not null),
                                      'con_caso', count(*) filter (where casos > 0))
              from public.vig_viajes_cob where fecha = v_hasta));
end $$;
revoke all on function public.vigilancia_trazos(date) from public, anon;
grant execute on function public.vigilancia_trazos(date) to authenticated;

-- 11) Lo publicado no ve los tipos nuevos (ver el INTERRUPTOR arriba) ------------------------------------
-- La lista del vigilante: la de sql/173 (solo admin) con p_nuevos.
drop function if exists public.vigilancia_listar(date, date);
create or replace function public.vigilancia_listar(p_desde date, p_hasta date, p_nuevos boolean default false)
returns jsonb
language plpgsql stable security definer set search_path to 'public'
as $function$
begin
  if not (select public.es_admin()) then
    return jsonb_build_object('ok', false, 'error', 'Solo administración.');
  end if;
  if p_desde is null or p_hasta is null or p_hasta < p_desde or p_hasta - p_desde > 62 then
    return jsonb_build_object('ok', false, 'error', 'Elige un rango de máximo dos meses.');
  end if;
  return jsonb_build_object('ok', true, 'casos', (
    select coalesce(jsonb_agg(jsonb_build_object(
        'id', c.id, 'fecha', c.fecha, 'tipo', c.tipo, 'estado', c.estado, 'ruta', c.ruta, 'kmz', c.kmz,
        'movil', c.movil, 'movil_rel', c.movil_rel, 'causa', c.causa, 'causas', c.causas,
        'desde', to_char(c.desde at time zone 'America/Bogota', 'HH24:MI'),
        'hasta', to_char(coalesce(c.hasta, c.visto_en) at time zone 'America/Bogota', 'HH24:MI'),
        'minutos', round(extract(epoch from coalesce(c.hasta, c.visto_en) - c.desde) / 60),
        'sale', to_char(c.inicio_viaje at time zone 'America/Bogota', 'HH24:MI'),
        'sale_rel', to_char(c.inicio_rel at time zone 'America/Bogota', 'HH24:MI'),
        'par_total', c.par_total, 'punto_desde', c.punto_desde, 'punto_hasta', c.punto_hasta,
        'max_dist', c.max_dist, 'decision', c.decision, 'responsable', c.responsable, 'medida', c.medida,
        'auditado_por', c.auditado_por, 'marcado', jsonb_array_length(c.marcado),
        'tramo', case when c.tipo = 'TRAMO_NO_RECORRIDO' then (c.evidencia->0) - 'linea' end)
        order by c.desde desc), '[]'::jsonb)
      from public.vigilancia_casos c
     where c.fecha between p_desde and p_hasta and c.estado in ('ABIERTO', 'CERRADO')
       and (p_nuevos or public._vig_tipo_publicado(c.tipo))
       and public._vig_puede(c.ruta, c.ruta_mapa)));
end $function$;
revoke all on function public.vigilancia_listar(date, date, boolean) from public, anon;
grant execute on function public.vigilancia_listar(date, date, boolean) to authenticated;

-- Los casos de un viaje para la revisión de los monitores (sql/208), sin los tipos nuevos.
create or replace function public._rev_casos(p_regid bigint)
returns setof public.vigilancia_casos
language sql stable security definer set search_path to 'public'
as $function$
  select c.* from public.vigilancia_casos c
   where c.regid = p_regid and c.estado in ('ABIERTO', 'CERRADO') and public._vig_tipo_publicado(c.tipo)
  union
  select c.* from public.vigilancia_casos c
   where c.regid_rel = p_regid and c.estado in ('ABIERTO', 'CERRADO') and c.tipo = 'ADELANTAMIENTO' and c.causa like 'ADELANTE%';
$function$;

-- La revisión automática de viajes (sql/206-209): una sola condición más, sin reescribirla.
do $do$
declare d text; n int;
  ancla constant text := 'join public.vigilancia_casos c on c.regid = t.itl_id and c.estado in (''ABIERTO'', ''CERRADO'')';
begin
  d := pg_get_functiondef('public.revision_viajes_auto(date, date)'::regprocedure);
  if position('_vig_tipo_publicado' in d) > 0 then return; end if;
  n := (length(d) - length(replace(d, ancla, ''))) / length(ancla);
  if n <> 1 then raise exception 'revision_viajes_auto cambió: el ancla aparece % veces. No se aplica.', n; end if;
  execute replace(d, ancla, ancla || ' and public._vig_tipo_publicado(c.tipo)');
end $do$;

-- 10) La revisión de cobertura cada 4 min (minutos impares, para no chocar con vigilante-ruta) ------------
select cron.unschedule('vigilante-cobertura') where exists (select 1 from cron.job where jobname = 'vigilante-cobertura');
select cron.schedule('vigilante-cobertura', '1-57/4 0-4,8-23 * * *', $cron$select public.vigilante_cobertura()$cron$);
