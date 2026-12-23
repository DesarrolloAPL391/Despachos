-- 283: Portería del vigilante con ENTRADA y SALIDA, el GPS en la puerta del taller y los carros que hay en el taller.
--
-- Lo que pidió el usuario (23/12/2026):
--   «¿puedes saber por medio del gps el sentido del carro en el caso de ingresar al taller de apl donde lo van a registrar
--   el vigilante?» → «si hazlo». Respuestas: la Portería del vigilante (la del ERP, no el link del taller); «Entradas y
--   salidas»: el GPS propone si va entrando o saliendo, el vigilante lo puede cambiar y cada registro guarda su sentido.
--   «el portero registra la entrada y la salida, el carro que ingrese debe de quedar en la bitacora para ser gestionado
--   por taller, si taller no lo gestiona y pasa por la portería debe de salir la salida y cotejar con el gps, de cuantas
--   horas o dias lleva el carro en el taller».
--   «LO DEBE DE VER EL VIGILANTE TAMBIEN, QUIEN ENTRA Y QUIEN SALE, QUE LE MUESTRE CUANTOS CARROS TIENE EN EL TALLER».
--
-- Lo que se encontró (23/12, ver memoria gps-geocerca-taller-apl): el vigilante registra en la portería de Colón
-- (Cra 48 #39), a ~20 m de donde se parquean los buses del taller. La puerta (Calle 39) está a 20–40 m de ese punto y ahí
-- los buses esperan con el GPS «parpadeando» entre adentro y afuera; el rumbo parado no sirve. Por eso:
--   · ADENTRO  = a ≤ 30 m del punto del taller; AFUERA = a ≥ 60 m; entre 30 y 60 m (la puerta) se queda como estaba.
--   · ENTRÓ cuando un punto queda adentro andando a ≤ 20 km/h (o dos puntos seguidos adentro); la hora es la del GPS.
--   · SALIÓ cuando se aleja: dos puntos seguidos a ≥ 60 m, o uno a ≥ 150 m; la hora es la del primer punto afuera.
--   Probado con los recorridos reales de SONAR: 9 de las 10 llegadas de la bitácora del 22-23/12 salen a ≤ 3 min de la
--   hora de la hoja (la otra, el 8112, estaba a 4,8 km: error del registro); las salidas, a la hora en que se alejó.
--   El seguidor lee la tabla ubicaciones (cron sync_ubicaciones, un punto por bus cada minuto) y no llama a SONAR.
--
-- Qué cambia:
--   1. Cada registro de portería dice si el carro ENTRA o SALE (sentido), con lo que veía el GPS en ese momento (gps).
--   2. ENTRA → queda en los Casos del taller (la bitácora) para que el taller lo gestione (origen PORTERIA, llegada del
--      vigilante). Si ya estaba (la hoja o el taller lo registraron hace menos de 6 h) se junta con ese caso. Si figuraba
--      en el taller de antes y el GPS lo vio salir o lo despacharon a una ruta, ese caso viejo se cierra como «salió sin
--      registro de portería» a esa hora; si no hay cómo saberlo, el vigilante lo confirma.
--   3. SALE → cierra los casos abiertos del carro aunque el taller no lo haya gestionado (queda marcado «sin gestión del
--      taller» y en qué paso iba) y dice cuánto tiempo estuvo en el taller. Las incidencias del preoperacional que iban en
--      ese caso NO quedan atendidas si el taller no lo gestionó: vuelven a esperar al bus.
--   4. porteria_datos trae los carros que hay en el taller (con cuánto llevan y lo que ve el GPS), cuántos ve el GPS
--      adentro y los que pasaron por la puerta según el GPS sin que nadie los registrara.
--   5. La app de antes (v437) sigue funcionando igual: sin sentido, el registro no toca los casos del taller.
--
-- Todo UPDATE/DELETE lleva WHERE (safeupdate, sql/282). Las funciones nuevas: solo authenticated (nunca anon).

-- ==== BLOQUE 1: columnas nuevas del registro de portería
set lock_timeout = '5s';
alter table public.porteria_ingresos
  add column if not exists sentido text,
  add column if not exists gps jsonb,
  add column if not exists taller jsonb,
  add column if not exists caso_id bigint,
  add column if not exists km bigint,
  add column if not exists relato text;
alter table public.porteria_ingresos alter column ruta_id drop not null;   -- la ENTRADA no lleva ruta
do $do$ begin
  if not exists (select 1 from pg_constraint where conname = 'porteria_ingresos_sentido_check') then
    alter table public.porteria_ingresos add constraint porteria_ingresos_sentido_check check (sentido in ('ENTRADA', 'SALIDA'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'porteria_ingresos_ruta_check') then
    alter table public.porteria_ingresos add constraint porteria_ingresos_ruta_check check (sentido = 'ENTRADA' or ruta_id is not null);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'porteria_ingresos_caso_id_fkey') then
    alter table public.porteria_ingresos add constraint porteria_ingresos_caso_id_fkey
      foreign key (caso_id) references public.taller_casos(id) on delete set null;
  end if;
end $do$;
create index if not exists porteria_ingresos_movil on public.porteria_ingresos (movil, registrado_en desc);
comment on column public.porteria_ingresos.sentido is 'ENTRADA o SALIDA (sql/283). Null = registros de antes (la portería solo registraba la salida).';
comment on column public.porteria_ingresos.gps is 'Lo que veía el GPS al registrar y lo que proponía (sql/283).';
comment on column public.porteria_ingresos.taller is 'Qué pasó con los Casos del taller (sql/283): caso nuevo, juntado, cerrados, cuánto estuvo.';

-- ==== BLOQUE 2: el GPS en la puerta del taller
create table if not exists public.porteria_gps_config (
  id boolean primary key default true check (id),
  lat double precision not null,        -- donde se parquean los buses del taller (Cra 48 #39, Colón)
  lon double precision not null,
  r_adentro int not null,               -- a esta distancia o menos: adentro
  r_afuera int not null,                -- a esta distancia o más: afuera (entre las dos: la puerta, se queda como estaba)
  r_lejos int not null,                 -- un solo punto a esta distancia ya cuenta como salida
  vel_max int not null,                 -- un punto adentro a esta velocidad o menos ya cuenta como entrada
  iniciado_en timestamptz               -- la primera pasada solo anota dónde está cada bus (sin entradas ni salidas)
);
insert into public.porteria_gps_config (id, lat, lon, r_adentro, r_afuera, r_lejos, vel_max)
values (true, 6.23996, -75.57121, 30, 60, 150, 20) on conflict (id) do nothing;

create table if not exists public.porteria_gps_estado (
  mid text primary key,                 -- el GPS (SONAR mId); si le cambian el GPS al bus sale otro
  movil text,
  adentro boolean not null default false,
  desde timestamptz,                    -- hora del GPS en que entró o salió (null: ya estaba así cuando empezó)
  ult_gps timestamptz not null,
  ult_dist int, ult_vel int,
  cand text check (cand in ('ENTRADA', 'SALIDA')),   -- un primer punto que todavía no se confirma
  cand_en timestamptz, cand_dist int,
  actualizado timestamptz not null default now()
);
create table if not exists public.porteria_gps_pasos (
  id bigserial primary key,
  mid text not null, movil text,
  sentido text not null check (sentido in ('ENTRADA', 'SALIDA')),
  en timestamptz not null,              -- hora del GPS
  dist int, vel int, lat double precision, lon double precision,
  creado_en timestamptz not null default now()
);
create index if not exists porteria_gps_pasos_movil on public.porteria_gps_pasos (movil, en desc);
create index if not exists porteria_gps_pasos_en on public.porteria_gps_pasos (en);
alter table public.porteria_gps_config enable row level security;
alter table public.porteria_gps_estado enable row level security;
alter table public.porteria_gps_pasos enable row level security;
revoke all on public.porteria_gps_config, public.porteria_gps_estado, public.porteria_gps_pasos from public, anon, authenticated;
revoke all on sequence public.porteria_gps_pasos_id_seq from public, anon, authenticated;

-- El seguidor: cada minuto mira los puntos nuevos de ubicaciones cerca del taller (o de los buses que estaban adentro)
create or replace function public.porteria_gps_seguir()
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  k public.porteria_gps_config; r record; v_t timestamptz; v_dd int;
  v_ini boolean; n_vistos int := 0; n_pasos int := 0;
begin
  if not pg_try_advisory_xact_lock(hashtext('porteria_gps_seguir')) then return jsonb_build_object('ocupado', true); end if;
  select * into k from public.porteria_gps_config where id;
  if not found then return jsonb_build_object('sin_config', true); end if;
  v_ini := k.iniciado_en is null;

  for r in
    select u.mid, u.movil, u.latitude as lat, u.longitude as lon, coalesce(u.speed, 0) as vel, x.t, x.d,
           g.mid as g_mid, g.adentro, g.cand, g.cand_en, g.cand_dist
      from public.ubicaciones u
      cross join lateral (select (u.gps_gmt at time zone 'UTC') as t,
                                 round(public.distancia_m(u.latitude, u.longitude, k.lat, k.lon))::int as d) x
      left join public.porteria_gps_estado g on g.mid = u.mid
     where u.gps_gmt is not null and u.latitude is not null and u.longitude is not null
       and x.t > now() - interval '3 days'                       -- un GPS viejo no cuenta
       and (g.mid is null or x.t > g.ult_gps)                    -- solo puntos nuevos
       and (x.d <= k.r_afuera or g.adentro or g.cand is not null)
     order by u.mid
  loop
    n_vistos := n_vistos + 1;
    if r.g_mid is null then
      if v_ini then        -- primera pasada: solo dónde está (en la puerta cuenta adentro si está a ≤ 45 m)
        insert into public.porteria_gps_estado (mid, movil, adentro, desde, ult_gps, ult_dist, ult_vel)
        values (r.mid, r.movil, r.d <= 45, null, r.t, r.d, r.vel);
      elsif r.d <= k.r_adentro and r.vel <= k.vel_max then
        insert into public.porteria_gps_estado (mid, movil, adentro, desde, ult_gps, ult_dist, ult_vel)
        values (r.mid, r.movil, true, r.t, r.t, r.d, r.vel);
        insert into public.porteria_gps_pasos (mid, movil, sentido, en, dist, vel, lat, lon)
        values (r.mid, r.movil, 'ENTRADA', r.t, r.d, r.vel, r.lat, r.lon);
        n_pasos := n_pasos + 1;
      else
        insert into public.porteria_gps_estado (mid, movil, adentro, desde, ult_gps, ult_dist, ult_vel, cand, cand_en, cand_dist)
        values (r.mid, r.movil, false, null, r.t, r.d, r.vel,
                case when r.d <= k.r_adentro then 'ENTRADA' end, case when r.d <= k.r_adentro then r.t end,
                case when r.d <= k.r_adentro then r.d end);
      end if;
    elsif r.adentro then
      if r.d >= k.r_afuera and (r.d >= k.r_lejos or r.cand = 'SALIDA') then
        v_t := case when r.cand = 'SALIDA' then r.cand_en else r.t end;
        v_dd := case when r.cand = 'SALIDA' then r.cand_dist else r.d end;
        insert into public.porteria_gps_pasos (mid, movil, sentido, en, dist, vel, lat, lon)
        values (r.mid, r.movil, 'SALIDA', v_t, v_dd, r.vel, r.lat, r.lon);
        n_pasos := n_pasos + 1;
        update public.porteria_gps_estado
           set movil = r.movil, adentro = false, desde = v_t, cand = null, cand_en = null, cand_dist = null,
               ult_gps = r.t, ult_dist = r.d, ult_vel = r.vel, actualizado = now()
         where mid = r.mid;
      else
        update public.porteria_gps_estado
           set movil = r.movil, cand = case when r.d >= k.r_afuera then 'SALIDA' end,
               cand_en = case when r.d >= k.r_afuera then r.t end, cand_dist = case when r.d >= k.r_afuera then r.d end,
               ult_gps = r.t, ult_dist = r.d, ult_vel = r.vel, actualizado = now()
         where mid = r.mid;
      end if;
    else
      if r.d <= k.r_adentro and (r.vel <= k.vel_max or r.cand = 'ENTRADA') then
        v_t := case when r.cand = 'ENTRADA' then r.cand_en else r.t end;
        v_dd := case when r.cand = 'ENTRADA' then r.cand_dist else r.d end;
        insert into public.porteria_gps_pasos (mid, movil, sentido, en, dist, vel, lat, lon)
        values (r.mid, r.movil, 'ENTRADA', v_t, v_dd, r.vel, r.lat, r.lon);
        n_pasos := n_pasos + 1;
        update public.porteria_gps_estado
           set movil = r.movil, adentro = true, desde = v_t, cand = null, cand_en = null, cand_dist = null,
               ult_gps = r.t, ult_dist = r.d, ult_vel = r.vel, actualizado = now()
         where mid = r.mid;
      else
        update public.porteria_gps_estado
           set movil = r.movil, cand = case when r.d <= k.r_adentro then 'ENTRADA' end,
               cand_en = case when r.d <= k.r_adentro then r.t end, cand_dist = case when r.d <= k.r_adentro then r.d end,
               ult_gps = r.t, ult_dist = r.d, ult_vel = r.vel, actualizado = now()
         where mid = r.mid;
      end if;
    end if;
  end loop;
  if v_ini then update public.porteria_gps_config set iniciado_en = now() where id; end if;
  delete from public.porteria_gps_pasos where en < now() - interval '400 days';
  return jsonb_build_object('vistos', n_vistos, 'pasos', n_pasos, 'inicio', v_ini);
end $function$;
revoke all on function public.porteria_gps_seguir() from public, anon, authenticated;

-- Lo que ve el GPS de un bus ahora: distancia, hace cuánto, si está adentro, y su último paso por la puerta
create or replace function public._port_gps_bus(p_movil text)
returns jsonb language sql stable security definer set search_path to 'public' as $function$
  with k as (select * from public.porteria_gps_config where id),
  u as (select u.mid, u.speed, u.motor, u.latitude, u.longitude, (u.gps_gmt at time zone 'UTC') as t,
               round(public.distancia_m(u.latitude, u.longitude, k.lat, k.lon))::int as d
          from public.ubicaciones u cross join k
         where u.movil = btrim(p_movil) and u.gps_gmt is not null and u.latitude is not null and u.longitude is not null
         order by u.gps_gmt desc limit 1),
  x as (select u.*, g.desde, g.adentro as g_adentro,
               case when u.d >= k.r_lejos then false when u.d <= k.r_adentro then true
                    else coalesce(g.adentro, false) end as adentro
          from u cross join k left join public.porteria_gps_estado g on g.mid = u.mid),
  p as (select s.sentido, s.en from public.porteria_gps_pasos s where s.movil = btrim(p_movil) order by s.en desc limit 1)
  select coalesce(
    (select jsonb_build_object(
        'dist', x.d, 'en', x.t, 'min', greatest(0, floor(extract(epoch from now() - x.t) / 60))::int,
        'vel', x.speed, 'motor', x.motor, 'lat', x.latitude, 'lon', x.longitude,
        'adentro', x.adentro, 'desde', case when x.g_adentro = x.adentro then x.desde end,
        'zona', case when now() - x.t > interval '3 days' then 'VIEJO'
                     when x.adentro then 'ADENTRO'
                     when x.d < k.r_afuera then 'PUERTA'
                     when x.d < 1000 then 'AFUERA' else 'LEJOS' end,
        'paso', (select jsonb_build_object('sentido', p.sentido, 'en', p.en) from p))
       from x cross join k),
    jsonb_build_object('zona', 'SIN_GPS', 'paso', (select jsonb_build_object('sentido', p.sentido, 'en', p.en) from p)));
$function$;
revoke all on function public._port_gps_bus(text) from public, anon, authenticated;

-- Lo que la pantalla necesita del carro elegido: el GPS, qué propone (entra o sale) y si está en el taller
create or replace function public._port_gps_info(p_movil text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare
  g jsonb := public._port_gps_bus(p_movil);
  v_z text := g->>'zona'; v_min int := nullif(g->>'min', '')::int;
  v_ps text := g->'paso'->>'sentido'; v_pe timestamptz := nullif(g->'paso'->>'en', '')::timestamptz;
  v_s text; v_por text; v_alerta text; t record; u record;
begin
  -- el caso abierto más viejo del carro (desde cuándo está en el taller) y cuántos hay
  select x.id, x.llegada_en, x.origen, x.etapa, x.n, x.listo into t
    from (select c.id, c.llegada_en, c.origen, public._tcaso_etapa(c) as etapa, count(*) over () as n, c.listo is not null as listo
            from public.taller_casos c where c.movil = btrim(p_movil) and c.salida_en is null
           order by c.llegada_en, c.id limit 1) x;
  -- el último registro de portería del carro (con sentido)
  select i.sentido, i.registrado_en into u from public.porteria_ingresos i
   where i.movil = btrim(p_movil) and i.anulado_en is null and i.sentido is not null
   order by i.registrado_en desc, i.id desc limit 1;

  if v_pe > now() - interval '30 minutes' and not exists (
       select 1 from public.porteria_ingresos i where i.movil = btrim(p_movil) and i.anulado_en is null
          and i.sentido = v_ps and i.registrado_en >= v_pe - interval '30 minutes') then
    v_s := v_ps; v_por := 'GPS';            -- el GPS lo acaba de ver pasar por la puerta y nadie lo ha registrado
  elsif v_z = 'ADENTRO' then v_s := 'SALIDA'; v_por := 'GPS';
  elsif v_z in ('PUERTA', 'AFUERA') and v_min <= 180 then v_s := 'ENTRADA'; v_por := 'GPS';
  elsif v_z = 'LEJOS' and v_min <= 30 then v_s := 'ENTRADA'; v_por := 'GPS'; v_alerta := 'LEJOS';
  elsif t.id is not null then v_s := 'SALIDA'; v_por := 'TALLER';
  elsif u.sentido = 'ENTRADA' then v_s := 'SALIDA'; v_por := 'PORTERIA';
  else v_s := 'ENTRADA'; v_por := null;
  end if;
  -- figura en el taller pero el GPS lo ve lejos hace poco: el caso se quedó abierto (salió sin registro)
  if v_alerta is null and t.id is not null and v_z in ('AFUERA', 'LEJOS') and v_min <= 30 then v_alerta := 'CASO_AFUERA'; end if;

  return jsonb_build_object('gps', g, 'sugerido', v_s, 'por', v_por, 'alerta', v_alerta,
    'taller', case when t.id is not null then jsonb_build_object('id', t.id, 'desde', t.llegada_en, 'origen', t.origen,
                'etapa', t.etapa, 'casos', t.n, 'listo', t.listo) end,
    'ult', case when u.sentido is not null then jsonb_build_object('sentido', u.sentido, 'en', u.registrado_en) end);
end $function$;
revoke all on function public._port_gps_info(text) from public, anon, authenticated;

-- Para la pantalla: al escoger el carro
create or replace function public.porteria_gps(p_vehiculo_id bigint)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare v_movil text;
begin
  if not public._porteria_ok() then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede registrar en portería.');
  end if;
  select btrim(numero) into v_movil from public.vehiculos where id = p_vehiculo_id;
  if v_movil is null then return jsonb_build_object('ok', false, 'error', 'No se encontró ese carro.'); end if;
  return jsonb_build_object('ok', true, 'movil', v_movil) || public._port_gps_info(v_movil);
end $function$;
revoke all on function public.porteria_gps(bigint) from public, anon;
grant execute on function public.porteria_gps(bigint) to authenticated;

-- ==== BLOQUE 3: las incidencias del preoperacional cuando el bus sale SIN que el taller lo gestionara
-- (antes: al salir quedaban «Atendida en el taller». Si el taller no lo dejó listo, no se atendió: vuelve a esperar al bus.
--  Y si se anula la salida y el caso se vuelve a abrir, se vuelven a juntar con él.)
create or replace function public._tpreop_caso_trg()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if tg_op = 'INSERT' then
    if new.salida_en is null then
      update public.taller_preop t set caso_id = new.id, pegada_en = now()
       where t.decision = 'AL_TALLER' and t.caso_id is null and t.cerrada_en is null
         and public._tpreop_bus(t.movil) = public._tpreop_bus(new.movil)
         and exists (select 1 from public.preoperacionales p where p.id = t.preop_id and p.estado = 'PENDIENTE');
    end if;
  elsif old.salida_en is not null and new.salida_en is null then
    -- se anuló la salida y el caso se volvió a abrir (sql/283): las incidencias que esperan al bus se juntan otra vez
    update public.taller_preop t set caso_id = new.id, pegada_en = now()
     where t.decision = 'AL_TALLER' and t.caso_id is null and t.cerrada_en is null
       and public._tpreop_bus(t.movil) = public._tpreop_bus(new.movil)
       and exists (select 1 from public.preoperacionales p where p.id = t.preop_id and p.estado = 'PENDIENTE');
  elsif old.salida_en is null and new.salida_en is not null then
    if new.listo is null then
      -- salió por portería sin que el taller lo dejara listo (sql/283): la incidencia sigue esperando
      update public.taller_preop set caso_id = null, pegada_en = null where caso_id = new.id and cerrada_en is null;
    else
      update public.preoperacionales p
         set estado = 'ATENDIDO',
             atendido_por = left(coalesce(new.listo->>'nombre', new.diag->>'nombre', 'Taller'), 120),
             comentarios_taller = left('Atendida en el taller (caso ' || new.id || coalesce(', ' || new.ot_numero, '') || ')'
                                       || coalesce(': ' || nullif(btrim(new.diagnostico), ''), '') || '.', 1000),
             atendido_en = new.salida_en
        from public.taller_preop t
       where t.caso_id = new.id and t.cerrada_en is null and p.id = t.preop_id and p.estado = 'PENDIENTE';
      update public.taller_preop set cerrada_en = now() where caso_id = new.id and cerrada_en is null;
    end if;
  end if;
  return null;
end $function$;
-- el disparador de la salida ya es «after update of salida_en»: también ve cuando se vuelve a abrir.

-- ==== BLOQUE 4: registrar ENTRADA o SALIDA
drop function if exists public.porteria_registrar(bigint, text, bigint, bigint, bigint, text, double precision, double precision, double precision, text);
create or replace function public.porteria_registrar(
  p_vehiculo_id bigint, p_cedula text, p_perfil_id bigint, p_ruta_id bigint, p_ruta_sugerida_id bigint, p_foto_path text,
  p_lat double precision default null, p_lon double precision default null, p_precision double precision default null,
  p_carnet text default null, p_sentido text default null, p_km bigint default null, p_relato text default null,
  p_confirmar boolean default false)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_uid uuid := auth.uid();
  v_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
  v_vig text; v_movil text; v_placa text; v_ced text; v_como text;
  v_nombre text; v_activo boolean; v_cond bigint; v_ruta text; v_ruta_id bigint;
  v_dup record; v_ing bigint; k record;
  v_sent text; v_rel text; v_info jsonb; v_caso bigint; v_taller jsonb := null; v_firma jsonb;
  v_n int := 0; v_ult timestamptz; v_ev timestamptz; v_ev2 timestamptz; v_fuente text; v_desde timestamptz;
  v_sin boolean; v_etapa text; v_ids bigint[];
begin
  if not public._porteria_ok() then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede registrar en portería.');
  end if;
  -- la app de antes (v437) no manda el sentido: hace lo de siempre y no toca los casos del taller
  if p_sentido is not null then
    v_sent := upper(btrim(p_sentido));
    if v_sent not in ('ENTRADA', 'SALIDA') then
      return jsonb_build_object('ok', false, 'error', 'Elige si el carro entra o sale.');
    end if;
  end if;
  select nombre into v_vig from public.perfiles where id = v_uid;

  -- el carro: activo en el parque
  select btrim(v.numero), coalesce(nullif(btrim(pa.placa), ''), v.placa) into v_movil, v_placa
    from public.vehiculos v join public.parque_automotor pa on btrim(pa.numero_interno) = btrim(v.numero)
   where v.id = p_vehiculo_id and pa.estado = 'Activo'
   limit 1;
  if v_movil is null then
    return jsonb_build_object('ok', false, 'error', 'Ese carro no está activo en el parque automotor.');
  end if;

  -- el conductor: por el carnet (la base lo vuelve a buscar), por cédula o de la lista (id del perfil).
  -- La cédula nunca vuelve a la pantalla.
  if nullif(btrim(coalesce(p_carnet, '')), '') is not null then
    select * into k from public._tport_por_carnet(p_carnet);
    if k.o_varios or k.o_ced is null then
      return jsonb_build_object('ok', false, 'error', 'No se reconoció el carnet del conductor. Léelo otra vez o búscalo por la cédula.');
    end if;
    v_ced := k.o_ced; v_como := 'CARNET';
  elsif nullif(regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g'), '') is not null then
    v_ced := regexp_replace(p_cedula, '\D', '', 'g'); v_como := 'CEDULA';
  elsif p_perfil_id is not null then
    select regexp_replace(pf.cedula, '\D', '', 'g') into v_ced from public.perfilsociodemografico pf
     where pf.id = p_perfil_id and pf.estado = 'ACTIVO' and pf.cargo = 'CONDUCTOR';
    v_como := 'LISTA';
  end if;
  if v_ced is null then
    return jsonb_build_object('ok', false, 'error', 'Falta el conductor: escanea el carnet, escribe la cédula o elígelo de la lista.');
  end if;
  select c.nombre, c.perfil_activo into v_nombre, v_activo from public._porteria_por_cedula(v_ced) c;
  if v_nombre is null then
    return jsonb_build_object('ok', false, 'error', 'No encontramos ese conductor entre los conductores.');
  end if;

  -- la ruta: la pide la SALIDA (y los registros de antes); la ENTRADA no
  select id, nombre into v_ruta_id, v_ruta from public.rutas where id = p_ruta_id;
  if v_ruta is null and coalesce(v_sent, 'SALIDA') = 'SALIDA' then
    return jsonb_build_object('ok', false, 'error', 'Elige la ruta.');
  end if;

  if p_km is not null and (p_km < 1 or p_km > 2000000) then
    return jsonb_build_object('ok', false, 'error', 'Revisa el kilometraje.');
  end if;
  v_rel := nullif(regexp_replace(btrim(coalesce(p_relato, '')), '\s+', ' ', 'g'), '');
  if length(v_rel) > 1000 then
    return jsonb_build_object('ok', false, 'error', 'Lo que le pasa al carro es muy largo (máximo 1.000 letras).');
  end if;

  -- la foto: tiene que estar subida por esta misma cuenta, en su carpeta
  if coalesce(p_foto_path, '') = '' or split_part(p_foto_path, '/', 1) <> v_uid::text
     or not exists (select 1 from storage.objects o where o.bucket_id = 'porteria' and o.name = p_foto_path and o.owner = v_uid) then
    return jsonb_build_object('ok', false, 'error', 'Falta la foto del conductor.');
  end if;

  -- doble toque: el mismo carro con el mismo conductor y el mismo sentido hace menos de 10 min → ya quedó
  select i.id, i.taller into v_dup from public.porteria_ingresos i
   where i.vehiculo_id = p_vehiculo_id and i.fecha = v_hoy and i.anulado_en is null
     and coalesce(i.sentido, 'SALIDA') = coalesce(v_sent, 'SALIDA')
     and public._nom_cmp(i.conductor_nombre) = public._nom_cmp(v_nombre)
     and i.registrado_en > now() - interval '10 minutes'
   order by i.registrado_en desc limit 1;
  if v_dup.id is not null then
    return jsonb_build_object('ok', true, 'repetido', true, 'id', v_dup.id, 'sentido', v_sent, 'taller', v_dup.taller,
                              'movil', v_movil, 'conductor', v_nombre, 'ruta', v_ruta, 'perfil_activo', v_activo);
  end if;

  if v_sent is not null then
    perform pg_advisory_xact_lock(hashtext('taller_casos_bus:' || v_movil));   -- = tport_llegada
    v_info := public._port_gps_info(v_movil);
    if v_sent = 'ENTRADA' then
      select max(c.llegada_en), count(*) into v_ult, v_n from public.taller_casos c where c.movil = v_movil and c.salida_en is null;
      if v_n > 0 and v_ult < now() - interval '6 hours' then
        -- figuraba en el taller de antes: ¿hay cómo saber que salió? el GPS lo vio salir, o lo despacharon a una ruta
        select min(p.en) into v_ev from public.porteria_gps_pasos p
         where p.movil = v_movil and p.sentido = 'SALIDA' and p.en > v_ult;
        if v_ev is not null then v_fuente := 'GPS'; end if;
        select min(d.despachado_en) into v_ev2 from public.despachos d
         where d.vehiculo_id = p_vehiculo_id and d.fecha >= (v_ult at time zone 'America/Bogota')::date
           and d.despachado_en > v_ult and d.sonar_regid is not null and d.estado is null;
        if v_ev2 is not null and (v_ev is null or v_ev2 < v_ev) then v_ev := v_ev2; v_fuente := 'DESPACHO'; end if;
        if v_ev is null and not coalesce(p_confirmar, false) then
          select min(c.llegada_en) into v_desde from public.taller_casos c where c.movil = v_movil and c.salida_en is null;
          return jsonb_build_object('ok', false, 'confirmar', true, 'movil', v_movil, 'desde', v_desde,
            'error', format('El carro %s figura en el taller desde el %s y no hay registro de que haya salido. '
                            'Si de verdad está entrando, confirma: ese caso se cierra como «salió sin registro» y se abre uno nuevo.',
                            v_movil, to_char(v_desde at time zone 'America/Bogota', 'DD/MM "a las" FMHH12:MI ')
                                     || case when extract(hour from v_desde at time zone 'America/Bogota') < 12 then 'a. m.' else 'p. m.' end));
        end if;
        v_fuente := coalesce(v_fuente, 'VIGILANTE');
      end if;
    end if;
  end if;

  -- el conductor en la tabla de conductores (por nombre de SONAR), como antes; el registro lo guarda
  select id into v_cond from public.conductores where public._nom_cmp(nombre) = public._nom_cmp(v_nombre) order by id limit 1;
  if v_cond is null then
    insert into public.conductores (nombre) values (v_nombre)
      on conflict (nombre) do update set nombre = excluded.nombre returning id into v_cond;
  end if;

  -- 22/12/2026: la portería YA NO abre el Resumen (el usuario: «no tiene que abrir en la hoja de resumen»).
  insert into public.porteria_ingresos (fecha, vehiculo_id, movil, conductor_id, conductor_nombre, identificado_por, perfil_activo,
                                        ruta_id, ruta_sugerida_id, resumen_id, foto_path, lat, lon, precision_m,
                                        vigilante_uid, vigilante_email, vigilante_nombre, sentido, gps, km, relato)
  values (v_hoy, p_vehiculo_id, v_movil, v_cond, v_nombre, v_como, v_activo, v_ruta_id, p_ruta_sugerida_id, null, p_foto_path,
          p_lat, p_lon, p_precision, v_uid, v_email, v_vig, v_sent, v_info, p_km, v_rel)
  returning id into v_ing;

  if v_sent is not null then
    v_firma := public._tcaso_firma() || jsonb_build_object('vigilante', true, 'registro', v_ing, 'conductor_por', v_como);
  end if;

  if v_sent = 'ENTRADA' then
    if v_n > 0 and v_ult >= now() - interval '6 hours' then
      -- es la misma llegada: la hoja o el taller ya lo tienen
      select c.id into v_caso from public.taller_casos c where c.movil = v_movil and c.salida_en is null
       order by c.llegada_en desc, c.id desc limit 1;
      v_taller := jsonb_build_object('caso', v_caso, 'ya_estaba', true, 'desde', v_ult);
    else
      if v_n > 0 then
        update public.taller_casos c
           set salida_en = greatest(c.llegada_en, coalesce(v_ev, now())),
               salida = (v_firma - 'conductor_por') || jsonb_build_object('sin_registro', true, 'fuente', v_fuente,
                          'sin_gestion', c.listo is null, 'etapa', public._tcaso_etapa(c)),
               salida_obs = case v_fuente when 'GPS' then 'Salió sin registro de portería: el GPS lo vio salir.'
                                          when 'DESPACHO' then 'Salió sin registro de portería: lo despacharon a una ruta.'
                                          else 'Salió sin registro de portería: el vigilante registró que entró otra vez.' end,
               actualizado_en = now()
         where c.movil = v_movil and c.salida_en is null;
        get diagnostics v_n = row_count;
      end if;
      insert into public.taller_casos (origen, movil, placa, conductor, conductor_cedula, km, relato, fotos, llegada_en, llegada)
      values ('PORTERIA', v_movil, v_placa, v_nombre, v_ced, p_km, v_rel, 0, now(), v_firma)
      returning id into v_caso;
      v_taller := jsonb_build_object('caso', v_caso, 'nuevo', true, 'cerrados', v_n, 'fuente', v_fuente, 'salio_en', v_ev);
    end if;
    update public.porteria_ingresos set caso_id = v_caso, taller = v_taller where id = v_ing;

  elsif v_sent = 'SALIDA' then
    -- sale: se cierran TODOS los casos abiertos del carro, aunque el taller no lo haya gestionado
    select min(c.llegada_en), count(*), bool_or(c.listo is null), array_agg(c.id order by c.llegada_en, c.id)
      into v_desde, v_n, v_sin, v_ids
      from public.taller_casos c where c.movil = v_movil and c.salida_en is null;
    if v_n > 0 then
      select public._tcaso_etapa(c) into v_etapa from public.taller_casos c where c.id = v_ids[1];
      update public.taller_casos c
         set salida_en = now(), salida_conductor = v_nombre, salida_cedula = v_ced,
             salida_km = case when p_km is not null and p_km >= coalesce(c.km, 0) then p_km end,
             salida = v_firma || jsonb_build_object('sin_gestion', c.listo is null, 'etapa', public._tcaso_etapa(c)),
             actualizado_en = now()
       where c.movil = v_movil and c.salida_en is null;
      v_taller := jsonb_build_object('casos', v_n, 'ids', to_jsonb(v_ids), 'desde', v_desde, 'hasta', now(),
                                     'sin_gestion', v_sin, 'etapa', v_etapa);
      v_caso := v_ids[1];
    else
      -- no estaba en la bitácora: lo que diga el GPS (desde cuándo lo veía adentro)
      v_taller := jsonb_build_object('casos', 0, 'gps_desde', case when (v_info->'gps'->>'adentro')::boolean then v_info->'gps'->'desde' end);
    end if;
    update public.porteria_ingresos set caso_id = v_caso, taller = v_taller where id = v_ing;
  end if;

  return jsonb_build_object('ok', true, 'id', v_ing, 'sentido', v_sent, 'movil', v_movil, 'conductor', v_nombre,
                            'ruta', v_ruta, 'perfil_activo', v_activo, 'identificado_por', v_como,
                            'taller', v_taller, 'gps', v_info);
end $function$;
revoke all on function public.porteria_registrar(bigint, text, bigint, bigint, bigint, text, double precision, double precision, double precision, text, text, bigint, text, boolean) from public, anon;
grant execute on function public.porteria_registrar(bigint, text, bigint, bigint, bigint, text, double precision, double precision, double precision, text, text, bigint, text, boolean) to authenticated;

-- ==== BLOQUE 5: anular (deshace lo que el registro hizo en los casos del taller)
create or replace function public.porteria_anular(p_id bigint, p_motivo text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  i record; r record; c public.taller_casos;
  v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  if not public._porteria_ok() then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede registrar en portería.');
  end if;
  if length(btrim(coalesce(p_motivo, ''))) < 4 then
    return jsonb_build_object('ok', false, 'error', 'Escribe por qué se anula.');
  end if;
  select * into i from public.porteria_ingresos where id = p_id for update;
  if not found or i.anulado_en is not null then
    return jsonb_build_object('ok', false, 'error', 'Ese registro no existe o ya está anulado.');
  end if;
  if not public.es_admin() and (i.vigilante_uid <> auth.uid() or i.fecha <> v_hoy) then
    return jsonb_build_object('ok', false, 'error', 'Solo puedes anular tus registros de hoy.');
  end if;
  select * into r from public.resumen where id = i.resumen_id;
  if found and (r.estado <> 'Abierto' or r.viajes is not null or r.conductor_id is distinct from i.conductor_id
                or r.vehiculo_id is distinct from i.vehiculo_id) then
    return jsonb_build_object('ok', false, 'error', 'El despachador ya trabajó ese Resumen: pídele que lo corrija él.');
  end if;

  if i.sentido is not null then
    perform pg_advisory_xact_lock(hashtext('taller_casos_bus:' || i.movil));
    if exists (select 1 from public.porteria_ingresos x
                where x.movil = i.movil and x.id <> i.id and x.anulado_en is null and x.sentido is not null
                  and (x.registrado_en, x.id) > (i.registrado_en, i.id)) then
      return jsonb_build_object('ok', false, 'error', 'Después de este hay otro registro del mismo carro: anula primero el más reciente.');
    end if;
    if i.sentido = 'ENTRADA' and i.caso_id is not null then
      select * into c from public.taller_casos where id = i.caso_id for update;
      if found and (c.llegada->>'registro') = i.id::text then     -- el caso lo abrió este registro
        if c.diag is not null or c.ot is not null or c.listo is not null or c.bit_key is not null or c.salida_en is not null
           or jsonb_array_length(coalesce(c.historial, '[]'::jsonb)) > 0 then
          return jsonb_build_object('ok', false, 'error',
            format('El taller ya trabajó el caso %s de este carro: pídele al jefe de mantenimiento que lo corrija.', c.id));
        end if;
        update public.taller_preop set caso_id = null, pegada_en = null where caso_id = c.id;
        delete from public.taller_casos where id = c.id;
      end if;
    end if;
    -- lo que este registro cerró (la salida, o los casos viejos que cerró una entrada) se vuelve a abrir
    update public.taller_casos
       set salida_en = null, salida = null, salida_conductor = null, salida_cedula = null, salida_km = null, salida_obs = null,
           actualizado_en = now()
     where salida_en is not null and (salida->>'vigilante') = 'true' and (salida->>'registro') = i.id::text;
  end if;

  update public.porteria_ingresos
     set anulado_en = now(), anulado_por = lower(coalesce(auth.jwt() ->> 'email', '')), anulado_motivo = btrim(p_motivo)
   where id = p_id;
  if i.resumen_id is not null then delete from public.resumen where id = i.resumen_id; end if;
  return jsonb_build_object('ok', true);
end $function$;

-- ==== BLOQUE 6: lo que la pantalla muestra (registros del día, carros en el taller, GPS)
create or replace function public._porteria_registros(p_fecha date, p_completo boolean)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', i.id, 'hora', to_char(i.registrado_en at time zone 'America/Bogota', 'HH24:MI'), 'en', i.registrado_en,
           'movil', i.movil, 'conductor', i.conductor_nombre, 'ruta', ru.nombre, 'perfil_activo', i.perfil_activo,
           'identificado_por', i.identificado_por, 'vigilante', coalesce(i.vigilante_nombre, i.vigilante_email),
           'mio', i.vigilante_uid = auth.uid(),
           'anulado', i.anulado_en is not null, 'anulado_motivo', i.anulado_motivo,
           'resumen_estado', r.estado, 'viajes', r.viajes,
           'sentido', i.sentido, 'caso_id', i.caso_id, 'taller', i.taller,
           'gps_sug', i.gps->>'sugerido', 'gps_por', i.gps->>'por', 'gps_alerta', i.gps->>'alerta',
           'gps_zona', i.gps->'gps'->>'zona', 'gps_dist', i.gps->'gps'->'dist',
           'gps_paso', (select jsonb_build_object('sentido', p.sentido, 'en', p.en,
                                                  'hora', to_char(p.en at time zone 'America/Bogota', 'HH24:MI'))
                          from public.porteria_gps_pasos p
                         where p.movil = i.movil and p.en between i.registrado_en - interval '60 minutes' and i.registrado_en + interval '60 minutes'
                         order by (p.sentido = coalesce(i.sentido, 'SALIDA')) desc, abs(extract(epoch from p.en - i.registrado_en)) limit 1))
           || case when p_completo then jsonb_build_object(
                'foto_path', i.foto_path, 'lat', i.lat, 'lon', i.lon, 'precision_m', round(i.precision_m),
                'ruta_sugerida', rs.nombre, 'cambio_ruta', i.ruta_sugerida_id is distinct from i.ruta_id and i.sentido is distinct from 'ENTRADA',
                'resumen_id', i.resumen_id, 'anulado_por', i.anulado_por,
                'conductor_resumen', kr.nombre, 'cambio_conductor', r.conductor_id is distinct from i.conductor_id,
                'km', i.km, 'relato', i.relato, 'gps_min', i.gps->'gps'->'min')
              else '{}'::jsonb end
           order by i.registrado_en desc), '[]'::jsonb)
    from public.porteria_ingresos i
    left join public.rutas ru on ru.id = i.ruta_id
    left join public.rutas rs on rs.id = i.ruta_sugerida_id
    left join public.resumen r on r.id = i.resumen_id
    left join public.conductores kr on kr.id = r.conductor_id
   where i.fecha = p_fecha;
$function$;
revoke all on function public._porteria_registros(date, boolean) from public, anon, authenticated;

-- Los pasos por la puerta que vio el GPS en el día, con el registro de portería que les corresponde (o ninguno)
create or replace function public._porteria_pasos(p_fecha date)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'movil', p.movil, 'sentido', p.sentido, 'en', p.en,
           'hora', to_char(p.en at time zone 'America/Bogota', 'HH24:MI'), 'dist', p.dist, 'vehiculo_id', v.id,
           'registro', reg.id, 'registro_hora', reg.hora) order by p.en desc), '[]'::jsonb)
    from public.porteria_gps_pasos p
    left join lateral (select x.id from public.vehiculos x where btrim(x.numero) = p.movil order by x.id limit 1) v on true
    left join lateral (select i.id, to_char(i.registrado_en at time zone 'America/Bogota', 'HH24:MI') as hora
                         from public.porteria_ingresos i
                        where i.movil = p.movil and i.anulado_en is null and (i.sentido is null or i.sentido = p.sentido)
                          and i.registrado_en between p.en - interval '30 minutes' and p.en + interval '60 minutes'
                        order by abs(extract(epoch from i.registrado_en - p.en)) limit 1) reg on true
   where p.en >= (p_fecha::timestamp at time zone 'America/Bogota')
     and p.en < ((p_fecha + 1)::timestamp at time zone 'America/Bogota');
$function$;
revoke all on function public._porteria_pasos(date) from public, anon, authenticated;

-- Los carros que hay en el taller (casos abiertos), uno por carro, con desde cuándo y lo que ve el GPS
create or replace function public._porteria_taller()
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'movil', x.movil, 'placa', x.placa, 'desde', x.llegada_en,
           'origen', x.origen, 'etapa', x.etapa, 'casos', x.n, 'vigilante', x.vigilante,
           'vehiculo_id', (select v.id from public.vehiculos v where btrim(v.numero) = x.movil order by v.id limit 1),
           'gps', public._port_gps_bus(x.movil)) order by x.llegada_en), '[]'::jsonb)
    from (select distinct on (c.movil) c.id, c.movil, c.placa, c.llegada_en, c.origen, public._tcaso_etapa(c) as etapa,
                 count(*) over (partition by c.movil) as n, (c.llegada->>'vigilante') = 'true' as vigilante
            from public.taller_casos c where c.salida_en is null
           order by c.movil, c.llegada_en, c.id) x;
$function$;
revoke all on function public._porteria_taller() from public, anon, authenticated;

create or replace function public.porteria_datos()
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
declare
  v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  if not public._porteria_ok() then
    return jsonb_build_object('ok', false, 'error', 'Esta cuenta no puede registrar en portería.');
  end if;
  return jsonb_build_object('ok', true, 'v', 283, 'hoy', v_hoy,
    'ahora', to_char(now() at time zone 'America/Bogota', 'HH24:MI'),
    -- los carros ACTIVOS del parque, con la ruta del parque (o la del último Resumen), su último registro de hoy
    -- y si están en el taller
    'buses', (select coalesce(jsonb_agg(jsonb_build_object(
                 'id', v.id, 'numero', btrim(v.numero), 'placa', coalesce(nullif(btrim(pa.placa), ''), v.placa),
                 'ruta_id', coalesce(pr.id, ult.ruta_id),
                 'ruta_de', case when pr.id is not null then 'PARQUE' when ult.ruta_id is not null then 'RESUMEN' end,
                 'ruta_parque', nullif(btrim(pa.ruta), ''),
                 'salio', (select jsonb_build_object('hora', to_char(i.registrado_en at time zone 'America/Bogota', 'HH24:MI'),
                                                     'conductor', i.conductor_nombre, 'sentido', i.sentido)
                             from public.porteria_ingresos i
                            where i.vehiculo_id = v.id and i.fecha = v_hoy and i.anulado_en is null
                            order by i.registrado_en desc, i.id desc limit 1),
                 'en_taller', (select min(c.llegada_en) from public.taller_casos c where c.movil = btrim(v.numero) and c.salida_en is null))
               order by btrim(v.numero)), '[]'::jsonb)
                from public.parque_automotor pa
                join public.vehiculos v on btrim(v.numero) = btrim(pa.numero_interno)
                left join lateral (select r.ruta_id from public.resumen r
                                    where r.vehiculo_id = v.id and r.fecha between v_hoy - 30 and v_hoy and r.ruta_id is not null
                                    order by r.fecha desc, r.created_at desc limit 1) ult on true
                -- hay rutas con el nombre repetido: una sola, o el carro sale dos veces en la lista
                left join lateral (select x.id from public.rutas x where lower(btrim(x.nombre)) = lower(btrim(pa.ruta))
                                    order by x.id limit 1) pr on true
               where pa.estado = 'Activo'),
    -- los conductores ACTIVOS de Gestión Humana, con el nombre de SONAR (el del Resumen). Sin cédula.
    'conductores', (select coalesce(jsonb_agg(jsonb_build_object('k', x.id, 'n', x.nombre) order by x.nombre), '[]'::jsonb)
                      from (select pf.id,
                                   coalesce((select btrim(c.nombre) from public.conductores_sonar c
                                              where regexp_replace(coalesce(c.cedula, ''), '\D', '', 'g') = regexp_replace(pf.cedula, '\D', '', 'g')
                                                and nullif(btrim(c.nombre), '') is not null
                                              order by (c.status = 'ENABLED') desc, c.sincronizado_en desc nulls last limit 1),
                                            btrim(pf.nombre)) nombre
                              from public.perfilsociodemografico pf
                             where pf.estado = 'ACTIVO' and pf.cargo = 'CONDUCTOR') x),
    'rutas', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'nombre', nombre) order by nombre), '[]'::jsonb) from public.rutas),
    'hoy_registros', public._porteria_registros(v_hoy, false),
    -- 🔧 los carros que hay en el taller (sql/283)
    'taller', public._porteria_taller(),
    -- 📍 lo que ve el GPS: cuántos adentro (y cuáles no están en la bitácora) y los pasos de hoy sin registro
    'gps', (select jsonb_build_object('iniciado', (select iniciado_en from public.porteria_gps_config where id),
                     'adentro', count(distinct y.movil),
                     'sin_caso', coalesce(jsonb_agg(distinct jsonb_build_object('movil', y.movil, 'desde', y.desde)) filter (where not y.con_caso), '[]'::jsonb))
              from (select g.movil, g.desde,
                           exists (select 1 from public.taller_casos c where c.movil = g.movil and c.salida_en is null) as con_caso
                      from public.porteria_gps_estado g
                     where g.adentro and g.movil is not null and g.ult_gps > now() - interval '3 days'
                       and exists (select 1 from public.parque_automotor pa where btrim(pa.numero_interno) = g.movil and pa.estado = 'Activo')) y),
    'pasos', (select coalesce(jsonb_agg(p.v order by p.v->>'en' desc), '[]'::jsonb)
                from jsonb_array_elements(public._porteria_pasos(v_hoy)) as p(v) where p.v->'registro' = 'null'::jsonb));
end $function$;

create or replace function public.porteria_listar(p_fecha date)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
begin
  if not public.es_admin() then
    return jsonb_build_object('ok', false, 'error', 'Solo administración.');
  end if;
  return jsonb_build_object('ok', true, 'fecha', p_fecha, 'registros', public._porteria_registros(p_fecha, true),
    -- cuántos Resumen se abrieron ese día y cuántos por portería
    'resumen_dia', (select count(*) from public.resumen where fecha = p_fecha),
    'resumen_porteria', (select count(*) from public.resumen where fecha = p_fecha and abierto_por like 'Portería%'),
    -- 📍 los pasos por la puerta que vio el GPS ese día (con su registro o sin él) y los carros en el taller hoy (sql/283)
    'pasos', public._porteria_pasos(p_fecha),
    'taller', public._porteria_taller());
end $function$;

-- ==== BLOQUE 7: los Casos del taller muestran lo del vigilante y lo del GPS (se cambia sobre la definición VIVA)
do $do$
declare d text; a text := E'''etapa'', public._tcaso_etapa(c));';
begin
  d := pg_get_functiondef('public._tcaso_json(public.taller_casos)'::regprocedure);
  if position('sql/283' in d) > 0 then return; end if;   -- ya estaba
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then
    raise exception '_tcaso_json cambió: no se encontró una sola vez «%»', a;
  end if;
  execute replace(d, a, E'''etapa'', public._tcaso_etapa(c))\n'
    || E'  -- lo del vigilante en la portería y lo que ve el GPS mientras está en el taller (sql/283)\n'
    || E'  || jsonb_build_object(''porteria'', jsonb_build_object(\n'
    || E'       ''llegada'', (c.llegada->>''vigilante'') = ''true'', ''salida'', (c.salida->>''vigilante'') = ''true'',\n'
    || E'       ''sin_gestion'', (c.salida->>''sin_gestion'') = ''true'', ''sin_registro'', (c.salida->>''sin_registro'') = ''true'',\n'
    || E'       ''fuente'', c.salida->>''fuente'', ''etapa_salida'', c.salida->>''etapa''),\n'
    || E'     ''gps'', case when c.salida_en is null then public._port_gps_bus(c.movil) end);');
end $do$;

-- ==== BLOQUE 8: el cron del seguidor (cada minuto, después de sync_ubicaciones)
select cron.schedule('porteria-gps', '* * * * *', 'select public.porteria_gps_seguir();');
notify pgrst, 'reload schema';

-- ==== COMPROBACIÓN (solo lee)
-- select public.porteria_gps_seguir();   -- la primera pasada: inicio = true, sin pasos
-- select * from public.porteria_gps_estado where adentro order by movil;
-- select * from public.porteria_gps_pasos order by en desc limit 20;
