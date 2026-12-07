-- 234) 🔔 AVISOS EN TIEMPO REAL A PERSONAS ESPECÍFICAS DENTRO DE LA APP
--
-- Cada persona tiene su bandeja de avisos. Llegan por el LATIDO que la app ya manda cada 12 s (heartbeat):
-- el latido devuelve cuántos avisos sin leer tiene y el número del último, y la app trae solo los nuevos.
-- Así no hace falta ningún servidor ni conexión nueva, y el aviso llega en 12 s como máximo.
--
-- Por ahora SOLO ADMINISTRACIÓN manda avisos (para probar); los recibe cualquier cuenta activa.
-- Nadie toca la tabla directamente: todo pasa por funciones que validan quién es (como la 🎓, sql/232).
-- Se aplica por bloques `-- @@` (cada uno en su propia transacción con lock_timeout).

-- @@ 1) La bandeja ----------------------------------------------------------------------------------------------
create table if not exists public.notificaciones (
  id        bigint generated always as identity primary key,
  lote      uuid not null,                                         -- un envío a varias personas comparte el lote
  para      uuid not null references auth.users(id) on delete cascade,
  de        uuid references auth.users(id) on delete set null,
  de_nombre text,
  titulo    text not null check (char_length(titulo) between 3 and 80),
  texto     text check (texto is null or char_length(texto) <= 500),
  modulo    text check (modulo is null or modulo ~ '^[a-z0-9_]{1,40}$'),   -- pantalla a la que lleva el «Ver»
  urgente   boolean not null default false,
  creada    timestamptz not null default now(),
  leida_en  timestamptz
);
comment on table public.notificaciones is '🔔 Avisos a personas específicas (sql/234). Solo por las funciones notif_*; llegan con el latido.';
create index if not exists notificaciones_pendientes on public.notificaciones (para, id) where leida_en is null;
create index if not exists notificaciones_para on public.notificaciones (para, id desc);
create index if not exists notificaciones_lote on public.notificaciones (lote);
alter table public.notificaciones enable row level security;   -- sin políticas: nadie la lee ni la escribe directo
revoke all on public.notificaciones from public, anon, authenticated;

-- @@ 2) Mandar, leer y ver lo enviado ---------------------------------------------------------------------------
-- A quién se le puede mandar (solo administración): cuentas activas, con si está conectada ahora.
create or replace function public.notif_destinatarios()
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
begin
  if not public.es_admin() then raise exception 'Solo administración manda avisos'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', p.id, 'nombre', coalesce(nullif(trim(p.nombre), ''), p.email), 'email', p.email,
                                        'rol', p.rol, 'en_linea', coalesce(sa.updated_at > now() - interval '3 minutes', false))
                     order by coalesce(nullif(trim(p.nombre), ''), p.email))
      from public.perfiles p
      left join public.sesion_activa sa on sa.user_id = p.id
     where p.activo and exists (select 1 from auth.users u where u.id = p.id)), '[]'::jsonb);
end $function$;

create or replace function public.notif_enviar(p_para uuid[], p_titulo text, p_texto text default null,
                                               p_urgente boolean default false, p_modulo text default null)
returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_tit text := regexp_replace(trim(coalesce(p_titulo, '')), '\s+', ' ', 'g');
  v_txt text := nullif(trim(coalesce(p_texto, '')), '');
  v_mod text := nullif(trim(coalesce(p_modulo, '')), '');
  v_para uuid[]; v_lote uuid := gen_random_uuid(); v_de text; n int;
begin
  if not public.es_admin() then return jsonb_build_object('ok', false, 'error', 'Solo administración manda avisos.'); end if;
  if char_length(v_tit) < 3 or char_length(v_tit) > 80 then
    return jsonb_build_object('ok', false, 'error', 'El título va de 3 a 80 letras.'); end if;
  if v_txt is not null and char_length(v_txt) > 500 then
    return jsonb_build_object('ok', false, 'error', 'El texto llega hasta 500 letras.'); end if;
  if v_mod is not null and v_mod !~ '^[a-z0-9_]{1,40}$' then
    return jsonb_build_object('ok', false, 'error', 'Pantalla no válida.'); end if;
  -- solo cuentas activas que existen (sin repetir); lo que no sea así no se manda
  select array_agg(distinct p.id) into v_para
    from public.perfiles p
   where p.id = any(coalesce(p_para, '{}')) and p.activo and exists (select 1 from auth.users u where u.id = p.id);
  n := coalesce(array_length(v_para, 1), 0);
  if n = 0 then return jsonb_build_object('ok', false, 'error', 'Elige al menos una persona.'); end if;
  if n > 500 then return jsonb_build_object('ok', false, 'error', 'Máximo 500 personas por aviso.'); end if;
  select coalesce(nullif(trim(nombre), ''), email) into v_de from public.perfiles where id = auth.uid();
  insert into public.notificaciones (lote, para, de, de_nombre, titulo, texto, modulo, urgente)
  select v_lote, x, auth.uid(), coalesce(v_de, 'Administración'), v_tit, v_txt, v_mod, coalesce(p_urgente, false)
    from unnest(v_para) x;
  return jsonb_build_object('ok', true, 'lote', v_lote, 'n', n,
    'omitidos', coalesce(array_length(p_para, 1), 0) - n);
end $function$;

-- Mis avisos: los más nuevos primero. p_desde > 0 trae solo los que llegaron después de ese número.
create or replace function public.notif_mias(p_desde bigint default 0, p_limite integer default 30)
returns jsonb language sql stable security definer set search_path to 'public'
as $function$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'titulo', titulo, 'texto', texto, 'modulo', modulo, 'urgente', urgente,
                                               'de', de_nombre, 'creada', creada, 'leida_en', leida_en) order by id desc), '[]'::jsonb)
    from (select * from public.notificaciones
           where para = auth.uid() and id > coalesce(p_desde, 0)
           order by id desc limit least(greatest(coalesce(p_limite, 30), 1), 100)) t;
$function$;

-- Marcar como leídos los avisos PROPIOS (sin lista = todos los pendientes).
create or replace function public.notif_leer(p_ids bigint[] default null)
returns integer language plpgsql security definer set search_path to 'public'
as $function$
declare n int;
begin
  if auth.uid() is null then return 0; end if;
  update public.notificaciones set leida_en = now()
   where para = auth.uid() and leida_en is null and (p_ids is null or id = any(p_ids));
  get diagnostics n = row_count;
  return n;
end $function$;

-- Lo enviado, con quién lo leyó (solo administración).
create or replace function public.notif_enviados(p_limite integer default 40)
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
begin
  if not public.es_admin() then raise exception 'Solo administración'; end if;
  return coalesce((
    select jsonb_agg(l order by (l ->> 'ult')::bigint desc)
      from (select jsonb_build_object(
                     'lote', n.lote, 'ult', max(n.id), 'titulo', min(n.titulo), 'texto', min(n.texto), 'modulo', min(n.modulo),
                     'urgente', bool_or(n.urgente), 'de', min(n.de_nombre), 'creada', min(n.creada),
                     'total', count(*), 'leidos', count(n.leida_en),
                     'personas', jsonb_agg(jsonb_build_object('nombre', coalesce(nullif(trim(p.nombre), ''), p.email, '(cuenta borrada)'),
                                                              'rol', p.rol, 'leida_en', n.leida_en)
                                           order by n.leida_en nulls first, p.nombre)) as l
              from public.notificaciones n
              left join public.perfiles p on p.id = n.para
             group by n.lote
             order by max(n.id) desc   -- el número crece siempre; la hora puede empatar
             limit least(greatest(coalesce(p_limite, 40), 1), 200)) t), '[]'::jsonb);
end $function$;

revoke all on function public.notif_destinatarios() from public, anon;
revoke all on function public.notif_enviar(uuid[], text, text, boolean, text) from public, anon;
revoke all on function public.notif_mias(bigint, integer) from public, anon;
revoke all on function public.notif_leer(bigint[]) from public, anon;
revoke all on function public.notif_enviados(integer) from public, anon;
grant execute on function public.notif_destinatarios() to authenticated;
grant execute on function public.notif_enviar(uuid[], text, text, boolean, text) to authenticated;
grant execute on function public.notif_mias(bigint, integer) to authenticated;
grant execute on function public.notif_leer(bigint[]) to authenticated;
grant execute on function public.notif_enviados(integer) to authenticated;

-- @@ 3) El latido trae cuántos avisos sin leer hay y el número del último ---------------------------------------
-- Igual al de antes (sql/134); solo cambia el final. Las versiones viejas de la app ignoran los campos nuevos.
create or replace function public.heartbeat(p_latencia_ms integer default null::integer, p_version text default null::text,
                                            p_lat numeric default null::numeric, p_lon numeric default null::numeric,
                                            p_prec numeric default null::numeric)
returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v_vig boolean; v_n int; v_ult bigint;
begin
  update public.sesion_activa
     set updated_at  = now(),
         latencia_ms = coalesce(p_latencia_ms, latencia_ms),
         app_version = coalesce(nullif(trim(p_version), ''), app_version),
         -- La posicion solo se pisa cuando llega una nueva; si el navegador no la dio,
         -- se conserva la ultima conocida junto con SU hora (gps_en), para no hacer creer
         -- que un punto viejo es de ahora.
         lat      = case when p_lat is not null then p_lat  else lat end,
         lon      = case when p_lon is not null then p_lon  else lon end,
         gps_prec = case when p_lat is not null then p_prec else gps_prec end,
         gps_en   = case when p_lat is not null then now()  else gps_en end
   where user_id = auth.uid()
     and session_id = (auth.jwt() ->> 'session_id')::uuid;
  v_vig := found;
  if not v_vig then return jsonb_build_object('estado', 'reemplazada'); end if;
  if not public.en_horario() then return jsonb_build_object('estado', 'fuera_horario'); end if;
  -- 🔔 avisos (sql/234): el índice parcial de pendientes lo hace instantáneo
  select count(*), max(id) into v_n, v_ult from public.notificaciones where para = auth.uid() and leida_en is null;
  return jsonb_build_object('estado', 'ok', 'notif_n', v_n, 'notif_ult', v_ult);
end $function$;

-- @@ 9) Comprobación (solo lee) ---------------------------------------------------------------------------------
select jsonb_build_object(
  'tabla', to_regclass('public.notificaciones') is not null,
  'rls', (select relrowsecurity from pg_class where oid = 'public.notificaciones'::regclass),
  'lectura_directa', has_table_privilege('authenticated', 'public.notificaciones', 'select'),
  'funciones', (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'public' and p.proname like 'notif\_%'),
  'anon_ejecuta', (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                    where n.nspname = 'public' and (p.proname like 'notif\_%')
                      and has_function_privilege('anon', p.oid, 'execute')),
  'latido', (select pg_get_functiondef('public.heartbeat(integer,text,numeric,numeric,numeric)'::regprocedure) like '%notif_ult%'),
  'avisos', (select count(*) from public.notificaciones)
) as comprobacion;
