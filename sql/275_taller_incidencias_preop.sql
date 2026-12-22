-- 275: ⚠️ INCIDENCIAS DEL PREOPERACIONAL → TALLER (22/12/2026)
--
-- Lo que pidió el usuario: «las incidencias [del preoperacional] las va a revisar taller». Lo que eligió:
--   * Las revisa el jefe de mantenimiento (rol «taller», sql/274) desde 🔧 Casos del taller; también administración.
--   * Por cada incidencia (un preoperacional con puntos en MAL: bus, conductor, qué falló y su comentario) DECIDE:
--       - «🔧 Que entre al taller» (AL_TALLER): si el bus ya tiene un caso abierto se pega a ese caso; si no, queda
--         esperando y, cuando el bus llegue al taller (portería, la hoja o el ERP), se pega solo al caso nuevo. Cuando
--         ese bus SALE del taller, la incidencia queda ATENDIDA sola en el preoperacional.
--       - «✅ Resuelta sin entrar» (RESUELTA): con un comentario de qué se hizo; queda ATENDIDA en el acto.
--   * Empieza con las NUEVAS: desde taller_casos_config.preop_desde (22/12/2026). Las 170 pendientes de antes se
--     quedan como están (se pueden seguir marcando en 🧰 Preoperacional, como hoy).
-- La tabla del preoperacional NO se cambia (es de todos los días y la consulta el despacho): la decisión va en una tabla
-- aparte (taller_preop) y al cerrar se llenan las columnas que ya tenía para el taller (atendido_por,
-- comentarios_taller, atendido_en), así el 🧰 Preoperacional y el Control del día la ven atendida.
-- Nadie lee las tablas directo: todo va por taller_preop_lista / taller_preop_decidir / taller_preop_contar.
set lock_timeout = '5s';

-- 1) Configuración y tabla ---------------------------------------------------------------------------------------
alter table public.taller_casos_config add column if not exists preop_desde date not null default date '2026-12-22';

create table if not exists public.taller_preop (
  preop_id   bigint primary key,                 -- preoperacionales.id (sin llave foránea: no se toca esa tabla)
  movil      text not null,                      -- el bus del preoperacional, para pegarlo al caso cuando entre
  decision   text not null check (decision in ('AL_TALLER', 'RESUELTA')),
  comentario text,
  decidio    jsonb not null,                     -- _tcaso_firma(): {por, nombre, en}
  caso_id    bigint references public.taller_casos (id) on delete set null,
  pegada_en  timestamptz,                        -- cuándo quedó en el caso
  cerrada_en timestamptz,                        -- cuándo quedó ATENDIDA
  historial  jsonb not null default '[]'::jsonb  -- decisiones anteriores (cambiar de «al taller» a «resuelta»)
);
comment on table public.taller_preop is
  'Incidencias del preoperacional que revisa el taller (sql/275). Solo por taller_preop_lista / taller_preop_decidir.';
create index if not exists taller_preop_espera on public.taller_preop (movil) where decision = 'AL_TALLER' and caso_id is null and cerrada_en is null;
create index if not exists taller_preop_caso on public.taller_preop (caso_id) where caso_id is not null;
alter table public.taller_preop enable row level security;
revoke all on public.taller_preop from public, anon, authenticated;

-- El número del bus sin espacios ni guiones, para comparar el del preoperacional con el del caso
create or replace function public._tpreop_bus(p text)
returns text language sql immutable set search_path to 'public'
as $$ select regexp_replace(upper(coalesce(p, '')), '[^A-Z0-9]', '', 'g') $$;

-- 2) Una incidencia como la ve el taller ----------------------------------------------------------------------------
create or replace function public._tpreop_json(p_id bigint)
returns jsonb language sql stable security definer set search_path to 'public'
as $$
  select jsonb_build_object(
    'id', p.id, 'fecha', p.fecha, 'en', p.creado_en, 'movil', p.movil, 'placa', p.placa, 'conductor', p.nombre, 'kms', p.kms,
    'estado', p.estado, 'atendido_por', p.atendido_por, 'atendido_en', p.atendido_en, 'comentario_taller', p.comentarios_taller,
    'fallas', coalesce((select jsonb_agg(jsonb_build_object('pregunta', i.pregunta, 'comentario', i.comentario) order by i.orden)
                          from public.preoperacional_items i where i.preop_id = p.id and i.respuesta = 'MAL'), '[]'::jsonb),
    'decision', t.decision, 'comentario', t.comentario, 'caso_id', t.caso_id, 'pegada_en', t.pegada_en, 'cerrada_en', t.cerrada_en,
    'decidio', case when t.preop_id is not null then jsonb_build_object('nombre', t.decidio->>'nombre', 'en', t.decidio->'en') end,
    'caso_abierto', (select c.id from public.taller_casos c
                      where c.salida_en is null and public._tpreop_bus(c.movil) = public._tpreop_bus(p.movil) order by c.id limit 1))
  from public.preoperacionales p left join public.taller_preop t on t.preop_id = p.id
  where p.id = p_id
$$;

-- 3) Lista: las incidencias desde preop_desde que siguen pendientes, las que esperan su caso y las cerradas en 30 días
create or replace function public.taller_preop_lista()
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $$
declare v_desde date;
begin
  if not (select public._tcaso_puede()) then
    return jsonb_build_object('ok', false, 'error', 'No tiene permiso para las incidencias del preoperacional.');
  end if;
  select preop_desde into v_desde from public.taller_casos_config where id;
  return jsonb_build_object('ok', true, 'desde', v_desde, 'ahora', now(),
    'incidencias', coalesce((select jsonb_agg(public._tpreop_json(p.id) order by p.creado_en desc)
      from (select p.id, p.creado_en from public.preoperacionales p left join public.taller_preop t on t.preop_id = p.id
             where p.fecha >= v_desde and p.novedades > 0
               and (p.estado = 'PENDIENTE' or p.atendido_en >= now() - interval '30 days' or t.cerrada_en >= now() - interval '30 days')
             order by p.creado_en desc limit 400) p), '[]'::jsonb));
end $$;

-- El número rojo del menú: las que nadie ha revisado
create or replace function public.taller_preop_contar()
returns integer language sql stable security definer set search_path to 'public'
as $$
  select case when not (select public._tcaso_puede()) then 0 else (
    select count(*)::int from public.preoperacionales p
     where p.estado = 'PENDIENTE' and p.novedades > 0
       and p.fecha >= (select preop_desde from public.taller_casos_config where id)
       and not exists (select 1 from public.taller_preop t where t.preop_id = p.id)) end
$$;

-- 4) Decidir -------------------------------------------------------------------------------------------------------
create or replace function public.taller_preop_decidir(p_id bigint, p_decision text, p_comentario text default null)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare
  p public.preoperacionales; t public.taller_preop; v_hay boolean; v_desde date; v_firma jsonb; v_caso bigint;
  v_dec text := upper(btrim(coalesce(p_decision, '')));
  v_com text := nullif(btrim(coalesce(p_comentario, '')), '');
begin
  if not (select public._tcaso_puede()) then
    return jsonb_build_object('ok', false, 'error', 'No tiene permiso para las incidencias del preoperacional.');
  end if;
  if v_dec not in ('AL_TALLER', 'RESUELTA') then return jsonb_build_object('ok', false, 'error', 'Decisión inválida.'); end if;
  if length(v_com) > 500 then return jsonb_build_object('ok', false, 'error', 'El comentario es muy largo (máximo 500 letras).'); end if;
  if v_dec = 'RESUELTA' and coalesce(length(v_com), 0) < 3 then
    return jsonb_build_object('ok', false, 'error', 'Escriba qué se hizo para resolverla.');
  end if;
  select preop_desde into v_desde from public.taller_casos_config where id;
  select * into p from public.preoperacionales where id = p_id;
  if not found or p.novedades = 0 then return jsonb_build_object('ok', false, 'error', 'No se encontró la incidencia.'); end if;
  if p.fecha < v_desde then
    return jsonb_build_object('ok', false, 'error', format('Esa incidencia es de antes del %s: se deja como está.', to_char(v_desde, 'DD/MM/YYYY')));
  end if;
  perform pg_advisory_xact_lock(hashtext('taller_preop:' || p_id));
  select * into t from public.taller_preop where preop_id = p_id;
  v_hay := found;
  -- repetir lo mismo (doble toque) no hace nada
  if v_hay and t.decision = v_dec then
    return jsonb_build_object('ok', true, 'repetido', true, 'incidencia', public._tpreop_json(p_id));
  end if;
  if p.estado <> 'PENDIENTE' or (v_hay and t.cerrada_en is not null) then
    return jsonb_build_object('ok', false, 'error',
      format('Esa incidencia ya está atendida%s.', coalesce(' (' || nullif(p.atendido_por, '') || ')', '')));
  end if;
  if v_hay and t.caso_id is not null then
    return jsonb_build_object('ok', false, 'error', 'Ya está en el caso del bus en el taller: queda atendida cuando el bus salga.');
  end if;
  v_firma := public._tcaso_firma();
  if v_dec = 'AL_TALLER' then
    select c.id into v_caso from public.taller_casos c
     where c.salida_en is null and public._tpreop_bus(c.movil) = public._tpreop_bus(p.movil) order by c.id limit 1;
    insert into public.taller_preop (preop_id, movil, decision, comentario, decidio, caso_id, pegada_en)
    values (p_id, p.movil, 'AL_TALLER', v_com, v_firma, v_caso, case when v_caso is not null then now() end)
    on conflict (preop_id) do update set decision = excluded.decision, comentario = excluded.comentario, decidio = excluded.decidio,
      caso_id = excluded.caso_id, pegada_en = excluded.pegada_en,
      historial = taller_preop.historial || jsonb_build_array(jsonb_build_object('decision', taller_preop.decision,
                    'comentario', taller_preop.comentario, 'decidio', taller_preop.decidio));
  else
    insert into public.taller_preop (preop_id, movil, decision, comentario, decidio, cerrada_en)
    values (p_id, p.movil, 'RESUELTA', v_com, v_firma, now())
    on conflict (preop_id) do update set decision = excluded.decision, comentario = excluded.comentario, decidio = excluded.decidio,
      cerrada_en = excluded.cerrada_en,
      historial = taller_preop.historial || jsonb_build_array(jsonb_build_object('decision', taller_preop.decision,
                    'comentario', taller_preop.comentario, 'decidio', taller_preop.decidio));
    update public.preoperacionales
       set estado = 'ATENDIDO', atendido_por = left(coalesce(v_firma->>'nombre', 'Taller'), 120),
           comentarios_taller = 'Resuelta sin entrar al taller: ' || v_com, atendido_en = now()
     where id = p_id and estado = 'PENDIENTE';
  end if;
  return jsonb_build_object('ok', true, 'caso_id', v_caso, 'incidencia', public._tpreop_json(p_id));
end $$;

-- 5) Solas: pegarla al caso cuando el bus entra y cerrarla cuando sale ------------------------------------------------
create or replace function public._tpreop_caso_trg()
returns trigger language plpgsql security definer set search_path to 'public'
as $$
begin
  if tg_op = 'INSERT' then
    if new.salida_en is null then
      update public.taller_preop t set caso_id = new.id, pegada_en = now()
       where t.decision = 'AL_TALLER' and t.caso_id is null and t.cerrada_en is null
         and public._tpreop_bus(t.movil) = public._tpreop_bus(new.movil)
         and exists (select 1 from public.preoperacionales p where p.id = t.preop_id and p.estado = 'PENDIENTE');
    end if;
  elsif old.salida_en is null and new.salida_en is not null then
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
  return null;
end $$;
drop trigger if exists taller_preop_pegar on public.taller_casos;
create trigger taller_preop_pegar after insert on public.taller_casos
  for each row execute function public._tpreop_caso_trg();
drop trigger if exists taller_preop_cerrar on public.taller_casos;
create trigger taller_preop_cerrar after update of salida_en on public.taller_casos
  for each row execute function public._tpreop_caso_trg();

-- 6) Permisos ------------------------------------------------------------------------------------------------------
revoke all on function public._tpreop_bus(text) from public, anon, authenticated;
revoke all on function public._tpreop_json(bigint) from public, anon, authenticated;
revoke all on function public._tpreop_caso_trg() from public, anon, authenticated;
revoke all on function public.taller_preop_lista() from public, anon;
revoke all on function public.taller_preop_contar() from public, anon;
revoke all on function public.taller_preop_decidir(bigint, text, text) from public, anon;
grant execute on function public.taller_preop_lista() to authenticated;
grant execute on function public.taller_preop_contar() to authenticated;
grant execute on function public.taller_preop_decidir(bigint, text, text) to authenticated;

notify pgrst, 'reload schema';

-- 7) Comprobación (solo lee) --------------------------------------------------------------------------------------
select jsonb_build_object(
  'desde', (select preop_desde from public.taller_casos_config where id),
  'tabla_rls', (select relrowsecurity from pg_class where oid = 'public.taller_preop'::regclass),
  'tabla_con_permiso_directo', (select count(*) from (values ('anon'), ('authenticated')) r(x)
                                  where has_table_privilege(r.x, 'public.taller_preop', 'select,insert,update,delete')),
  'disparadores', (select count(*) from pg_trigger where tgrelid = 'public.taller_casos'::regclass and tgname like 'taller_preop_%'),
  'para_anon', (select count(*) from pg_proc where pronamespace = 'public'::regnamespace
                 and proname in ('taller_preop_lista', 'taller_preop_contar', 'taller_preop_decidir', '_tpreop_json', '_tpreop_bus', '_tpreop_caso_trg')
                 and has_function_privilege('anon', oid, 'execute')),
  'internas_para_auth', (select count(*) from pg_proc where pronamespace = 'public'::regnamespace
                 and proname in ('_tpreop_json', '_tpreop_bus', '_tpreop_caso_trg') and has_function_privilege('authenticated', oid, 'execute')),
  'pendientes_nuevas', (select count(*) from public.preoperacionales p where p.estado = 'PENDIENTE' and p.novedades > 0
                          and p.fecha >= (select preop_desde from public.taller_casos_config where id))) as comprobacion;
