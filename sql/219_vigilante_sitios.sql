-- ============================================================================
-- 219_vigilante_sitios.sql
-- 🚨 Vigilante, segunda parte (pedido del 28/11/2026, después de sql/217-218):
--   (1) "En la ruta 136 suben del despacho hasta el CES y se devuelven: es un abandono DENTRO de la zona del KMZ."
--       El bus no sale del trazo (la subida al CES son ~150 m desde la vía principal), así que ni el "fuera de
--       ruta" (300 m) ni la cobertura de cuadras (70 m) lo ven. Estudio del 27/11: los buses que sí suben pasan a
--       1-7 m de la geocerca de SONAR "UNIVERSIDAD CES"; dos viajes "Completo" no pasaron de 136-148 m.
--   (2) "Los incompletos de SONAR son porque en alguna parte abandonaron la ruta o no llegaron al destino."
--       De 40 incompletos del 27/11: 21 hicieron todo el recorrido por GPS (lo incompleto es de SONAR, que no
--       registró sus puntos de control), 8 no anduvieron por la ruta, 2 no llegaron al final, 3 se devolvieron y
--       4 se saltaron una parte.
-- Cómo (scratchpad/r136/explicar.py, mismo cálculo):
--   SITIOS DE LA RUTA = las geocercas de SONAR ("Ingreso a X" en el rastro GPS) por las que pasa la mayoría de los
--   viajes completos de la ruta en los últimos 14 días (8 viajes o más). Posición = mediana de los ingresos.
--     >= 90 %  → OBLIGATORIO: un viaje completo que no pasa abre caso 📍 SITIO_SALTADO.
--     70-90 %  → de la ruta: sirve para explicar los incompletos; operaciones decide si es obligatorio.
--   Un sitio "no se pasó" si el bus no entró a la geocerca y pasó a más de 100 m (los que entran pasan a <= 13 m
--   el 99 % de las veces). Si justo ahí el GPS brincó o calló 2,5 min o más, es SIN_DATOS (no se acusa).
--   Operaciones puede fijar la regla de un sitio (vig_sitios_manual): OBLIGATORIO, PROHIBIDO (entrar = caso) o
--   NO_CUENTA. Queda sembrado: 136 "UNIVERSIDAD CES" y 136ii "CES" obligatorios (lo dijo el usuario el 28/11).
--   Las geocercas que en SONAR se llaman "ABANDONO …" y casi nadie toca solo se informan (no se sabe aún qué son).
--   POR QUÉ QUEDÓ INCOMPLETO (vig_viajes_cob.resumen, todos los viajes): con los sitios en el orden de la ruta,
--     HIZO_TODO · NO_HIZO (no anduvo por la ruta) · NO_LLEGO (le faltó el final) · SE_DEVOLVIO (no llegó a la
--     punta de la ruta y volvió) · SE_SALTO (se saltó sitios y siguió) · SIN_GPS · SIN_COMPARAR (faltan viajes).
--   Los INCOMPLETOS que abandonaron abren UN caso 🏁 INCOMPLETO con la explicación (ya no un ✂️ tramo); los que
--   hicieron todo por GPS no abren caso: la explicación sale en la fila del despacho.
-- Al CONFIRMAR, SITIO_SALTADO e INCOMPLETO marcan abandono_ruta. Solo lee de SONAR (GET_). Lo publicado no ve
-- nada de esto (INTERRUPTOR _vig_tipo_publicado de sql/217).
-- DESHACER: volver vigilante_cobertura, vigilancia_por_viajes y vigilancia_listar a sql/217; quitar los dos tipos
-- de vigilancia_auditar y del check; borrar sus casos; drop vig_sitios_manual, columnas sitios/resumen y las
-- funciones _vig_sitios_*, _vig_explicar, _vig_lista_nombres, vigilancia_sitios, vigilancia_sitio_regla; el cron
-- con vigilante_cobertura() sin parámetros.
-- ============================================================================
set lock_timeout = '8s';

-- 1) Los dos tipos nuevos ---------------------------------------------------------------------------------
alter table public.vigilancia_casos drop constraint if exists vigilancia_casos_tipo_check;
alter table public.vigilancia_casos add constraint vigilancia_casos_tipo_check
  check (tipo in ('ADELANTAMIENTO', 'APAGADO', 'FUERA_RUTA', 'TRAMO_NO_RECORRIDO', 'PARADO', 'SIN_DESPACHO',
                  'SITIO_SALTADO', 'INCOMPLETO'));

-- 2) Lo que se guarda de cada viaje revisado --------------------------------------------------------------
-- sitios: el primer ingreso a cada geocerca [nombre, minuto desde la salida, lat, lng]; resumen: por qué quedó así.
alter table public.vig_viajes_cob add column if not exists sitios jsonb, add column if not exists resumen jsonb;

-- 3) La regla que pone operaciones a un sitio (solo admin, por vigilancia_sitio_regla) ---------------------
create table if not exists public.vig_sitios_manual (
  kmz    text not null,
  nombre text not null,                     -- como lo escribe SONAR, en mayúsculas
  regla  text not null check (regla in ('OBLIGATORIO', 'PROHIBIDO', 'NO_CUENTA')),
  nota   text,
  por    text,
  en     timestamptz not null default now(),
  primary key (kmz, nombre));
alter table public.vig_sitios_manual enable row level security;
revoke all on public.vig_sitios_manual from public, anon, authenticated;
insert into public.vig_sitios_manual (kmz, nombre, regla, nota, por) values
  ('136', 'UNIVERSIDAD CES', 'OBLIGATORIO', 'Confirmado el 28/11/2026: los buses de la 136 deben subir hasta el CES; no subir es abandono de ruta dentro del trazo.', 'sql/219'),
  ('136ii', 'CES', 'OBLIGATORIO', 'Confirmado el 28/11/2026: los buses deben subir hasta el CES; no subir es abandono de ruta dentro del trazo.', 'sql/219')
on conflict (kmz, nombre) do nothing;

-- 4) Los sitios de una ruta: por dónde pasan los viajes completos de los últimos 14 días --------------------
create or replace function public._vig_sitios_consenso(p_kmz text, p_hasta date)
returns table (nombre text, entran int, viajes int, pct int, lat float8, lng float8, minuto int, regla text)
language sql stable security definer set search_path to 'public' as $$
  with v as (select c.sitios from public.vig_viajes_cob c
              where c.kmz = p_kmz and c.fecha between p_hasta - 13 and p_hasta and c.error is null
                and c.estado_sonar = 'Completo' and c.sitios is not null),
  n as (select count(*)::int n from v),
  e as (select s->>0 nombre, (s->>1)::int minuto, (s->>2)::float8 lat, (s->>3)::float8 lng
          from v, jsonb_array_elements(v.sitios) s)
  select e.nombre, count(*)::int, n.n, round(100.0 * count(*) / nullif(n.n, 0))::int,
         percentile_cont(0.5) within group (order by e.lat), percentile_cont(0.5) within group (order by e.lng),
         round(percentile_cont(0.5) within group (order by e.minuto))::int, m.regla
    from e cross join n left join public.vig_sitios_manual m on m.kmz = p_kmz and m.nombre = e.nombre
   group by e.nombre, n.n, m.regla;
$$;
revoke all on function public._vig_sitios_consenso(text, date) from public, anon, authenticated;

-- 5) Un viaje contra los sitios de su ruta. Usa los reportes (_vcp) y los tramos entre reportes (_vcs) que acaba
--    de armar _vig_cobertura_calc para ESTE viaje (tablas temporales de la misma corrida).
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
    v_obl := (s.regla = 'OBLIGATORIO' and s.entran >= 3) or (s.regla is null and s.viajes >= 8 and s.pct >= 90);
    v_ruta := v_obl or (s.regla is null and s.viajes >= 8 and s.pct >= 70);
    if not v_ruta then continue; end if;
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

-- "A", "A y B", "A, B y C", "A, B … Z"
create or replace function public._vig_lista_nombres(p jsonb)
returns text language sql immutable as $$
  select case when z.n = 0 then ''
              when z.n = 1 then p->>0
              when z.n <= 4 then (select string_agg(t.x, ', ' order by t.o) from jsonb_array_elements_text(p) with ordinality t(x, o) where t.o < z.n)
                                 || ' y ' || (p->>(z.n - 1))
              else (p->>0) || ', ' || (p->>1) || ' … ' || (p->>(z.n - 1)) end
    from (select jsonb_array_length(coalesce(p, '[]'::jsonb)) n) z
$$;
revoke all on function public._vig_lista_nombres(jsonb) from public, anon, authenticated;

-- 6) Por qué quedó así el viaje, en palabras (sitios en el orden de la ruta + la cobertura de sql/217) -------
create or replace function public._vig_explicar(p_ev jsonb, p_r jsonb, p_estado text)
returns jsonb language plpgsql stable as $$
declare
  a jsonb := coalesce(p_ev->'sitios', '[]'::jsonb); k int; nok int; nnp int; nsd int; v_a int; v_ult jsonb; v_punta jsonb;
  v_despues boolean; v_falt jsonb; v_lista text; v_cob int := (p_r->>'cob_pct')::int;
  v_inc boolean := coalesce(p_estado, '') ilike 'incompleto%'; v_causa text; v_texto text; v_corto text; v_extra text := '';
  v_hora text; v_ultn text; v_nab int; v_ab1 text; v_absonar text;
begin
  k := jsonb_array_length(a);
  select count(*) filter (where x->>'estado' = 'OK'), count(*) filter (where x->>'estado' = 'NO_PASO')
    into nok, nnp from jsonb_array_elements(a) x;
  nsd := k - nok - nnp;
  select coalesce(jsonb_agg(t.x->'n' order by t.o), '[]'::jsonb) into v_falt
    from jsonb_array_elements(a) with ordinality t(x, o) where t.x->>'estado' = 'NO_PASO';
  v_lista := public._vig_lista_nombres(v_falt);

  if k = 0 then                                   -- todavía no hay sitios de la ruta: solo la cobertura del trazo
    if coalesce(v_cob, 0) < 15 then
      v_causa := 'NO_HIZO'; v_corto := 'No anduvo por la ruta';
      v_texto := format('No anduvo por la ruta: pasó solo por el %s %% del trazo%s.', coalesce(v_cob, 0),
                        coalesce('; estuvo sobre todo por ' || (p_ev->>'donde'), ''));
    elsif v_cob >= 75 then
      v_causa := 'HIZO_TODO'; v_corto := format('Pasó por el %s %% del trazo', v_cob);
      v_texto := format('Pasó por el %s %% del trazo. Todavía no hay viajes suficientes de la ruta para comparar sitio por sitio.', v_cob);
    else
      v_causa := 'SIN_COMPARAR'; v_corto := format('Pasó solo por el %s %% del trazo', v_cob);
      v_texto := format('Pasó solo por el %s %% del trazo. Todavía no hay viajes suficientes de la ruta para decir qué se saltó.', v_cob);
    end if;
  elsif nsd * 2 >= k then
    v_causa := 'SIN_GPS'; v_corto := 'El GPS no reportó lo suficiente';
    v_texto := format('El GPS no reportó en %s de los %s sitios de la ruta (se vio de las %s a las %s): no se puede saber si los hizo.',
                      nsd, k, coalesce(p_ev->>'primer_rep', '—'), coalesce(p_ev->>'ultimo_rep', '—'));
  elsif nok = 0 or nnp >= 0.8 * k then
    v_causa := 'NO_HIZO'; v_corto := 'No anduvo por la ruta';
    v_texto := format('No anduvo por la ruta: no pasó por %s de los %s sitios (%s %% del trazo)%s.', nnp, k, coalesce(v_cob, 0),
                      coalesce('; estuvo sobre todo por ' || (p_ev->>'donde'), ''));
  elsif nnp = 0 then
    v_causa := 'HIZO_TODO'; v_corto := 'Por GPS hizo todo el recorrido';
    v_texto := format('Por GPS hizo todo el recorrido: pasó por %s de los %s sitios de la ruta%s.', nok, k,
                      case when nsd > 0 then format(' (en %s el GPS no reportó)', nsd) else '' end);
  else
    select min(t.o) into v_a from jsonb_array_elements(a) with ordinality t(x, o) where t.x->>'estado' = 'NO_PASO';
    select t.x into v_ult from jsonb_array_elements(a) with ordinality t(x, o) where t.o < v_a and t.x->>'estado' = 'OK' order by t.o desc limit 1;
    v_despues := exists (select 1 from jsonb_array_elements(a) with ordinality t(x, o) where t.o > v_a and t.x->>'estado' = 'OK');
    v_ultn := coalesce(v_ult->>'n', 'la salida'); v_hora := coalesce(' a las ' || (v_ult->>'hora'), '');
    -- la punta de la ruta: el sitio más lejos del primero
    select x into v_punta from jsonb_array_elements(a) x
     order by power(((x->>'lng')::float8 - (a->0->>'lng')::float8) * 110659, 2)
            + power(((x->>'lat')::float8 - (a->0->>'lat')::float8) * 110540, 2) desc limit 1;
    if not v_despues then
      v_causa := 'NO_LLEGO'; v_corto := format('No llegó al final: lo último fue %s', v_ultn);
      v_texto := format('No llegó al final de la ruta: lo último que hizo fue %s%s. Le faltaron %s de los %s sitios: %s.',
                        v_ultn, v_hora, nnp, k, v_lista);
    elsif v_punta->>'estado' = 'NO_PASO' then
      v_causa := 'SE_DEVOLVIO'; v_corto := format('Se devolvió sin llegar a %s', v_punta->>'n');
      v_texto := format('Se devolvió antes de llegar a %s: llegó hasta %s%s y no pasó por %s de los %s sitios (%s). Después siguió con el resto.',
                        v_punta->>'n', v_ultn, v_hora, nnp, k, v_lista);
    elsif nnp = 1 then
      v_causa := 'SE_SALTO'; v_corto := format('Se saltó %s', v_falt->>0);
      v_texto := format('Se saltó %s: pasó a %s m (los buses que sí van pasan casi encima). Hizo el resto de la ruta (%s de %s sitios).',
                        v_falt->>0, (select t.x->>'m' from jsonb_array_elements(a) with ordinality t(x, o) where t.o = v_a), nok, k);
    else
      v_causa := 'SE_SALTO'; v_corto := format('Se saltó %s sitios: %s', nnp, v_lista);
      v_texto := format('Se saltó %s de los %s sitios de la ruta: %s. Hizo los demás.', nnp, k, v_lista);
    end if;
  end if;
  -- lo que marcó SONAR: "Fín de ruta" (llegó al final) y "Abandono de ruta" (la primera vez, dónde)
  v_nab := jsonb_array_length(coalesce(p_ev->'abandono_sonar', '[]'::jsonb));
  if v_nab > 0 then
    v_ab1 := format('a las %s%s', p_ev->'abandono_sonar'->0->>'hora',
      coalesce(' en ' || nullif(array_to_string((string_to_array(p_ev->'abandono_sonar'->0->>'dir', ','))[1:2], ','), ''), ''));
    v_absonar := case when v_nab = 1 then 'marcó «Abandono de ruta» ' || v_ab1
                      else format('marcó «Abandono de ruta» %s veces (la primera %s)', v_nab, v_ab1) end;
  end if;
  if v_causa = 'HIZO_TODO' and p_ev->>'fin_ruta' is not null then
    v_texto := v_texto || format(' Llegó al final a las %s.', p_ev->>'fin_ruta');
  end if;
  if v_inc and v_causa = 'HIZO_TODO' then
    v_texto := v_texto || ' Lo incompleto viene de SONAR, no del recorrido'
               || coalesce(': ' || v_absonar, ' (no registró sus puntos de control)') || '.';
  elsif v_absonar is not null then
    v_extra := v_extra || ' SONAR ' || v_absonar || '.';
  end if;
  if jsonb_array_length(coalesce(p_ev->'prohibidos', '[]'::jsonb)) > 0 then
    v_extra := v_extra || format(' Entró a %s, que operaciones marcó como prohibido.',
      public._vig_lista_nombres((select jsonb_agg(x->'n') from jsonb_array_elements(p_ev->'prohibidos') x)));
  end if;
  if jsonb_array_length(coalesce(p_ev->'abandono', '[]'::jsonb)) > 0 then
    v_extra := v_extra || format(' Entró a la geocerca de SONAR %s.',
      public._vig_lista_nombres((select jsonb_agg(x->'n') from jsonb_array_elements(p_ev->'abandono') x)));
  end if;
  return jsonb_build_object('causa', v_causa, 'corto', v_corto, 'texto', v_texto || v_extra, 'comparado', k > 0,
    'sitios_total', k, 'sitios_ok', nok, 'sitios_no', nnp, 'sitios_sin_gps', nsd, 'faltan', v_falt,
    'ultimo', v_ult->'n', 'ultimo_hora', v_ult->'hora', 'punta', v_punta->'n', 'cob_pct', v_cob, 'estado_sonar', p_estado,
    'primer_rep', p_ev->'primer_rep', 'ultimo_rep', p_ev->'ultimo_rep', 'donde', p_ev->'donde',
    'fin_ruta', p_ev->'fin_ruta', 'abandono_sonar', coalesce(p_ev->'abandono_sonar', '[]'::jsonb),
    'prohibidos', (select jsonb_agg(x->'n') from jsonb_array_elements(coalesce(p_ev->'prohibidos', '[]'::jsonb)) x),
    'abandono', (select jsonb_agg(x->'n') from jsonb_array_elements(coalesce(p_ev->'abandono', '[]'::jsonb)) x));
end $$;
revoke all on function public._vig_explicar(jsonb, jsonb, text) from public, anon, authenticated;

-- 7) La revisión de los viajes terminados (la de sql/217 con los sitios y el porqué) ------------------------
-- Ventana del viaje: desde 2 min antes de la salida hasta la salida del siguiente viaje del mismo bus (o 3 h).
-- Viajes COMPLETOS: ✂️ tramos no recorridos (como en 217) y 📍 sitios obligatorios saltados que no caen en esos
-- tramos. Viajes INCOMPLETOS: un solo caso 🏁 con el porqué, si abandonó (si por GPS hizo todo, solo la explicación).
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
    exception when others then
      v_err := v_err + 1;
      insert into public.vig_viajes_cob (regid, fecha, movil, mid, ruta, kmz, inicio, fin_ventana, estado_sonar, intentos, error, procesado_en, resumen)
      values (v.regid, v.fecha, v.movil, v.mid, v.ruta, v.kmz, v.inicio, v.fin, v.estado, 1, left(SQLERRM, 300), now(),
              case when SQLERRM like 'pocos reportes%' then jsonb_build_object('causa', 'SIN_GPS', 'corto', 'El GPS casi no reportó',
                'texto', 'El GPS casi no reportó en este viaje: no se puede saber por dónde fue.', 'comparado', false, 'estado_sonar', v.estado) end)
      on conflict (regid) do update set intentos = vig_viajes_cob.intentos + 1, error = excluded.error, procesado_en = now(),
        resumen = coalesce(excluded.resumen, vig_viajes_cob.resumen);
    end;
  end loop;
  return jsonb_build_object('ok', true, 'revisados', v_hechos, 'errores', v_err, 'casos', v_casos,
                            'segundos', round(extract(epoch from clock_timestamp() - v_t0)));
end $fn$;
revoke all on function public.vigilante_cobertura(int, int, bigint) from public, anon, authenticated;
alter function public.vigilante_cobertura(int, int, bigint) set statement_timeout = '110s';

-- 8) Auditar: SITIO_SALTADO e INCOMPLETO marcan abandono de ruta (una condición, sin reescribir la función) ----
do $do$
declare d text; n int;
  ancla constant text := 'if c.tipo in (''FUERA_RUTA'', ''TRAMO_NO_RECORRIDO'') then';
  nuevo constant text := 'if c.tipo in (''FUERA_RUTA'', ''TRAMO_NO_RECORRIDO'', ''SITIO_SALTADO'', ''INCOMPLETO'') then';
begin
  d := pg_get_functiondef('public.vigilancia_auditar(bigint, text, text, text, text)'::regprocedure);
  if position(nuevo in d) > 0 then return; end if;
  n := (length(d) - length(replace(d, ancla, ''))) / length(ancla);
  if n <> 1 then raise exception 'vigilancia_auditar cambió: el ancla aparece % veces. No se aplica.', n; end if;
  execute replace(d, ancla, nuevo);
end $do$;

-- 9) Los casos en las filas de los despachos (+ el porqué de cada viaje revisado, solo con p_nuevos) ---------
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
  if v_ids is null then return jsonb_build_object('ok', true, 'casos', '[]'::jsonb, 'recorridos', '{}'::jsonb); end if;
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
        'espera', case when c.tipo in ('APAGADO', 'PARADO') and c.punto_desde is not null then (
            select count(distinct x.movil) >= 4 and count(distinct x.fecha) >= 3
              from public.vigilancia_casos x
             where x.tipo = c.tipo and x.ruta = c.ruta and x.punto_desde = c.punto_desde
               and x.fecha between c.fecha - 6 and c.fecha and x.estado in ('ABIERTO', 'CERRADO')) end,
        -- lo esencial de la evidencia para decirlo en la fila (sin las líneas del mapa)
        'tramo', case when c.tipo = 'TRAMO_NO_RECORRIDO' then (c.evidencia->0) - 'linea'
                      when c.tipo = 'SITIO_SALTADO' then (c.evidencia->0) - 'sitios'
                      when c.tipo = 'INCOMPLETO' then (c.evidencia->0) - 'sitios' - 'tramos' end)
        order by c.desde), '[]'::jsonb)
      from public.vigilancia_casos c
     where (c.regid = any(v_ids) or c.regid_rel = any(v_ids))
       and c.estado in ('ABIERTO', 'CERRADO')
       and (p_nuevos or public._vig_tipo_publicado(c.tipo))
       and public._vig_puede(c.ruta, c.ruta_mapa)),
    -- 219: por qué quedó así cada viaje revisado (para el incompleto que no abrió caso: "por GPS hizo todo")
    'recorridos', case when p_nuevos then (
      select coalesce(jsonb_object_agg(w.regid::text, w.resumen || jsonb_build_object('cob_pct', w.cob_pct)), '{}'::jsonb)
        from public.vig_viajes_cob w
       where w.regid = any(v_ids) and w.resumen is not null and public._vig_puede(w.ruta, null)) else '{}'::jsonb end);
end $function$;
revoke all on function public.vigilancia_por_viajes(text[], boolean) from public, anon;
grant execute on function public.vigilancia_por_viajes(text[], boolean) to authenticated;

-- 10) La lista del vigilante (la de sql/217, con lo esencial de los tipos nuevos) ----------------------------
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
        'tramo', case when c.tipo = 'TRAMO_NO_RECORRIDO' then (c.evidencia->0) - 'linea'
                      when c.tipo = 'SITIO_SALTADO' then (c.evidencia->0) - 'sitios'
                      when c.tipo = 'INCOMPLETO' then (c.evidencia->0) - 'sitios' - 'tramos' end)
        order by c.desde desc), '[]'::jsonb)
      from public.vigilancia_casos c
     where c.fecha between p_desde and p_hasta and c.estado in ('ABIERTO', 'CERRADO')
       and (p_nuevos or public._vig_tipo_publicado(c.tipo))
       and public._vig_puede(c.ruta, c.ruta_mapa)));
end $function$;
revoke all on function public.vigilancia_listar(date, date, boolean) from public, anon;
grant execute on function public.vigilancia_listar(date, date, boolean) to authenticated;

-- 11) 📍 Los sitios de cada ruta, para que operaciones los vea y les ponga regla (solo admin) -----------------
create or replace function public.vigilancia_sitios(p_kmz text default null, p_hasta date default null)
returns jsonb
language plpgsql stable security definer set search_path to 'public'
as $$
declare v_hasta date := coalesce(p_hasta, (now() at time zone 'America/Bogota')::date);
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  if p_kmz is null then
    return jsonb_build_object('ok', true, 'hasta', v_hasta, 'rutas', (
      select coalesce(jsonb_agg(jsonb_build_object('kmz', z.kmz, 'viajes', z.n,
               'nombre', (select q.nombre from public.rutas_recorrido q where q.codigo = z.kmz),
               'saltos', (select count(*) from public.vigilancia_casos c where c.kmz = z.kmz and c.tipo = 'SITIO_SALTADO'
                            and c.fecha between v_hasta - 13 and v_hasta and c.estado in ('ABIERTO', 'CERRADO')),
               'reglas', (select count(*) from public.vig_sitios_manual m where m.kmz = z.kmz)) order by z.kmz), '[]'::jsonb)
        from (select c.kmz, count(*) n from public.vig_viajes_cob c
               where c.fecha between v_hasta - 13 and v_hasta and c.error is null and c.estado_sonar = 'Completo' and c.sitios is not null
               group by c.kmz) z));
  end if;
  return jsonb_build_object('ok', true, 'kmz', p_kmz, 'hasta', v_hasta, 'sitios', (
    select coalesce(jsonb_agg(jsonb_build_object('n', s.nombre, 'entran', s.entran, 'viajes', s.viajes, 'pct', s.pct,
        'lat', round(s.lat::numeric, 6), 'lng', round(s.lng::numeric, 6), 'min', s.minuto, 'regla', s.regla,
        'nota', (select m.nota from public.vig_sitios_manual m where m.kmz = p_kmz and m.nombre = s.nombre),
        'clase', case when s.regla is not null then s.regla
                      when s.viajes >= 8 and s.pct >= 90 then 'OBLIGATORIO_AUTO'
                      when s.viajes >= 8 and s.pct >= 70 then 'DE_LA_RUTA'
                      when s.nombre like 'ABANDONO%' then 'ABANDONO' else 'ALGUNOS' end,
        'saltos', (select count(*) from public.vigilancia_casos c where c.kmz = p_kmz and c.tipo = 'SITIO_SALTADO'
                     and c.fecha between v_hasta - 13 and v_hasta and c.estado in ('ABIERTO', 'CERRADO')
                     and c.evidencia->0->'saltados' @> jsonb_build_array(jsonb_build_object('n', s.nombre))))
        order by s.minuto, s.nombre), '[]'::jsonb)
      from public._vig_sitios_consenso(p_kmz, v_hasta) s
     where s.pct >= 30 or s.regla is not null or s.nombre like 'ABANDONO%'),
    -- reglas puestas a sitios que ningún viaje completo de estos 14 días tocó (p. ej. una geocerca PROHIBIDA)
    'otras_reglas', (select coalesce(jsonb_agg(jsonb_build_object('n', m.nombre, 'regla', m.regla, 'nota', m.nota) order by m.nombre), '[]'::jsonb)
                       from public.vig_sitios_manual m
                      where m.kmz = p_kmz and not exists (select 1 from public._vig_sitios_consenso(p_kmz, v_hasta) s where s.nombre = m.nombre)));
end $$;
revoke all on function public.vigilancia_sitios(text, date) from public, anon;
grant execute on function public.vigilancia_sitios(text, date) to authenticated;

create or replace function public.vigilancia_sitio_regla(p_kmz text, p_nombre text, p_regla text, p_nota text default null)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare v_r text := upper(btrim(coalesce(p_regla, ''))); v_n text := upper(btrim(coalesce(p_nombre, '')));
begin
  if not (select public.es_admin()) then return jsonb_build_object('ok', false, 'error', 'Solo administración.'); end if;
  if coalesce(btrim(p_kmz), '') = '' or v_n = '' or length(v_n) > 120 then
    return jsonb_build_object('ok', false, 'error', 'Falta la ruta o el sitio.');
  end if;
  if not exists (select 1 from public.vig_cuadras q where q.kmz = p_kmz) then
    return jsonb_build_object('ok', false, 'error', 'Esa ruta no tiene trazo.');
  end if;
  if v_r = 'AUTO' then
    delete from public.vig_sitios_manual where kmz = p_kmz and nombre = v_n;
  elsif v_r in ('OBLIGATORIO', 'PROHIBIDO', 'NO_CUENTA') then
    insert into public.vig_sitios_manual (kmz, nombre, regla, nota, por, en)
    values (p_kmz, v_n, v_r, nullif(left(btrim(coalesce(p_nota, '')), 300), ''), lower(coalesce(auth.email(), '')), now())
    on conflict (kmz, nombre) do update set regla = excluded.regla, nota = coalesce(excluded.nota, vig_sitios_manual.nota),
      por = excluded.por, en = now();
  else
    return jsonb_build_object('ok', false, 'error', 'Regla no válida.');
  end if;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.vigilancia_sitio_regla(text, text, text, text) from public, anon;
grant execute on function public.vigilancia_sitio_regla(text, text, text, text) to authenticated;

-- 12) La revisión cada 4 min: 25 viajes por pasada (~40 s) para alcanzar el día y llenar pronto los sitios ------
select cron.unschedule('vigilante-cobertura') where exists (select 1 from cron.job where jobname = 'vigilante-cobertura');
select cron.schedule('vigilante-cobertura', '1-57/4 0-4,8-23 * * *', $cron$select public.vigilante_cobertura(25)$cron$);
