-- =============================================================================
-- sql/267 · 🧾 Ingresos y retiros → Nómina los registra y lo confirma (21/12/2026)
-- =============================================================================
-- Pedido: «que tenga la notificación de cuando un empleado ingresa, esto es super importante» (rol de nómina,
-- sql/266). El usuario eligió: igual que la alerta de Control (sql/264) y que avise INGRESOS y RETIROS.
--
-- 1) Cada vez que una vinculación del Perfil queda VIGENTE (empleado nuevo, reingreso o alguien que vuelve a quedar
--    activo), conductor o administrativo, venga del ERP o de la hoja de personal, queda una novedad INGRESO para
--    Nómina (nomina_novedades), una por vinculación.
-- 2) Cada vez que una vinculación deja de estar vigente (fecha de retiro o INACTIVO) queda una novedad RETIRO.
-- 3) A las cuentas de Nómina (rol nomina) les llega en el momento (mensaje del latido de 12 s, módulo
--    'nomina_novedad') y la app les abre una ventana que no se cierra sola: los datos para la nómina, casilla «Leí
--    el aviso y ya lo registré en la nómina» y «✅ Registrado en nómina». Queda quién lo vio, cuántas veces lo dejó
--    para después y quién confirmó.
-- 4) Solo cuenta lo reciente (ventana_dias desde la fecha de ingreso o de retiro): la hoja trae historias viejas.
-- 5) Si se deshace un retiro antes de que Nómina lo confirme, la novedad se anula sola. Si se borra la vinculación,
--    la novedad se va con ella y sus mensajes quedan leídos.
-- 6) Nada de esto puede frenar un ingreso o un retiro: si algo falla aquí, sigue y queda un warning.
--
-- nomina_novedad_config.avisar arranca APAGADO: las novedades se crean desde que se aplica, pero los mensajes solo
-- salen cuando se publique la app que trae la ventana (y exista la cuenta de Nómina).
-- =============================================================================

set lock_timeout = '5s';

-- ---------------------------------------------------------------- tablas
create table if not exists public.nomina_novedad_config (
  id           int primary key default 1 check (id = 1),
  avisar       boolean not null default false,
  ventana_dias int not null default 45          -- un ingreso o retiro con una fecha más vieja no genera novedad
);
insert into public.nomina_novedad_config (id) values (1) on conflict (id) do nothing;

create table if not exists public.nomina_novedades (
  id                bigint generated always as identity primary key,
  vinculacion_id    bigint not null references public.perfil_vinculaciones(id) on delete cascade,
  tipo              text not null check (tipo in ('INGRESO', 'RETIRO')),
  cedula            text not null,
  tipo_ingreso      text,
  origen            text not null,               -- 'ERP' o 'HOJA'
  registrado_por    uuid,
  creado_en         timestamptz not null default now(),
  estado            text not null default 'PENDIENTE' check (estado in ('PENDIENTE', 'CONFIRMADO', 'ANULADO')),
  confirmado_por    uuid,
  confirmado_nombre text,
  confirmado_en     timestamptz,
  motivo            text,
  avisados          int not null default 0,      -- a cuántas cuentas de Nómina les llegó el mensaje
  lote              uuid not null default gen_random_uuid(),
  unique (vinculacion_id, tipo)
);
create index if not exists nomina_novedades_pend on public.nomina_novedades (estado) where estado = 'PENDIENTE';
create index if not exists nomina_novedades_creado on public.nomina_novedades (creado_en desc);

create table if not exists public.nomina_novedad_vistos (
  novedad_id  bigint not null references public.nomina_novedades(id) on delete cascade,
  user_id     uuid not null,
  nombre      text,
  primera_vez timestamptz not null default now(),
  ultima_vez  timestamptz not null default now(),
  veces       int not null default 1,
  pospuso     int not null default 0,
  primary key (novedad_id, user_id)
);

alter table public.nomina_novedad_config enable row level security;
alter table public.nomina_novedades      enable row level security;
alter table public.nomina_novedad_vistos enable row level security;
revoke all on public.nomina_novedad_config, public.nomina_novedades, public.nomina_novedad_vistos from public, anon, authenticated;

-- ---------------------------------------------------------------- el mensaje a Nómina
create or replace function public._nomina_novedad_notificar(p_id bigint)
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  t record; p record; v record; v_tit text; v_txt text; v_sal numeric; n int;
begin
  if not coalesce((select avisar from public.nomina_novedad_config where id = 1), false) then return 0; end if;
  select * into t from public.nomina_novedades where id = p_id;
  if not found or t.estado <> 'PENDIENTE' then return 0; end if;
  select nombre, cargo, salario, centro_costos into p from public.perfilsociodemografico where cedula = t.cedula limit 1;
  select fecha_ingreso, fecha_retiro, cargo, salario, centro_costos into v from public.perfil_vinculaciones where id = t.vinculacion_id;
  v_sal := coalesce(v.salario, p.salario);
  v_tit := case when t.tipo = 'RETIRO' then '🧾 Retiro de personal: liquídelo en la nómina'
                when t.tipo_ingreso = 'REINGRESO' then '🧾 Reingreso: regístrelo en la nómina'
                else '🧾 Ingreso de personal: regístrelo en la nómina' end;
  v_txt := left(coalesce(nullif(btrim(p.nombre), ''), 'Empleado')
                || ' · Cédula: ' || regexp_replace(t.cedula, '\D', '', 'g')
                || coalesce(' · ' || nullif(btrim(coalesce(v.cargo, p.cargo)), ''), '')
                || case when t.tipo = 'RETIRO'
                        then coalesce(' · Se retira el ' || to_char(v.fecha_retiro, 'DD/MM/YYYY'), '')
                        else coalesce(' · Ingresa el ' || to_char(v.fecha_ingreso, 'DD/MM/YYYY'), '') end
                || case when v_sal > 0 then ' · Salario $' || replace(to_char(round(v_sal), 'FM999,999,999,999'), ',', '.') else '' end
                || coalesce(' · Centro de costos ' || nullif(btrim(coalesce(v.centro_costos, p.centro_costos)), ''), '')
                || case when t.tipo = 'RETIRO' then '. Liquídelo y confirme en la alerta.'
                        else '. Regístrelo en la nómina y confirme en la alerta.' end, 500);
  insert into public.notificaciones (lote, para, de, de_nombre, titulo, texto, modulo, urgente)
  select t.lote, u.id, null, 'Gestión Humana', v_tit, v_txt, 'nomina_novedad', true
    from public.perfiles u
   where u.rol = 'nomina' and u.activo and exists (select 1 from auth.users a where a.id = u.id);
  get diagnostics n = row_count;
  update public.nomina_novedades set avisados = avisados + n where id = p_id;
  return n;
end $function$;
revoke all on function public._nomina_novedad_notificar(bigint) from public, anon, authenticated;

-- ---------------------------------------------------------------- la novedad nace con la vinculación
create or replace function public._nomina_novedad_trg()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_ventana int;
  v_vig_new boolean;
  v_vig_old boolean := false;
  v_origen text;
  v_tid bigint;
  v_test text;
  v_id bigint;
  v_tipo text := null;
begin
  begin
    select ventana_dias into v_ventana from public.nomina_novedad_config where id = 1;
    v_ventana := coalesce(v_ventana, 45);
    -- vigente = activa y sin fecha de retiro
    v_vig_new := coalesce(new.estado, 'ACTIVO') = 'ACTIVO' and new.fecha_retiro is null;
    if tg_op = 'UPDATE' then
      v_vig_old := coalesce(old.estado, 'ACTIVO') = 'ACTIVO' and old.fecha_retiro is null;
    end if;

    if v_vig_new then
      -- Volvió a quedar vigente: el retiro que Nómina todavía no había confirmado ya no aplica
      if tg_op = 'UPDATE' and not v_vig_old then
        update public.nomina_novedades
           set estado = 'ANULADO', motivo = 'Se deshizo el retiro: volvió a quedar activo'
         where vinculacion_id = new.id and tipo = 'RETIRO' and estado = 'PENDIENTE';
        if found then
          update public.notificaciones n set leida_en = now()
            from public.nomina_novedades s
           where s.vinculacion_id = new.id and s.tipo = 'RETIRO' and n.lote = s.lote and n.leida_en is null;
        end if;
      end if;
      -- INGRESO: la fecha de ingreso dentro de la ventana. En un UPDATE solo cuenta si ANTES no calificaba
      -- (perfil_despues_guardar vuelve a escribir estado y fechas con cualquier cambio de la ficha).
      if new.fecha_ingreso is not null and new.fecha_ingreso >= current_date - v_ventana
         and not (tg_op = 'UPDATE' and v_vig_old and old.fecha_ingreso is not null
                  and old.fecha_ingreso >= current_date - v_ventana) then
        v_tipo := 'INGRESO';
      end if;
    elsif tg_op = 'INSERT' or v_vig_old then
      -- RETIRO: dejó de estar vigente (o llega ya retirada). Solo lo reciente: la hoja trae historias viejas.
      if (tg_op = 'UPDATE' and coalesce(new.fecha_retiro, current_date) >= current_date - v_ventana)
         or (tg_op = 'INSERT' and new.fecha_retiro is not null and new.fecha_retiro >= current_date - v_ventana) then
        v_tipo := 'RETIRO';
      end if;
    end if;
    if v_tipo is null then return null; end if;

    select id, estado into v_tid, v_test from public.nomina_novedades where vinculacion_id = new.id and tipo = v_tipo;
    if v_tid is not null and v_test <> 'ANULADO' then return null; end if;   -- ya la tiene Nómina

    v_origen := case when auth.uid() is null or public._perfil_desde_hoja() then 'HOJA' else 'ERP' end;
    if v_tid is not null then
      -- la había anulado (se deshizo el retiro y lo volvieron a retirar, o lo habían dejado inactivo): revive
      update public.nomina_novedades
         set estado = 'PENDIENTE', motivo = null, creado_en = now(), origen = v_origen,
             registrado_por = case when v_origen = 'ERP' then auth.uid() end,
             confirmado_por = null, confirmado_nombre = null, confirmado_en = null, lote = gen_random_uuid()
       where id = v_tid
      returning id into v_id;
    else
      insert into public.nomina_novedades (vinculacion_id, tipo, cedula, tipo_ingreso, origen, registrado_por)
      values (new.id, v_tipo, new.cedula, coalesce(new.tipo_ingreso, 'NUEVO'), v_origen,
              case when v_origen = 'ERP' then auth.uid() end)
      on conflict (vinculacion_id, tipo) do nothing
      returning id into v_id;
    end if;

    if v_id is not null then perform public._nomina_novedad_notificar(v_id); end if;
  exception when others then
    raise warning 'nomina_novedades (vinculacion %): %', new.id, sqlerrm;   -- el ingreso o el retiro siguen
  end;
  return null;
end $function$;
revoke all on function public._nomina_novedad_trg() from public, anon, authenticated;

drop trigger if exists nomina_novedad_trg on public.perfil_vinculaciones;
create trigger nomina_novedad_trg
  after insert or update of estado, fecha_retiro, fecha_ingreso on public.perfil_vinculaciones
  for each row execute function public._nomina_novedad_trg();

-- Si se borra la vinculación (la novedad se va en cascada), sus mensajes quedan leídos: ya no hay nada que hacer
create or replace function public._nomina_novedad_borrada()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  update public.notificaciones set leida_en = now() where lote = old.lote and leida_en is null;
  return null;
end $function$;
revoke all on function public._nomina_novedad_borrada() from public, anon, authenticated;
drop trigger if exists nomina_novedad_borrada on public.nomina_novedades;
create trigger nomina_novedad_borrada after delete on public.nomina_novedades
  for each row execute function public._nomina_novedad_borrada();

-- ---------------------------------------------------------------- lo que ve la app
create or replace function public._nomina_novedad_fila(p_id bigint)
returns jsonb
language sql
stable
security definer
set search_path to 'public'
as $function$
  select jsonb_build_object(
    'id', s.id, 'tipo', s.tipo, 'estado', s.estado, 'tipo_ingreso', s.tipo_ingreso, 'origen', s.origen, 'creado_en', s.creado_en,
    'registrado_por', (select coalesce(nullif(btrim(u.nombre), ''), 'Gestión Humana') from public.perfiles u where u.id = s.registrado_por),
    'confirmado_nombre', s.confirmado_nombre, 'confirmado_en', s.confirmado_en, 'motivo', s.motivo, 'avisados', s.avisados,
    'fecha_ingreso', v.fecha_ingreso, 'fecha_retiro', v.fecha_retiro,
    'persona', jsonb_build_object(
      'nombre', p.nombre, 'cedula', s.cedula, 'tipo_documento', p.tipo_documento, 'codigo', p.codigo,
      'tipo', coalesce(nullif(v.tipo, ''), p.tipo), 'cargo', coalesce(nullif(v.cargo, ''), p.cargo),
      'area', coalesce(nullif(v.area, ''), p.area), 'centro_costos', coalesce(nullif(v.centro_costos, ''), p.centro_costos),
      'tipo_contrato', coalesce(nullif(v.tipo_contrato, ''), p.tipo_contrato), 'salario', coalesce(v.salario, p.salario),
      'eps', p.eps, 'afp', p.afp, 'arl', p.arl, 'cesantias', p.fondo_cesantias,
      'correo', p.correo, 'celular', p.celular, 'placa', coalesce(nullif(v.placa, ''), p.placa)),
    'retiro', case when s.tipo = 'RETIRO' then jsonb_build_object('tipo', v.retiro_tipo, 'causa', v.retiro_causa,
                     'detalle', v.retiro_detalle, 'novedad', v.novedad_retiro) end,
    'vistos', coalesce((select jsonb_agg(jsonb_build_object('nombre', w.nombre, 'primera_vez', w.primera_vez, 'ultima_vez', w.ultima_vez,
                                                            'veces', w.veces, 'pospuso', w.pospuso) order by w.primera_vez)
                          from public.nomina_novedad_vistos w where w.novedad_id = s.id), '[]'::jsonb),
    'yo_visto', exists (select 1 from public.nomina_novedad_vistos w where w.novedad_id = s.id and w.user_id = auth.uid()))
  from public.nomina_novedades s
  left join public.perfil_vinculaciones v on v.id = s.vinculacion_id
  left join lateral (select * from public.perfilsociodemografico x where x.cedula = s.cedula limit 1) p on true
  where s.id = p_id;
$function$;
revoke all on function public._nomina_novedad_fila(bigint) from public, anon, authenticated;

-- Las que esperan a Nómina. A Nómina solo le llegan cuando el aviso está encendido.
create or replace function public.nomina_novedades_pendientes()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_avisar boolean := coalesce((select avisar from public.nomina_novedad_config where id = 1), false);
begin
  if not (public.es_admin() or public.es_nomina()) then
    return jsonb_build_object('ok', false, 'error', 'Solo Nómina y administración.');
  end if;
  if public.es_nomina() and not v_avisar then
    return jsonb_build_object('ok', true, 'avisar', false, 'filas', '[]'::jsonb);
  end if;
  return jsonb_build_object('ok', true, 'avisar', v_avisar,
    'filas', coalesce((select jsonb_agg(public._nomina_novedad_fila(s.id) order by s.creado_en)
                         from public.nomina_novedades s where s.estado = 'PENDIENTE'), '[]'::jsonb));
end $function$;
revoke all on function public.nomina_novedades_pendientes() from public, anon;
grant execute on function public.nomina_novedades_pendientes() to authenticated;

-- Nómina la vio (o la dejó para dentro de un rato): eso es el «leyó»
create or replace function public.nomina_novedad_visto(p_id bigint, p_pospuso boolean default false)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare v_nom text; v_lote uuid;
begin
  if not public.es_nomina() then return jsonb_build_object('ok', false, 'error', 'Solo Nómina.'); end if;
  select lote into v_lote from public.nomina_novedades where id = p_id;
  if v_lote is null then return jsonb_build_object('ok', false, 'error', 'No existe.'); end if;
  select coalesce(nullif(btrim(nombre), ''), email) into v_nom from public.perfiles where id = auth.uid();
  insert into public.nomina_novedad_vistos as w (novedad_id, user_id, nombre, pospuso)
  values (p_id, auth.uid(), v_nom, case when p_pospuso then 1 else 0 end)
  on conflict (novedad_id, user_id) do update
     set ultima_vez = now(), veces = w.veces + 1, nombre = excluded.nombre,
         pospuso = w.pospuso + case when p_pospuso then 1 else 0 end;
  update public.notificaciones set leida_en = now() where lote = v_lote and para = auth.uid() and leida_en is null;
  return jsonb_build_object('ok', true);
end $function$;
revoke all on function public.nomina_novedad_visto(bigint, boolean) from public, anon;
grant execute on function public.nomina_novedad_visto(bigint, boolean) to authenticated;

-- «✅ Registrado en nómina»: queda quién y cuándo, y se les quita a las demás cuentas de Nómina
create or replace function public.nomina_novedad_confirmar(p_id bigint)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare t record; v_nom text;
begin
  if not (public.es_nomina() or public.es_admin()) then
    return jsonb_build_object('ok', false, 'error', 'Solo Nómina confirma el registro en la nómina.');
  end if;
  select * into t from public.nomina_novedades where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'No existe.'); end if;
  if t.estado <> 'PENDIENTE' then
    return jsonb_build_object('ok', true, 'ya', true, 'estado', t.estado, 'por', t.confirmado_nombre, 'motivo', t.motivo);
  end if;
  select coalesce(nullif(btrim(nombre), ''), email) into v_nom from public.perfiles where id = auth.uid();
  update public.nomina_novedades
     set estado = 'CONFIRMADO', confirmado_por = auth.uid(), confirmado_nombre = v_nom, confirmado_en = now(), motivo = null
   where id = p_id;
  if public.es_nomina() then
    insert into public.nomina_novedad_vistos as w (novedad_id, user_id, nombre) values (p_id, auth.uid(), v_nom)
    on conflict (novedad_id, user_id) do update set ultima_vez = now(), veces = w.veces + 1;
  end if;
  update public.notificaciones set leida_en = now() where lote = t.lote and leida_en is null;   -- ya no le toca a nadie
  return jsonb_build_object('ok', true, 'estado', 'CONFIRMADO');
end $function$;
revoke all on function public.nomina_novedad_confirmar(bigint) from public, anon;
grant execute on function public.nomina_novedad_confirmar(bigint) to authenticated;

-- La pantalla «🧾 Ingresos y retiros»: todo lo del periodo, con quién lo vio y quién confirmó
create or replace function public.nomina_novedades_lista(p_desde date, p_hasta date)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
begin
  if not (public.es_admin() or public.es_nomina()) then
    return jsonb_build_object('ok', false, 'error', 'Solo Nómina y administración.');
  end if;
  if p_desde is null or p_hasta is null or p_hasta < p_desde or p_hasta - p_desde > 400 then
    return jsonb_build_object('ok', false, 'error', 'Periodo no válido (hasta 400 días).');
  end if;
  return jsonb_build_object('ok', true,
    'avisar', coalesce((select avisar from public.nomina_novedad_config where id = 1), false),
    'cuentas', (select count(*) from public.perfiles u where u.rol = 'nomina' and u.activo),
    'abiertas', (select count(*) from public.nomina_novedades where estado = 'PENDIENTE'),
    'filas', coalesce((select jsonb_agg(public._nomina_novedad_fila(s.id) order by s.creado_en desc)
                         from public.nomina_novedades s
                        where (s.creado_en at time zone 'America/Bogota')::date between p_desde and p_hasta
                           or s.estado = 'PENDIENTE'), '[]'::jsonb));
end $function$;
revoke all on function public.nomina_novedades_lista(date, date) from public, anon;
grant execute on function public.nomina_novedades_lista(date, date) to authenticated;
