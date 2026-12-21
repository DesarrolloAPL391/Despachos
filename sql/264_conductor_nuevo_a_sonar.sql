-- =============================================================================
-- sql/264 · 🛰️ Conductor que ingresa → Control lo ingresa en SONAR y lo confirma (21/12/2026)
-- =============================================================================
-- Pedido: «quiero que cuando una persona ingrese, a Control se le genere una alerta con confirmación de que
-- leyó e ingresó el conductor a SONAR, eso es fundamental».
--
-- Lo que hay: SONAR (aplwebservice, flota 990) tiene su propia lista de conductores y sin el conductor ahí no se
-- le puede asignar un viaje. La base la trae cada noche (GET_Drivers, solo lectura: conductores_sonar). De los
-- 31 conductores nuevos de sept–dic, 12 ya estaban en SONAR antes de que Gestión Humana registrara el ingreso;
-- los demás se crearon después, sin que nadie le avisara a Control.
--
-- 1) Cada vez que entra un CONDUCTOR (nuevo, reingreso o alguien que pasa a conductor), venga del ERP o de la
--    hoja de personal, queda una tarea «por ingresar en SONAR» (sonar_ingresos), una por vinculación.
-- 2) A los monitores (rol auditor) les llega en el momento (mensaje del latido de 12 s, módulo 'sonar_ingreso')
--    y la app les abre una ventana que no se cierra sola: datos para SONAR, cómo está hoy en SONAR, casilla
--    «Leí el aviso y ya quedó en SONAR» y «✅ Ya está en SONAR». Queda quién lo vio, cuándo y quién confirmó.
-- 3) Al confirmar, la base vuelve a traer la lista de SONAR (la misma consulta de solo lectura del botón del
--    administrador) y lo comprueba: habilitado y con su código → VERIFICADO. Si SONAR no lo muestra, la tarea se
--    REABRE con el motivo y vuelve a salir.
-- 4) Si se retira o deja de ser conductor antes de quedar en SONAR, la tarea se anula sola.
-- 5) Nada de esto puede frenar un ingreso: si algo falla aquí, el ingreso sigue y queda un warning.
--
-- sonar_ingreso_config.avisar arranca APAGADO: las tareas se crean desde hoy, pero los mensajes a los monitores
-- solo salen cuando se publique la app que trae la ventana (con la app vieja verían un mensaje suelto).
-- =============================================================================

set lock_timeout = '5s';

-- ---------------------------------------------------------------- tablas
create table if not exists public.sonar_ingreso_config (
  id           int primary key default 1 check (id = 1),
  avisar       boolean not null default false,
  ventana_dias int not null default 45          -- un ingreso registrado con una fecha más vieja no genera tarea
);
insert into public.sonar_ingreso_config (id) values (1) on conflict (id) do nothing;

create table if not exists public.sonar_ingresos (
  id                bigint generated always as identity primary key,
  vinculacion_id    bigint not null unique references public.perfil_vinculaciones(id) on delete cascade,
  cedula            text not null,
  tipo_ingreso      text,
  origen            text not null,               -- 'ERP' o 'HOJA'
  registrado_por    uuid,
  creado_en         timestamptz not null default now(),
  estado            text not null default 'PENDIENTE'
                      check (estado in ('PENDIENTE', 'CONFIRMADO', 'VERIFICADO', 'ANULADO')),
  confirmado_por    uuid,
  confirmado_nombre text,
  confirmado_en     timestamptz,
  verificado_en     timestamptz,
  reaperturas       int not null default 0,
  motivo            text,
  sonar_al_crear    text,
  lote              uuid not null default gen_random_uuid()
);
create index if not exists sonar_ingresos_estado on public.sonar_ingresos (estado) where estado in ('PENDIENTE', 'CONFIRMADO');
create index if not exists sonar_ingresos_creado on public.sonar_ingresos (creado_en desc);

create table if not exists public.sonar_ingreso_vistos (
  tarea_id    bigint not null references public.sonar_ingresos(id) on delete cascade,
  user_id     uuid not null,
  nombre      text,
  primera_vez timestamptz not null default now(),
  ultima_vez  timestamptz not null default now(),
  veces       int not null default 1,
  pospuso     int not null default 0,
  primary key (tarea_id, user_id)
);

alter table public.sonar_ingreso_config enable row level security;
alter table public.sonar_ingresos       enable row level security;
alter table public.sonar_ingreso_vistos enable row level security;
revoke all on public.sonar_ingreso_config, public.sonar_ingresos, public.sonar_ingreso_vistos from public, anon, authenticated;

-- ---------------------------------------------------------------- ayudantes
create or replace function public._sonar_ced(p text)
returns text language sql immutable as $f$ select regexp_replace(coalesce(p, ''), '\D', '', 'g') $f$;
revoke all on function public._sonar_ced(text) from public, anon, authenticated;

-- ¿Cómo está esta cédula en SONAR, según la última vez que se trajo la lista? NO_ESTA / DESHABILITADO /
-- CODIGO_DISTINTO / HABILITADO. El código solo se compara si el del ERP es un número.
create or replace function public._sonar_estado(p_cedula text, p_codigo text)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  r record;
  v_ced text := public._sonar_ced(p_cedula);
  v_cod text := btrim(coalesce(p_codigo, ''));
  v_est text;
begin
  if v_ced = '' then return jsonb_build_object('estado', 'NO_ESTA'); end if;
  select c.status, c.codigo, c.nombre, c.sincronizado_en into r
    from public.conductores_sonar c
   where public._sonar_ced(c.cedula) = v_ced
   order by (c.status = 'ENABLED') desc, c.sincronizado_en desc nulls last, c.id desc
   limit 1;
  if not found then v_est := 'NO_ESTA';
  elsif r.status is distinct from 'ENABLED' then v_est := 'DESHABILITADO';
  elsif v_cod ~ '^[0-9]+$' and ltrim(btrim(coalesce(r.codigo, '')), '0') is distinct from ltrim(v_cod, '0') then v_est := 'CODIGO_DISTINTO';
  else v_est := 'HABILITADO';
  end if;
  return jsonb_build_object('estado', v_est, 'status', r.status, 'codigo', r.codigo, 'nombre', r.nombre,
                            'sincronizado_en', r.sincronizado_en,
                            'lista_en', (select max(sincronizado_en) from public.conductores_sonar));
end $function$;
revoke all on function public._sonar_estado(text, text) from public, anon, authenticated;

-- Mensaje del latido a cada monitor activo (si ya se encendió el aviso)
create or replace function public._sonar_ingreso_notificar(p_tarea bigint, p_reabre boolean default false)
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  t record; p record; v_tit text; v_txt text; n int;
begin
  if not coalesce((select avisar from public.sonar_ingreso_config where id = 1), false) then return 0; end if;
  select * into t from public.sonar_ingresos where id = p_tarea;
  if not found or t.estado <> 'PENDIENTE' then return 0; end if;
  select nombre, codigo into p from public.perfilsociodemografico where cedula = t.cedula limit 1;
  v_tit := case when p_reabre then '⚠️ SONAR no muestra al conductor: revíselo'
                when t.tipo_ingreso = 'REINGRESO' then '🛰️ Reingreso: habilítelo en SONAR'
                else '🛰️ Conductor nuevo: ingréselo en SONAR' end;
  v_txt := left(coalesce(nullif(btrim(p.nombre), ''), 'Conductor') ||
                case when btrim(coalesce(p.codigo, '')) ~ '^[0-9]+$' then ' · código ' || btrim(p.codigo) else '' end ||
                '. Ingréselo en SONAR y confirme en la alerta.', 500);
  insert into public.notificaciones (lote, para, de, de_nombre, titulo, texto, modulo, urgente)
  select t.lote, u.id, null, 'Ingreso de personal', v_tit, v_txt, 'sonar_ingreso', true
    from public.perfiles u
   where u.rol = 'auditor' and u.activo and exists (select 1 from auth.users a where a.id = u.id);
  get diagnostics n = row_count;
  return n;
end $function$;
revoke all on function public._sonar_ingreso_notificar(bigint, boolean) from public, anon, authenticated;

-- ---------------------------------------------------------------- la tarea nace con la vinculación
create or replace function public._sonar_ingreso_trg()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_ventana int;
  v_tid bigint;
  v_test text;
  v_id bigint;
  v_cod text;
  v_origen text;
  v_nuevo_ok boolean;
  v_viejo_ok boolean := false;
begin
  begin
    -- Ya no aplica: dejó de ser conductor o se retiró antes de quedar en SONAR
    if tg_op = 'UPDATE' and (new.tipo is distinct from 'CONDUCTOR' or new.estado = 'INACTIVO' or new.fecha_retiro is not null) then
      update public.sonar_ingresos s
         set estado = 'ANULADO',
             motivo = case when new.tipo is distinct from 'CONDUCTOR' then 'Ya no es conductor'
                           else 'Se retiró antes de quedar en SONAR' end
       where s.vinculacion_id = new.id and s.estado = 'PENDIENTE';
      if found then
        update public.notificaciones n set leida_en = now()
          from public.sonar_ingresos s
         where s.vinculacion_id = new.id and n.lote = s.lote and n.leida_en is null;
      end if;
      return null;
    end if;

    -- ¿Es un conductor activo que acaba de entrar? (la fecha de ingreso dentro de la ventana)
    select ventana_dias into v_ventana from public.sonar_ingreso_config where id = 1;
    v_ventana := coalesce(v_ventana, 45);
    v_nuevo_ok := new.tipo = 'CONDUCTOR' and coalesce(new.estado, 'ACTIVO') = 'ACTIVO' and new.fecha_retiro is null
                  and new.fecha_ingreso is not null and new.fecha_ingreso >= current_date - v_ventana;
    if not v_nuevo_ok then return null; end if;
    -- En un UPDATE solo cuenta si ANTES no lo era (pasó a conductor, volvió a quedar activo…). Cualquier otro
    -- cambio de la vinculación (salario, cargo…) vuelve a escribir tipo y estado aunque no cambien.
    if tg_op = 'UPDATE' then
      v_viejo_ok := old.tipo = 'CONDUCTOR' and coalesce(old.estado, 'ACTIVO') = 'ACTIVO' and old.fecha_retiro is null
                    and old.fecha_ingreso is not null and old.fecha_ingreso >= current_date - v_ventana;
      if v_viejo_ok then return null; end if;
    end if;

    select id, estado into v_tid, v_test from public.sonar_ingresos where vinculacion_id = new.id;
    if v_tid is not null and v_test <> 'ANULADO' then return null; end if;

    v_origen := case when auth.uid() is null or public._perfil_desde_hoja() then 'HOJA' else 'ERP' end;
    select codigo into v_cod from public.perfilsociodemografico where cedula = new.cedula limit 1;

    if v_tid is not null then
      -- volvió a quedar activo (lo habían dejado inactivo para organizarlo): la tarea revive
      update public.sonar_ingresos
         set estado = 'PENDIENTE', motivo = null, creado_en = now(),
             sonar_al_crear = public._sonar_estado(new.cedula, v_cod) ->> 'estado'
       where id = v_tid
      returning id into v_id;
    else
      insert into public.sonar_ingresos (vinculacion_id, cedula, tipo_ingreso, origen, registrado_por, sonar_al_crear)
      values (new.id, new.cedula, coalesce(new.tipo_ingreso, 'NUEVO'), v_origen,
              case when v_origen = 'ERP' then auth.uid() end,
              public._sonar_estado(new.cedula, v_cod) ->> 'estado')
      on conflict (vinculacion_id) do nothing
      returning id into v_id;
    end if;

    if v_id is not null then perform public._sonar_ingreso_notificar(v_id); end if;
  exception when others then
    raise warning 'sonar_ingresos (vinculacion %): %', new.id, sqlerrm;   -- el ingreso sigue
  end;
  return null;
end $function$;
revoke all on function public._sonar_ingreso_trg() from public, anon, authenticated;

drop trigger if exists sonar_ingreso_trg on public.perfil_vinculaciones;
create trigger sonar_ingreso_trg
  after insert or update of tipo, estado, fecha_retiro, fecha_ingreso on public.perfil_vinculaciones
  for each row execute function public._sonar_ingreso_trg();

-- ---------------------------------------------------------------- lo que ve la app
create or replace function public._sonar_ingreso_fila(p_id bigint)
returns jsonb
language sql
stable
security definer
set search_path to 'public'
as $function$
  select jsonb_build_object(
    'id', s.id, 'estado', s.estado, 'tipo_ingreso', s.tipo_ingreso, 'origen', s.origen, 'creado_en', s.creado_en,
    'registrado_por', (select coalesce(nullif(btrim(u.nombre), ''), 'Gestión Humana') from public.perfiles u where u.id = s.registrado_por),
    'confirmado_nombre', s.confirmado_nombre, 'confirmado_en', s.confirmado_en, 'verificado_en', s.verificado_en,
    'reaperturas', s.reaperturas, 'motivo', s.motivo, 'sonar_al_crear', s.sonar_al_crear,
    'fecha_ingreso', v.fecha_ingreso,
    'persona', jsonb_build_object('nombre', p.nombre, 'cedula', p.cedula, 'codigo', p.codigo, 'celular', p.celular,
                                  'correo', p.correo, 'placa', p.placa, 'cargo', coalesce(v.cargo, p.cargo),
                                  'licencia', p.categoria_licencia, 'licencia_vence', p.licencia_vencimiento,
                                  'movil', (select pa.numero_interno from public.parque_automotor pa
                                             where p.placa is not null and upper(replace(pa.placa, ' ', '')) = upper(replace(p.placa, ' ', ''))
                                             limit 1)),
    'sonar', public._sonar_estado(s.cedula, p.codigo),
    'vistos', coalesce((select jsonb_agg(jsonb_build_object('nombre', w.nombre, 'primera_vez', w.primera_vez, 'ultima_vez', w.ultima_vez,
                                                            'veces', w.veces, 'pospuso', w.pospuso) order by w.primera_vez)
                          from public.sonar_ingreso_vistos w where w.tarea_id = s.id), '[]'::jsonb),
    'yo_visto', exists (select 1 from public.sonar_ingreso_vistos w where w.tarea_id = s.id and w.user_id = auth.uid()))
  from public.sonar_ingresos s
  left join public.perfil_vinculaciones v on v.id = s.vinculacion_id
  left join lateral (select * from public.perfilsociodemografico x where x.cedula = s.cedula limit 1) p on true
  where s.id = p_id;
$function$;
revoke all on function public._sonar_ingreso_fila(bigint) from public, anon, authenticated;

-- Las que esperan a Control. Al monitor solo le llegan cuando el aviso está encendido.
create or replace function public.sonar_ingresos_pendientes()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_avisar boolean := coalesce((select avisar from public.sonar_ingreso_config where id = 1), false);
begin
  if not (public.es_admin() or public.es_auditor() or public.es_coordinador()) then
    return jsonb_build_object('ok', false, 'error', 'Solo Control y administración.');
  end if;
  if public.es_auditor() and not v_avisar then
    return jsonb_build_object('ok', true, 'avisar', false, 'filas', '[]'::jsonb);
  end if;
  return jsonb_build_object('ok', true, 'avisar', v_avisar,
    'filas', coalesce((select jsonb_agg(public._sonar_ingreso_fila(s.id) order by s.creado_en)
                         from public.sonar_ingresos s where s.estado = 'PENDIENTE'), '[]'::jsonb));
end $function$;
revoke all on function public.sonar_ingresos_pendientes() from public, anon;
grant execute on function public.sonar_ingresos_pendientes() to authenticated;

-- El monitor la vio (o la dejó para dentro de un rato): eso es el «leyó»
create or replace function public.sonar_ingreso_visto(p_id bigint, p_pospuso boolean default false)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare v_nom text; v_lote uuid;
begin
  if not public.es_auditor() then return jsonb_build_object('ok', false, 'error', 'Solo Control.'); end if;
  select lote into v_lote from public.sonar_ingresos where id = p_id;
  if v_lote is null then return jsonb_build_object('ok', false, 'error', 'No existe.'); end if;
  select coalesce(nullif(btrim(nombre), ''), email) into v_nom from public.perfiles where id = auth.uid();
  insert into public.sonar_ingreso_vistos as w (tarea_id, user_id, nombre, pospuso)
  values (p_id, auth.uid(), v_nom, case when p_pospuso then 1 else 0 end)
  on conflict (tarea_id, user_id) do update
     set ultima_vez = now(), veces = w.veces + 1, nombre = excluded.nombre,
         pospuso = w.pospuso + case when p_pospuso then 1 else 0 end;
  update public.notificaciones set leida_en = now() where lote = v_lote and para = auth.uid() and leida_en is null;
  return jsonb_build_object('ok', true);
end $function$;
revoke all on function public.sonar_ingreso_visto(bigint, boolean) from public, anon;
grant execute on function public.sonar_ingreso_visto(bigint, boolean) to authenticated;

-- «✅ Ya está en SONAR». Si la lista de SONAR ya lo muestra bien, queda VERIFICADO de una; si no, se vuelve a
-- traer la lista (solo lectura) y sonar_ingreso_verificar lo decide.
create or replace function public.sonar_ingreso_confirmar(p_id bigint)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  t record; v_nom text; v_est jsonb; v_cod text; v_estado text;
begin
  if not (public.es_auditor() or public.es_admin()) then
    return jsonb_build_object('ok', false, 'error', 'Solo Control confirma el ingreso en SONAR.');
  end if;
  select * into t from public.sonar_ingresos where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe.'); end if;
  if t.estado <> 'PENDIENTE' then
    return jsonb_build_object('ok', true, 'ya', true, 'estado', t.estado, 'por', t.confirmado_nombre, 'motivo', t.motivo);
  end if;
  select coalesce(nullif(btrim(nombre), ''), email) into v_nom from public.perfiles where id = auth.uid();
  select codigo into v_cod from public.perfilsociodemografico where cedula = t.cedula limit 1;
  v_est := public._sonar_estado(t.cedula, v_cod);
  v_estado := case when v_est ->> 'estado' = 'HABILITADO' then 'VERIFICADO' else 'CONFIRMADO' end;
  update public.sonar_ingresos
     set estado = v_estado, confirmado_por = auth.uid(), confirmado_nombre = v_nom, confirmado_en = now(),
         verificado_en = case when v_estado = 'VERIFICADO' then now() end, motivo = null
   where id = p_id;
  if public.es_auditor() then
    insert into public.sonar_ingreso_vistos as w (tarea_id, user_id, nombre) values (p_id, auth.uid(), v_nom)
    on conflict (tarea_id, user_id) do update set ultima_vez = now(), veces = w.veces + 1;
  end if;
  update public.notificaciones set leida_en = now() where lote = t.lote and leida_en is null;   -- ya no le toca a nadie
  if v_estado = 'CONFIRMADO' then
    -- la misma consulta de solo lectura del botón 🔄 de Conductores SONAR, en un pg_cron de un solo uso
    perform cron.schedule('sync-conductores-ya', '* * * * *',
      'do $d$ begin perform cron.unschedule(''sync-conductores-ya''); '
      || 'begin perform public.sync_conductores_core(); exception when others then null; end; '
      || 'perform public.sonar_ingreso_verificar(); end $d$;');
  end if;
  return jsonb_build_object('ok', true, 'estado', v_estado, 'sonar', v_est);
end $function$;
revoke all on function public.sonar_ingreso_confirmar(bigint) from public, anon;
grant execute on function public.sonar_ingreso_confirmar(bigint) to authenticated;

-- Después de cada vez que se trae la lista de SONAR: lo confirmado se verifica o se reabre
create or replace function public.sonar_ingreso_verificar()
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  t record; v_est jsonb; v_cod text; v_lista timestamptz; nv int := 0; nr int := 0;
begin
  select max(sincronizado_en) into v_lista from public.conductores_sonar;
  for t in select * from public.sonar_ingresos where estado = 'CONFIRMADO' for update skip locked loop
    select codigo into v_cod from public.perfilsociodemografico where cedula = t.cedula limit 1;
    v_est := public._sonar_estado(t.cedula, v_cod);
    if v_est ->> 'estado' = 'HABILITADO' then
      update public.sonar_ingresos set estado = 'VERIFICADO', verificado_en = now() where id = t.id;
      nv := nv + 1;
    elsif v_lista is not null and v_lista > t.confirmado_en then
      -- la lista se trajo DESPUÉS de la confirmación y SONAR no lo muestra bien: vuelve a Control
      update public.sonar_ingresos
         set estado = 'PENDIENTE', reaperturas = reaperturas + 1,
             motivo = left(coalesce(t.confirmado_nombre, 'Control') || ' lo confirmó el '
                      || to_char(t.confirmado_en at time zone 'America/Bogota', 'DD/MM HH24:MI') || ', pero '
                      || case v_est ->> 'estado'
                           when 'NO_ESTA' then 'SONAR no tiene a nadie con esa cédula.'
                           when 'DESHABILITADO' then 'en SONAR sigue deshabilitado.'
                           when 'CODIGO_DISTINTO' then 'en SONAR tiene el código ' || coalesce(v_est ->> 'codigo', '(vacío)')
                                                       || ' y el del ERP es ' || coalesce(btrim(v_cod), '?') || '.'
                           else 'SONAR no lo muestra.' end, 400)
       where id = t.id;
      perform public._sonar_ingreso_notificar(t.id, true);
      nr := nr + 1;
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'verificados', nv, 'reabiertos', nr, 'lista_en', v_lista);
end $function$;
revoke all on function public.sonar_ingreso_verificar() from public, anon, authenticated;

-- La pantalla «🛰️ Conductores para SONAR»: todo lo del periodo, con quién lo vio y quién confirmó
create or replace function public.sonar_ingresos_lista(p_desde date, p_hasta date)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
begin
  if not (public.es_admin() or public.es_auditor() or public.es_coordinador()) then
    return jsonb_build_object('ok', false, 'error', 'Solo Control y administración.');
  end if;
  if p_desde is null or p_hasta is null or p_hasta < p_desde or p_hasta - p_desde > 400 then
    return jsonb_build_object('ok', false, 'error', 'Periodo no válido (hasta 400 días).');
  end if;
  return jsonb_build_object('ok', true,
    'avisar', coalesce((select avisar from public.sonar_ingreso_config where id = 1), false),
    'lista_en', (select max(sincronizado_en) from public.conductores_sonar),
    'abiertas', (select count(*) from public.sonar_ingresos where estado = 'PENDIENTE'),
    'filas', coalesce((select jsonb_agg(public._sonar_ingreso_fila(s.id) order by s.creado_en desc)
                         from public.sonar_ingresos s
                        where (s.creado_en at time zone 'America/Bogota')::date between p_desde and p_hasta
                           or s.estado = 'PENDIENTE'), '[]'::jsonb));
end $function$;
revoke all on function public.sonar_ingresos_lista(date, date) from public, anon;
grant execute on function public.sonar_ingresos_lista(date, date) to authenticated;

-- ---------------------------------------------------------------- cron: lo confirmado se verifica cada 10 min
select cron.schedule('sonar-ingreso-verificar', '9-59/10 * * * *', 'select public.sonar_ingreso_verificar();');
