-- ============================================================================================
-- 246) Permisos: negar pide el motivo, igual que en vacaciones
--
-- Pedido (16/12/2026): en Permisos y licencias se podía negar sin escribir por qué, aunque la
-- ayuda de la lista dice "Para negar, abre la solicitud (pide el motivo)". En vacaciones ya se
-- exige en la app y en la base (sql/164); aquí se hace lo mismo. El motivo es la nota de quien
-- niega (gh_nota / ger_nota): el empleado la ve en mis-solicitudes.html (sql/171) y sale en el
-- formato F-GH-07.
--
-- Es la MISMA función que está en la base (sql/164, comparada con pg_get_functiondef el
-- 16/12/2026) con una sola regla nueva: p_estado = 'NEGADO' sin nota se rechaza. Aprobar y
-- quitar la decisión (PENDIENTE) siguen sin pedir nota. Al 16/12/2026 hay 29 permisos y
-- ninguno negado sin motivo: no hay nada que corregir hacia atrás.
-- ============================================================================================

create or replace function public.permiso_decidir(
  p_id bigint, p_instancia text, p_estado text, p_nota text default null)
returns jsonb
language plpgsql security definer set search_path to 'public'
as $$
declare
  v_yo   text := lower(coalesce(auth.email(), ''));
  v_nota text := nullif(trim(coalesce(p_nota, '')), '');
  v_est  text := nullif(p_estado, 'PENDIENTE');      -- null = quitar la decisión
begin
  if p_estado not in ('APROBADO', 'NEGADO', 'PENDIENTE') then
    return jsonb_build_object('ok', false, 'error', 'Decision no valida.');
  end if;
  -- Negar sin decir por qué deja a la persona sin saber qué cambiar (igual que vacaciones_decidir).
  if p_estado = 'NEGADO' and v_nota is null then
    return jsonb_build_object('ok', false, 'error', 'Escribe por qué se niega: la persona lo ve al consultar.');
  end if;
  if p_instancia = 'GH' then
    if not public.es_talento_humano() then
      return jsonb_build_object('ok', false, 'error', 'Esta casilla la firma Gestion Humana.');
    end if;
    update public.permisos
       set gh_estado = v_est,
           gh_nota = case when v_est is null then null else v_nota end,
           gh_por  = case when v_est is null then null else v_yo end,
           gh_en   = case when v_est is null then null else now() end
     where id = p_id and anulado_en is null;
  elsif p_instancia = 'GERENCIA' then
    if not public.es_permiso_gerencia() then
      return jsonb_build_object('ok', false, 'error', 'Esta casilla la firma Gerencia.');
    end if;
    update public.permisos
       set ger_estado = v_est,
           ger_nota = case when v_est is null then null else v_nota end,
           ger_por  = case when v_est is null then null else v_yo end,
           ger_en   = case when v_est is null then null else now() end
     where id = p_id and anulado_en is null;
  else
    return jsonb_build_object('ok', false, 'error', 'Instancia no valida.');
  end if;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'No se encontro la solicitud (o esta anulada).');
  end if;
  insert into public.aprobaciones_log (modulo, registro_id, instancia, estado, nota, por)
  values ('PERMISOS', p_id, p_instancia, p_estado, v_nota, v_yo);
  return (select jsonb_build_object('ok', true, 'estado', p.estado) from public.permisos p where p.id = p_id);
end $$;
revoke all on function public.permiso_decidir(bigint, text, text, text) from public, anon;
grant execute on function public.permiso_decidir(bigint, text, text, text) to authenticated;
