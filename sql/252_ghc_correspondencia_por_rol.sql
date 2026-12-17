-- 252: GESTIÓN HUMANA Y COMUNICACIONES maneja la correspondencia POR SU ROL (17/12/2026).
--
-- Pedido del usuario (17/12): «lo que queremos es que esta regla se rompa para que la persona que pongamos en ese rol pueda
-- tener también el manejo de la correspondencia de entrada y salida y los comunicados». Escogió: los comunicados de TODAS
-- las áreas, sin aprobar (aprobar o rechazar sigue siendo solo de la Gerencia, como se decidió el 09/12, sql/239).
--
-- Antes: entradas y salidas dependían de la marca «📮 Radica entradas y salidas» del perfil de correspondencia (la pone
-- un administrador de la correspondencia), y los comunicados solo los de su área o los que creó.
-- Ahora, a quien tenga el rol gh_comunicaciones ACTIVO en el ERP (es_gh_comunicaciones()), sin depender de la marca:
-- 1) corr_radica(): radica, ve y gestiona TODAS las entradas y salidas (como la marca).
-- 2) puede_gestionar_radicado(): ve y gestiona TODOS los comunicados (detalle, historial, adjuntos, mover de área). De ella
--    dependen los adjuntos, el historial, el depósito «adjuntos» (corr_puede_objeto) y el UPDATE de radicados.
-- 3) política radicados_select: los mismos comunicados en las listas.
-- NO cambia: aprobar/rechazar (corr_puede_decidir = Gerencia; el disparador trg_radicados_before_update devuelve el estado
-- si otro lo intenta), el adjunto «final» (solo quien decide), ⚙️ Áreas y usuarios (administradores), anon (sin sesión).

-- @@ 1) corr_radica(): la marca O el rol
create or replace function public.corr_radica()
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select exists (select 1 from public.profiles where id = auth.uid() and radica_correspondencia)
      or public.es_gh_comunicaciones();
$function$;

-- @@ 2) puede_gestionar_radicado(): también todos los comunicados para el rol
create or replace function public.puede_gestionar_radicado(p_radicado_id uuid)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select exists (
    select 1 from public.radicados r
     where r.id = p_radicado_id
       and (public.is_admin()
            or (r.tipo in ('entrada', 'salida') and public.corr_radica())
            or (r.tipo = 'comunicado' and (r.area_actual_id = public.mi_area_id() or r.creado_por = auth.uid()
                                           or public.corr_aprueba() or public.es_gh_comunicaciones()))));
$function$;

-- @@ 3) lo que se ve en las listas (lock_timeout: la tabla es pequeña, pero la usan las dos apps)
set lock_timeout = '4s';
alter policy radicados_select on public.radicados
  using (is_admin()
         or ((tipo = any (array['entrada'::text, 'salida'::text])) and corr_radica())
         or ((tipo = 'comunicado'::text) and ((area_actual_id = mi_area_id()) or (creado_por = auth.uid()) or corr_aprueba()
                                              or es_gh_comunicaciones())));
reset lock_timeout;
