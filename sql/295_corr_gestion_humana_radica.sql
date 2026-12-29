-- 295: Correspondencia — Gestión Humana también radica entradas y salidas, por su ROL (29/12/2026)
--
-- Pedido del usuario (29/12): «quiero que gestión humana también pueda ejecutar entradas y salidas, eso es importante».
-- Hasta hoy radicaban entradas y salidas las cuentas con la marca «📮 Radica» (profiles.radica_correspondencia) y, desde
-- sql/252, el rol Gestión Humana y Comunicaciones. La cuenta de Gestión Humana no tenía la marca: corr_radicar() la frenaba.
-- Igual que sql/252, va por el ROL y no por la marca: corr_radica() = la marca o es_gestion_humana(), que es el rol
-- gestion_humana o gh_comunicaciones ACTIVO en el ERP. Con eso, como quien radica (lo que ya usan estas funciones):
--   * corr_radicar / corr_subir_pendiente / corr_confirmar_envio / corr_pendientes_archivo: radica, sube el archivo que
--     faltaba, reenvía la confirmación y recibe el recordatorio de lo que radicó sin archivo (sql/294).
--   * puede_gestionar_radicado, la política radicados_select y el depósito «adjuntos» (corr_puede_objeto, corr_objeto_nuevo):
--     ve y gestiona TODAS las entradas y salidas (cambiar de área o de estado, adjuntos, historial).
-- Lo que NO cambia: los 📣 comunicados de todas las áreas siguen siendo solo de Gestión Humana y Comunicaciones
-- (es_gh_comunicaciones en puede_gestionar_radicado y radicados_select); aprobar sigue siendo solo de la Gerencia.
-- Si la persona sale del rol o queda inactiva en el ERP, pierde el permiso sola.

create or replace function public.corr_radica()
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select exists (select 1 from public.profiles where id = auth.uid() and radica_correspondencia)
      or public.es_gestion_humana();          -- sql/295: gestion_humana y gh_comunicaciones activos (antes solo gh_comunicaciones)
$function$;
