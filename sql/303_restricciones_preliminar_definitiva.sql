-- 303: restricciones PRELIMINAR → DEFINITIVA, y solo el LÍDER DE CONTROL cancela, congela y reprograma.
-- Pedido del usuario (29/12/2026): los monitores montan la restricción 1, 2 o 3 días antes como PRELIMINAR, para avisar al
-- despachador y al conductor. Si nadie la cancela, ese día se aplica: es DEFINITIVA. La definitiva también se puede cancelar
-- o congelar (congelar = hay que reprogramarla). Lo de cancelar, congelar y reprogramar lo hace el líder de control, el que
-- audita a los auditores.
-- Decisiones (AskUserQuestion, 29/12): pasa a definitiva SOLA al llegar la fecha; el aviso de la preliminar sale al
-- despachador al despachar y al conductor en su menú; el auditor corrige o cancela SU preliminar mientras sea preliminar y
-- lo demás es del líder de control y de administración (el coordinador de rutas ya no levanta); al reprogramar una congelada
-- vuelve a ser preliminar con la fecha nueva.
--
-- Cómo queda:
--   · La etapa NO se guarda: sale de la fecha. VIGENTE con fecha de mañana en adelante = PRELIMINAR (no bloquea, avisa);
--     VIGENTE con fecha de hoy o antes = DEFINITIVA. restriccion_bloqueo ya solo frenaba la VIGENTE del día, así que el
--     bloqueo no cambia: una preliminar nunca bloqueó y la definitiva bloquea sola el día que es, sin cron.
--   · CONGELADA = en espera: no bloquea hasta que el líder la reprograme. CANCELADA = no bloquea.
--   · perfiles.lider_control: la marca «Líder de control» que pone administración en 👤 Usuarios (cuentas de monitor).
--   · Un disparador cuida la tabla: el monitor monta solo preliminares (de mañana en adelante) y corrige solo las suyas
--     mientras sean preliminares; el estado se cambia solo con los botones (las funciones de abajo); no se borra (salvo
--     administración). La base misma (auth.uid() nulo: cargas del Excel, consola) no pasa por ahí.
--   · restricciones_historial: quién la montó, la corrigió, la canceló, la congeló o la reprogramó, cuándo y por qué.
--   · Avisos: restricciones_preliminares() para el despachador (al escoger el conductor o el móvil) y
--     preop_mis_restricciones() para el conductor en el link del preoperacional.
-- DESHACER: drop trigger restricciones_guarda/restricciones_bitacora on public.restricciones_rutas; drop de las funciones
--   nuevas y de restricciones_historial; volver restriccion_levantar a sql/233 y usuarios_listar a su versión anterior
--   (sin 'lider_control'); las columnas nuevas pueden quedarse (no estorban).

-- 1) La marca del líder de control y quién montó cada restricción -------------------------------------------------
alter table public.perfiles add column if not exists lider_control boolean not null default false;
comment on column public.perfiles.lider_control is 'Líder de control (sql/303): cancela, congela y reprograma restricciones. Lo marca administración en 👤 Usuarios.';

alter table public.restricciones_rutas add column if not exists creado_por_uid uuid;
comment on column public.restricciones_rutas.creado_por_uid is 'Cuenta que la montó en la app (sql/303). Nulo en las que vinieron del Excel.';

create or replace function public.restr_es_lider_control()
returns boolean language sql stable security definer set search_path to 'public'
as $$
  select exists (select 1 from public.perfiles where id = auth.uid() and activo and lider_control);
$$;
revoke all on function public.restr_es_lider_control() from public, anon;
grant execute on function public.restr_es_lider_control() to authenticated;

-- 2) La bitácora de cada restricción -----------------------------------------------------------------------------
create table if not exists public.restricciones_historial (
  id             bigint generated always as identity primary key,
  restriccion_id bigint not null references public.restricciones_rutas(id) on delete cascade,
  accion         text not null check (accion in ('MONTADA', 'CORREGIDA', 'CANCELADA', 'CONGELADA', 'REPROGRAMADA')),
  estado_antes   text,
  estado_despues text,
  fecha_antes    date,
  fecha_despues  date,
  detalle        text,
  motivo         text,
  por_uid        uuid,
  por_nombre     text,
  en             timestamptz not null default now()
);
create index if not exists restricciones_historial_r on public.restricciones_historial (restriccion_id, en);
alter table public.restricciones_historial enable row level security;
revoke all on public.restricciones_historial from anon, authenticated;
grant select on public.restricciones_historial to authenticated;
-- La ve quien ve la restricción (la subconsulta pasa por las políticas de restricciones_rutas)
drop policy if exists restricciones_historial_ver on public.restricciones_historial;
create policy restricciones_historial_ver on public.restricciones_historial for select to authenticated
  using (exists (select 1 from public.restricciones_rutas r where r.id = restriccion_id));

create or replace function public._rr_quien()
returns text language sql stable security definer set search_path to 'public'
as $$
  select coalesce((select nullif(btrim(nombre), '') from public.perfiles where id = auth.uid()), auth.email());
$$;
revoke all on function public._rr_quien() from public, anon, authenticated;

create or replace function public._rr_franja(p_ini time, p_fin time, p_viaje time)
returns text language sql immutable
as $$
  select case
    when p_viaje is not null then 'viaje ' || to_char(p_viaje, 'HH24:MI')
    when p_ini is not null or p_fin is not null
      then coalesce(to_char(p_ini, 'HH24:MI'), '—') || '–' || coalesce(to_char(p_fin, 'HH24:MI'), '—')
    else 'todo el día' end;
$$;

-- 3) El disparador que cuida quién hace qué -------------------------------------------------------------------------
create or replace function public._rr_guarda()
returns trigger language plpgsql security definer set search_path to 'public'
as $$
declare
  v_uid   uuid := auth.uid();
  v_hoy   date := (now() at time zone 'America/Bogota')::date;
  v_admin boolean;
  v_lider boolean;
begin
  -- La base misma (cargas del Excel, consola) y las funciones de los botones (que ya validaron) pasan derecho
  if v_uid is null or coalesce(current_setting('apl.restr_rpc', true), '') = '1' then
    if tg_op = 'DELETE' then return old; end if;
    return new;
  end if;
  v_admin := public.es_admin();
  v_lider := public.restr_es_lider_control();

  if tg_op = 'DELETE' then
    if v_admin then return old; end if;
    raise exception using errcode = '42501',
      message = 'Las restricciones no se borran: se cancelan, con el motivo (el líder de control, o el monitor si es su preliminar).';
  end if;

  if tg_op = 'INSERT' then
    new.creado_por_uid := v_uid;
    new.estado := 'VIGENTE';
    new.levantada_en := null; new.levantada_por := null; new.levantada_motivo := null;
    if coalesce(btrim(new.usuario), '') = '' then new.usuario := public._rr_quien(); end if;
    if not (v_admin or v_lider) and (new.fecha_restriccion is null or new.fecha_restriccion <= v_hoy) then
      raise exception using errcode = '42501',
        message = 'La restricción se monta como PRELIMINAR: la fecha debe ser de mañana en adelante (1 a 3 días antes, para avisar). Una para hoy solo la monta el líder de control.';
    end if;
    return new;
  end if;

  -- UPDATE desde el formulario: quién la montó no cambia; el estado se cambia con los botones
  new.creado_por_uid := old.creado_por_uid;
  if new.estado is distinct from old.estado
     or new.levantada_en is distinct from old.levantada_en
     or new.levantada_por is distinct from old.levantada_por
     or new.levantada_motivo is distinct from old.levantada_motivo then
    if not v_admin then
      raise exception using errcode = '42501',
        message = 'El estado se cambia con los botones Cancelar, Congelar o Reprogramar.';
    end if;
  end if;
  if v_admin then return new; end if;

  if v_lider then
    -- A una definitiva no se le mueve el día ni la hora desde el formulario: se congela y se reprograma
    if old.estado = 'VIGENTE' and old.fecha_restriccion <= v_hoy
       and (new.fecha_restriccion is distinct from old.fecha_restriccion
            or new.hora_inicial is distinct from old.hora_inicial
            or new.hora_finalizacion is distinct from old.hora_finalizacion
            or new.hora_viaje is distinct from old.hora_viaje) then
      raise exception using errcode = '42501',
        message = 'Esta restricción ya es definitiva: para moverle el día o la hora, congélala y reprográmala.';
    end if;
    return new;
  end if;

  -- El monitor: solo SU preliminar, y sigue siendo preliminar
  if old.creado_por_uid is distinct from v_uid then
    raise exception using errcode = '42501',
      message = 'Solo puedes corregir las restricciones que tú montaste. Para las demás, habla con el líder de control.';
  end if;
  if old.estado <> 'VIGENTE' or old.fecha_restriccion <= v_hoy then
    raise exception using errcode = '42501',
      message = 'Esta restricción ya no es preliminar (es definitiva, o está congelada o cancelada): solo el líder de control la cancela, la congela o la reprograma.';
  end if;
  if new.fecha_restriccion is null or new.fecha_restriccion <= v_hoy then
    raise exception using errcode = '42501',
      message = 'La preliminar sigue siendo preliminar: la fecha debe ser de mañana en adelante. Para una de hoy, habla con el líder de control.';
  end if;
  return new;
end $$;
revoke all on function public._rr_guarda() from public, anon, authenticated;

drop trigger if exists restricciones_guarda on public.restricciones_rutas;
create trigger restricciones_guarda before insert or update or delete on public.restricciones_rutas
  for each row execute function public._rr_guarda();

-- La bitácora de lo que se hace desde el formulario (los botones la escriben ellos mismos, con el motivo)
create or replace function public._rr_bitacora()
returns trigger language plpgsql security definer set search_path to 'public'
as $$
begin
  if auth.uid() is null or coalesce(current_setting('apl.restr_rpc', true), '') = '1' then return null; end if;
  if tg_op = 'INSERT' then
    insert into public.restricciones_historial (restriccion_id, accion, estado_despues, fecha_despues, detalle, por_uid, por_nombre)
    values (new.id, 'MONTADA', new.estado, new.fecha_restriccion,
            public._rr_franja(new.hora_inicial, new.hora_finalizacion, case when new.modo = 'VIAJE' then new.hora_viaje end),
            auth.uid(), public._rr_quien());
  elsif new is distinct from old then
    insert into public.restricciones_historial (restriccion_id, accion, estado_antes, estado_despues, fecha_antes, fecha_despues,
                                                detalle, por_uid, por_nombre)
    values (new.id, 'CORREGIDA', old.estado, new.estado, old.fecha_restriccion, new.fecha_restriccion,
            public._rr_franja(new.hora_inicial, new.hora_finalizacion, case when new.modo = 'VIAJE' then new.hora_viaje end),
            auth.uid(), public._rr_quien());
  end if;
  return null;
end $$;
revoke all on function public._rr_bitacora() from public, anon, authenticated;

drop trigger if exists restricciones_bitacora on public.restricciones_rutas;
create trigger restricciones_bitacora after insert or update on public.restricciones_rutas
  for each row execute function public._rr_bitacora();

-- 4) Los botones: Cancelar, Congelar y Reprogramar ------------------------------------------------------------------
-- CANCELAR (mismo nombre que el 🔓 Levantar de sql/233, así la app publicada sigue funcionando): pasa a CANCELADA y deja
-- de bloquear de inmediato. El líder de control y administración, cualquiera; el monitor, solo SU preliminar.
create or replace function public.restriccion_levantar(p_id bigint, p_motivo text)
returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare
  r record;
  v_mot text := btrim(regexp_replace(coalesce(p_motivo, ''), '\s+', ' ', 'g'));
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_quien text;
begin
  if not public.es_sesion_vigente() then
    return jsonb_build_object('ok', false, 'error', 'Tu sesión ya no está vigente: vuelve a entrar.');
  end if;
  select id, estado, fecha_restriccion, creado_por_uid into r from public.restricciones_rutas where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'Esa restricción ya no existe.'); end if;
  if r.estado = 'CANCELADA' then return jsonb_build_object('ok', false, 'error', 'Esa restricción ya estaba cancelada.'); end if;
  if not (public.es_admin() or public.restr_es_lider_control()) then
    if not (public.es_auditor() and r.creado_por_uid = auth.uid() and r.estado = 'VIGENTE' and r.fecha_restriccion > v_hoy) then
      return jsonb_build_object('ok', false, 'error',
        'Solo el líder de control (o administración) cancela esta restricción. El monitor cancela solo sus preliminares, antes de su fecha.');
    end if;
  end if;
  if length(v_mot) < 10 then
    return jsonb_build_object('ok', false, 'error', 'Escribe por qué se cancela (mínimo 10 letras).');
  end if;
  v_quien := public._rr_quien();
  perform set_config('apl.restr_rpc', '1', true);
  update public.restricciones_rutas
     set estado = 'CANCELADA', levantada_en = now(), levantada_por = v_quien, levantada_motivo = left(v_mot, 500)
   where id = p_id;
  insert into public.restricciones_historial (restriccion_id, accion, estado_antes, estado_despues, fecha_antes, fecha_despues,
                                              motivo, por_uid, por_nombre)
  values (p_id, 'CANCELADA', r.estado, 'CANCELADA', r.fecha_restriccion, r.fecha_restriccion, left(v_mot, 500), auth.uid(), v_quien);
  perform set_config('apl.restr_rpc', '', true);
  return jsonb_build_object('ok', true, 'estado_antes', r.estado);
end $function$;
revoke all on function public.restriccion_levantar(bigint, text) from public, anon;
grant execute on function public.restriccion_levantar(bigint, text) to authenticated;

-- CONGELAR: queda en espera (no bloquea) hasta que la reprogramen. Solo el líder de control y administración, y solo
-- mientras la restricción todavía pueda bloquear (preliminar, o definitiva de hoy).
create or replace function public.restriccion_congelar(p_id bigint, p_motivo text)
returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare
  r record;
  v_mot text := btrim(regexp_replace(coalesce(p_motivo, ''), '\s+', ' ', 'g'));
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_quien text;
begin
  if not public.es_sesion_vigente() then
    return jsonb_build_object('ok', false, 'error', 'Tu sesión ya no está vigente: vuelve a entrar.');
  end if;
  if not (public.es_admin() or public.restr_es_lider_control()) then
    return jsonb_build_object('ok', false, 'error', 'Solo el líder de control (o administración) congela restricciones.');
  end if;
  select id, estado, fecha_restriccion into r from public.restricciones_rutas where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'Esa restricción ya no existe.'); end if;
  if r.estado <> 'VIGENTE' then
    return jsonb_build_object('ok', false, 'error', 'Solo se congela una restricción preliminar o definitiva (esta está ' || lower(r.estado) || ').');
  end if;
  if r.fecha_restriccion < v_hoy then
    return jsonb_build_object('ok', false, 'error', 'El día de esa restricción ya pasó: no hay nada que congelar.');
  end if;
  if length(v_mot) < 10 then
    return jsonb_build_object('ok', false, 'error', 'Escribe por qué se congela (mínimo 10 letras).');
  end if;
  v_quien := public._rr_quien();
  perform set_config('apl.restr_rpc', '1', true);
  update public.restricciones_rutas set estado = 'CONGELADA' where id = p_id;
  insert into public.restricciones_historial (restriccion_id, accion, estado_antes, estado_despues, fecha_antes, fecha_despues,
                                              motivo, por_uid, por_nombre)
  values (p_id, 'CONGELADA', 'VIGENTE', 'CONGELADA', r.fecha_restriccion, r.fecha_restriccion, left(v_mot, 500), auth.uid(), v_quien);
  perform set_config('apl.restr_rpc', '', true);
  return jsonb_build_object('ok', true);
end $function$;
revoke all on function public.restriccion_congelar(bigint, text) from public, anon;
grant execute on function public.restriccion_congelar(bigint, text) to authenticated;

-- REPROGRAMAR una congelada: fecha nueva de mañana en adelante (vuelve a ser PRELIMINAR: avisa otra vez y ese día bloquea
-- sola) y, si se quiere, otra franja u otra hora de viaje. Solo el líder de control y administración.
create or replace function public.restriccion_reprogramar(p_id bigint, p_fecha date, p_hora_ini time default null,
    p_hora_fin time default null, p_hora_viaje time default null, p_motivo text default null)
returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare
  r public.restricciones_rutas;
  v_mot text := nullif(btrim(regexp_replace(coalesce(p_motivo, ''), '\s+', ' ', 'g')), '');
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_ini time; v_fin time; v_via time; v_quien text;
begin
  if not public.es_sesion_vigente() then
    return jsonb_build_object('ok', false, 'error', 'Tu sesión ya no está vigente: vuelve a entrar.');
  end if;
  if not (public.es_admin() or public.restr_es_lider_control()) then
    return jsonb_build_object('ok', false, 'error', 'Solo el líder de control (o administración) reprograma restricciones.');
  end if;
  select * into r from public.restricciones_rutas where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'Esa restricción ya no existe.'); end if;
  if r.estado <> 'CONGELADA' then
    return jsonb_build_object('ok', false, 'error', 'Solo se reprograma una restricción congelada.');
  end if;
  if p_fecha is null or p_fecha <= v_hoy then
    return jsonb_build_object('ok', false, 'error', 'La fecha nueva debe ser de mañana en adelante: vuelve a ser preliminar y avisa otra vez.');
  end if;
  v_ini := coalesce(p_hora_ini, r.hora_inicial);
  v_fin := coalesce(p_hora_fin, r.hora_finalizacion);
  v_via := coalesce(p_hora_viaje, r.hora_viaje);
  if v_ini is not null and v_fin is not null and v_fin <= v_ini then
    return jsonb_build_object('ok', false, 'error', 'La hora final debe ser después de la hora inicial.');
  end if;
  v_quien := public._rr_quien();
  perform set_config('apl.restr_rpc', '1', true);
  update public.restricciones_rutas
     set estado = 'VIGENTE', fecha_restriccion = p_fecha, hora_inicial = v_ini, hora_finalizacion = v_fin, hora_viaje = v_via
   where id = p_id;
  insert into public.restricciones_historial (restriccion_id, accion, estado_antes, estado_despues, fecha_antes, fecha_despues,
                                              detalle, motivo, por_uid, por_nombre)
  values (p_id, 'REPROGRAMADA', 'CONGELADA', 'VIGENTE', r.fecha_restriccion, p_fecha,
          public._rr_franja(r.hora_inicial, r.hora_finalizacion, case when r.modo = 'VIAJE' then r.hora_viaje end)
            || ' → ' || public._rr_franja(v_ini, v_fin, case when r.modo = 'VIAJE' then v_via end),
          left(v_mot, 500), auth.uid(), v_quien);
  perform set_config('apl.restr_rpc', '', true);
  return jsonb_build_object('ok', true, 'fecha', p_fecha);
end $function$;
revoke all on function public.restriccion_reprogramar(bigint, date, time, time, time, text) from public, anon;
grant execute on function public.restriccion_reprogramar(bigint, date, time, time, time, text) to authenticated;

-- 5) El aviso de la PRELIMINAR ----------------------------------------------------------------------------------------
-- Al despachador, al escoger el conductor o el móvil: las preliminares que vienen (mismo cruce que restricciones_movil_dia:
-- la de conductor por el nombre, en cualquier móvil; la de puesto por el móvil). No trae datos del propietario.
create or replace function public.restricciones_preliminares(p_movil text, p_conductor text default null)
returns jsonb language sql stable security definer set search_path to 'public'
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', r.id, 'fecha', r.fecha_restriccion, 'hora_ini', r.hora_inicial, 'hora_fin', r.hora_finalizacion,
      'hora_viaje', r.hora_viaje, 'modo', r.modo, 'tabla', r.tabla, 'ruta', r.ruta_restringida,
      'movil', r.vehiculo, 'conductor', r.conductor, 'viaje', r.viajes_hora)
      order by r.fecha_restriccion, r.hora_inicial nulls last, r.id), '[]'::jsonb)
    from public.restricciones_rutas r
   where r.estado = 'VIGENTE'
     and r.fecha_restriccion > (now() at time zone 'America/Bogota')::date
     and (
       ( lower(coalesce(r.tabla, '')) <> 'despachos' and coalesce(trim(p_movil), '') <> '' and trim(r.vehiculo) = trim(p_movil) )
       or ( lower(coalesce(r.tabla, '')) = 'despachos'
            and public._norm_txt(r.conductor) <> ''
            and public._norm_txt(r.conductor) = public._norm_txt(p_conductor) )
     );
$$;
revoke all on function public.restricciones_preliminares(text, text) from public, anon;
grant execute on function public.restricciones_preliminares(text, text) to authenticated;

-- Al conductor, en el link del preoperacional (con su cédula, como el resto de esa página): sus restricciones de hoy
-- (definitivas) y las que vienen (preliminares). Se cruza el nombre por la cédula en los conductores de SONAR (de ahí sale
-- el nombre que escoge el monitor) y por el nombre del Perfil. Solo fecha, horas, etapa y qué incumplió.
create or replace function public.preop_mis_restricciones(p_cedula text)
returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
declare
  v_ced text := regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g');
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_nom text; v_lista jsonb;
begin
  select p.nombre into v_nom from public.perfilsociodemografico p
   where regexp_replace(coalesce(p.cedula, ''), '\D', '', 'g') = v_ced and p.estado = 'ACTIVO' and p.cargo = 'CONDUCTOR'
   limit 1;
  if not found or v_ced = '' then
    return jsonb_build_object('ok', false, 'error', 'Esa cédula no aparece como conductor activo.');
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'fecha', r.fecha_restriccion, 'hora_ini', r.hora_inicial, 'hora_fin', r.hora_finalizacion,
      'etapa', case when r.fecha_restriccion > v_hoy then 'PRELIMINAR' else 'DEFINITIVA' end,
      'novedad', nullif(btrim(r.novedad), ''))
      order by r.fecha_restriccion, r.hora_inicial nulls last, r.id), '[]'::jsonb)
    into v_lista
    from public.restricciones_rutas r
   where r.estado = 'VIGENTE'
     and r.fecha_restriccion >= v_hoy
     and lower(coalesce(r.tabla, '')) = 'despachos'
     and public._norm_txt(r.conductor) <> ''
     and public._norm_txt(r.conductor) in (
           select public._norm_txt(c.nombre) from public.conductores_sonar c
            where regexp_replace(coalesce(c.cedula, ''), '\D', '', 'g') = v_ced
           union select public._norm_txt(v_nom));
  return jsonb_build_object('ok', true, 'restricciones', v_lista);
end $function$;
revoke all on function public.preop_mis_restricciones(text) from public;
grant execute on function public.preop_mis_restricciones(text) to anon, authenticated;

-- 6) 👤 Usuarios: la marca «Líder de control» -------------------------------------------------------------------------
create or replace function public.usuarios_listar()
returns jsonb language sql stable security definer set search_path to 'public'
as $function$
  select coalesce(jsonb_agg(jsonb_build_object(
      'email', p.email, 'nombre', p.nombre, 'rol', p.rol, 'activo', p.activo,
      'vehiculos', case when p.rol='afiliado'
                        then (select count(*) from public.afiliado_vehiculos av where lower(trim(av.afiliado_email))=lower(trim(p.email)))
                        else null end,
      'lider_control', p.lider_control
    ) order by (case p.rol when 'admin' then 0 when 'auditor' then 1 when 'afiliado' then 2 else 3 end), p.nombre), '[]'::jsonb)
  from public.perfiles p
  where public.es_subadmin();
$function$;
-- Estaba abierta a anon desde antes (devolvía vacío por es_subadmin): se cierra igual
revoke all on function public.usuarios_listar() from public, anon;
grant execute on function public.usuarios_listar() to authenticated;

create or replace function public.restr_lider_marcar(p_email text, p_valor boolean)
returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v_n int;
begin
  if not (public.es_admin() and public.es_sesion_vigente()) then
    return jsonb_build_object('ok', false, 'error', 'Solo administración marca al líder de control.');
  end if;
  update public.perfiles set lider_control = coalesce(p_valor, false)
   where lower(btrim(email)) = lower(btrim(coalesce(p_email, ''))) and rol = 'auditor';
  get diagnostics v_n = row_count;
  if v_n = 0 then
    return jsonb_build_object('ok', false, 'error', 'Esa cuenta no es de monitor (auditor): la marca es para monitores.');
  end if;
  return jsonb_build_object('ok', true, 'lider_control', coalesce(p_valor, false));
end $function$;
revoke all on function public.restr_lider_marcar(text, boolean) from public, anon;
grant execute on function public.restr_lider_marcar(text, boolean) to authenticated;
