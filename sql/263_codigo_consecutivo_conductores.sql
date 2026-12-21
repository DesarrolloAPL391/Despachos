-- =============================================================================
-- sql/263 · Código consecutivo automático de los conductores (21/12/2026)
-- =============================================================================
-- Pedido: «en el código sí es bueno que siga el consecutivo que tiene para los conductores, que sea automático».
--
-- Lo que hay: los conductores tienen un número consecutivo (… 2211, 2212) que hasta hoy pone Gestión Humana en la
-- hoja de personal. Los 30 reingresos de conductores desde septiembre recibieron un número NUEVO (no el viejo).
-- Los administrativos llevan «NO APLICA».
--
-- 1) Un conductor que se crea, se reingresa o pasa a conductor DESDE EL ERP sin un número propio recibe el
--    siguiente consecutivo (con candado: dos al tiempo no sacan el mismo). Un administrativo nuevo sin código
--    queda «NO APLICA».
-- 2) Un número escrito a mano no puede ser el de otra persona ni saltarse el consecutivo.
-- 3) La sincronización con la hoja de personal no pasa por aquí: ni la automática (sin sesión) ni «Traer de la
--    hoja» (con la sesión del administrador). Lo de la hoja manda. Se corrige igual el amarre del centro de costos
--    (sql/262): con «Traer de la hoja» un área fuera de la lista habría frenado toda la sincronización.
-- =============================================================================

set lock_timeout = '5s';

-- ¿Este cambio viene de perfil_sync? Lo dice la pila de llamadas (no hace falta tocar perfil_sync)
create or replace function public._perfil_desde_hoja()
returns boolean
language plpgsql
stable
set search_path to 'public'
as $function$
declare
  v text;
begin
  get diagnostics v = pg_context;
  return v ~ 'function (public\.)?perfil_sync\(';
end $function$;
revoke all on function public._perfil_desde_hoja() from public, anon, authenticated;

-- El número más alto de los códigos (solo los que son número, hasta 6 cifras; «NO APLICA» no cuenta)
create or replace function public._perfil_codigo_max()
returns integer
language sql
stable
security definer
set search_path to 'public'
as $function$
  select coalesce(max(btrim(codigo)::int), 0)
    from public.perfilsociodemografico
   where btrim(codigo) ~ '^[0-9]{1,6}$';
$function$;
revoke all on function public._perfil_codigo_max() from public, anon, authenticated;

-- Para mostrar en el formulario qué número le va a tocar. No lo reserva: el que vale es el que pone la base al guardar.
create or replace function public.perfil_codigo_siguiente()
returns integer
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
begin
  if not (public.es_talento_humano() or public.es_gh_comunicaciones()) then
    return null;
  end if;
  return public._perfil_codigo_max() + 1;
end $function$;
revoke all on function public.perfil_codigo_siguiente() from public, anon;
grant execute on function public.perfil_codigo_siguiente() to authenticated;

-- ---------------------------------------------------------------------------
-- El código al guardar en el Perfil
-- ---------------------------------------------------------------------------
create or replace function public.perfil_codigo()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_cod       text := nullif(btrim(coalesce(new.codigo, '')), '');
  v_num       boolean := coalesce(nullif(btrim(coalesce(new.codigo, '')), '') ~ '^[0-9]{1,6}$', false);
  v_reingreso boolean := false;
  v_sig       integer;
begin
  if auth.uid() is null or public._perfil_desde_hoja() then
    return new;   -- la hoja de personal y la consola: lo de la hoja manda
  end if;
  if tg_op = 'UPDATE' then
    -- igual que perfil_despues_guardar: venía retirada y vuelve con una fecha de ingreso posterior
    v_reingreso := new.fecha_ingreso is not null
      and (old.fecha_ingreso is null or new.fecha_ingreso > old.fecha_ingreso)
      and (old.estado = 'INACTIVO' or old.fecha_retiro is not null);
  end if;

  -- 1) El siguiente consecutivo: conductor nuevo sin número, reingreso (si no le pusieron otro) o que pasa a conductor
  if new.tipo = 'CONDUCTOR' and (
       (tg_op = 'INSERT' and not v_num)
    or (tg_op = 'UPDATE' and v_reingreso and new.codigo is not distinct from old.codigo)
    or (tg_op = 'UPDATE' and old.tipo is distinct from 'CONDUCTOR' and not v_num)
  ) then
    perform pg_advisory_xact_lock(hashtext('perfil_codigo_consecutivo'));
    new.codigo := (public._perfil_codigo_max() + 1)::text;
    return new;
  end if;

  -- 2) Un administrativo nuevo sin código: «NO APLICA», como en la hoja
  if tg_op = 'INSERT' and new.tipo = 'ADMINISTRATIVO' and v_cod is null then
    new.codigo := 'NO APLICA';
    return new;
  end if;

  -- 3) Un número puesto o cambiado a mano: que no sea de otra persona ni se salte el consecutivo
  if v_num and (tg_op = 'INSERT' or new.codigo is distinct from old.codigo) then
    if exists (select 1 from public.perfilsociodemografico p
                where btrim(p.codigo) ~ '^[0-9]{1,6}$' and btrim(p.codigo)::int = v_cod::int
                  and p.id is distinct from new.id) then
      raise exception 'El código % ya lo tiene otra persona. Déjelo vacío y la base le pone el siguiente consecutivo.', v_cod
        using errcode = 'P0001';
    end if;
    v_sig := public._perfil_codigo_max() + 1;
    if v_cod::int > v_sig then
      raise exception 'El código % se salta el consecutivo: el siguiente es %. Déjelo vacío y la base lo pone solo.', v_cod, v_sig
        using errcode = 'P0001';
    end if;
    new.codigo := v_cod;
  end if;
  return new;
end $function$;

-- Es de trigger: nadie la llama por su cuenta
revoke all on function public.perfil_codigo() from public, anon, authenticated;

drop trigger if exists perfil_codigo_trg on public.perfilsociodemografico;
create trigger perfil_codigo_trg
  before insert or update on public.perfilsociodemografico
  for each row execute function public.perfil_codigo();

-- ---------------------------------------------------------------------------
-- sql/262 corregido: el amarre del centro de costos tampoco se mete con la sincronización de la hoja
-- ---------------------------------------------------------------------------
create or replace function public.perfil_centro_costos()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_cc   public.centros_costo;
  v_nuevo boolean := tg_op = 'INSERT';
begin
  -- sql/263: la sincronización con la hoja (también «Traer de la hoja» con sesión) no pasa por aquí: lo de la hoja manda
  if auth.uid() is null or new.tipo is distinct from 'ADMINISTRATIVO' or public._perfil_desde_hoja() then
    return new;
  end if;
  if not v_nuevo
     and new.centro_costos is not distinct from old.centro_costos
     and new.area is not distinct from old.area
     and old.tipo is not distinct from new.tipo
     and not (coalesce(old.estado, '') <> 'ACTIVO' and new.estado = 'ACTIVO') then
    return new;   -- no cambió nada de esto: editar el celular de alguien no exige nada
  end if;

  -- 1) Si llegó un número (nuevo o cambiado), manda el número
  if nullif(btrim(coalesce(new.centro_costos, '')), '') is not null
     and (v_nuevo or new.centro_costos is distinct from old.centro_costos) then
    select * into v_cc from public.centros_costo
     where codigo = btrim(new.centro_costos) and activo;
  end if;
  -- 2) Si no, el área (el reingreso y «Contratar» mandan el área)
  if v_cc.codigo is null and nullif(btrim(coalesce(new.area, '')), '') is not null then
    select * into v_cc from public.centros_costo
     where public._cc_norm(area) = public._cc_norm(new.area) and activo;
  end if;
  -- 3) Si no, lo que ya tenía (por ejemplo al reactivar sin tocar estos campos)
  if v_cc.codigo is null and nullif(btrim(coalesce(new.centro_costos, '')), '') is not null then
    select * into v_cc from public.centros_costo
     where codigo = btrim(new.centro_costos) and activo;
  end if;

  if v_cc.codigo is null then
    raise exception 'Elija el centro de costos del administrativo de la lista (por ejemplo 101 · GERENCIA, 801 · CONTROL). «%» no está en la lista.',
      coalesce(nullif(btrim(coalesce(new.centro_costos, '')), ''), nullif(btrim(coalesce(new.area, '')), ''), 'vacío')
      using errcode = 'P0001';
  end if;

  new.centro_costos := v_cc.codigo;
  new.area := v_cc.area;
  return new;
end $function$;
