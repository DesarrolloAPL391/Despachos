-- 262_centro_costos_administrativos.sql
-- 🏢 CENTRO DE COSTOS DE LOS ADMINISTRATIVOS (21/12/2026, pedido urgente de administración).
-- Al contratar a un administrativo se ELIGE el área de una lista fija y con ella queda su centro
-- de costos (el número). Lista entregada por el usuario: «ENCRIPTAR» = el número, «BASE» = el área.
--
-- MEDIDO ANTES DE TOCAR (21/12): los 70 administrativos activos YA tienen centro_costos y área de
-- esta misma lista, siempre en pareja (101 GERENCIA, 302 TALLER, 801 CONTROL…). Lo que faltaba era
-- que al crear o reingresar no se escribiera a mano. Los conductores no cambian: su centro de costos
-- sale del bus en el parque automotor (sql/257).
--
-- CÓMO QUEDA AMARRADO (trigger perfil_centro_costos_trg):
--   * Solo cuando guarda una persona desde el ERP (auth.uid() con sesión). La sincronización con la
--     hoja de Google del personal (perfil_sync, cron) y la consola no pasan por aquí: no se rompe.
--   * Solo para ADMINISTRATIVO y solo si cambia el centro de costos o el área, si es una persona
--     nueva, si pasa de conductor a administrativo o si se reactiva. Editar otra cosa no exige nada.
--   * Si llega el número, el área se pone sola; si llega solo el área (el reingreso y «Contratar»
--     de Selección mandan el área), el número se pone solo. Si no es de la lista, no deja guardar.

-- ---------------------------------------------------------------------------
-- 1) La lista
-- ---------------------------------------------------------------------------
create table if not exists public.centros_costo (
  codigo text primary key,
  area   text not null unique,
  activo boolean not null default true,
  orden  int
);
comment on table public.centros_costo is
  'Centros de costos de los administrativos: número (codigo) y área. ESPEJO de CENTROS_COSTO_ADMIN en webapp/js/config.js.';

insert into public.centros_costo (codigo, area, orden) values
  ('101', 'GERENCIA', 1),
  ('102', 'ADMINISTRATIVO', 2),
  ('201', 'CONTABILIDAD', 3),
  ('202', 'TESORERIA', 4),
  ('203', 'CARTERA', 5),
  ('204', 'FACTURACION', 6),
  ('205', 'COMPRAS', 7),
  ('301', 'GESTION DE FLOTAS', 8),
  ('302', 'TALLER', 9),
  ('401', 'OPERACIONES', 10),
  ('410', 'RUTAS', 11),
  ('501', 'JURIDICA', 12),
  ('601', 'SEGURIDAD VIAL', 13),
  ('701', 'SALUD OCUPACIONAL', 14),
  ('702', 'CAPACITACION', 15),
  ('703', 'RECURSO HUMANO', 16),
  ('704', 'BIENESTAR Y COMPENSACION', 17),
  ('705', 'DOTACION GENERAL', 18),
  ('801', 'CONTROL', 19)
on conflict (codigo) do update set area = excluded.area, orden = excluded.orden;

alter table public.centros_costo enable row level security;
-- Supabase da TODO a authenticated en tablas nuevas: solo leer (no es un dato sensible).
revoke all on public.centros_costo from public, anon, authenticated;
grant select on public.centros_costo to authenticated;
drop policy if exists cc_leer on public.centros_costo;
create policy cc_leer on public.centros_costo for select to authenticated using (true);

-- Para comparar el área sin tildes, mayúsculas ni espacios de más
create or replace function public._cc_norm(v text)
returns text language sql immutable as $function$
  select btrim(regexp_replace(translate(upper(coalesce(v, '')), 'ÁÉÍÓÚÜÑ', 'AEIOUUN'), '\s+', ' ', 'g'));
$function$;

-- ---------------------------------------------------------------------------
-- 2) El amarre en el Perfil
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
  if auth.uid() is null or new.tipo is distinct from 'ADMINISTRATIVO' then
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
revoke all on function public.perfil_centro_costos() from public, anon, authenticated;

-- BEFORE: corre después de perfil_antes_guardar_trg (los BEFORE van en orden alfabético)
drop trigger if exists perfil_centro_costos_trg on public.perfilsociodemografico;
create trigger perfil_centro_costos_trg
  before insert or update on public.perfilsociodemografico
  for each row execute function public.perfil_centro_costos();
