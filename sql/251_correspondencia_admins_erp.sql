-- 251: los ADMINISTRADORES DEL ERP también son administradores de la CORRESPONDENCIA (17/12/2026).
--
-- Pedido del usuario (17/12): al crear la cuenta de Gestión Humana y Comunicaciones el ERP avisó «quedó creado, pero su
-- correspondencia no, porque usted no es administrador de la correspondencia»; «debes darme los permisos para que los
-- administradores ejecuten esas acciones».
-- Causa: la regla protect_profile_fields (área, rol, marca «📮 Radica entradas y salidas», jefe, aprobador) y las 4
-- políticas y 7 funciones de la correspondencia preguntan is_admin() = «profiles.rol = 'admin'». De los 3 administradores
-- del ERP, 1 figuraba en la correspondencia como «usuario»: la cuenta se creó, pero su área y su marca no se guardaron.
--
-- 1) is_admin(): administrador de la correspondencia O administrador ACTIVO del ERP (es_admin()). Solo la usa la
--    correspondencia (políticas de areas, corr_area_correos, profiles y radicados; funciones corr_* y de radicados).
-- 2) El perfil de correspondencia de cada administrador activo del ERP queda con rol 'admin' (la pantalla
--    📬 Correspondencia lo lee de ahí para mostrar ⚙️ Áreas y usuarios y los botones de administrador).
-- 3) La cuenta de GH y Comunicaciones creada hoy queda como la habría dejado admin_crear_usuario (sql/244): área
--    «Gestión Humana» y la marca «📮 Radica entradas y salidas».
-- Los pasos 2 y 3 pasan por la misma regla protect_profile_fields: se hacen «como» un administrador activo del ERP
-- (request.jwt.claims solo dentro de esta transacción), sin apagar la regla.

-- @@ 1) is_admin(): también los administradores activos del ERP
create or replace function public.is_admin()
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select exists (select 1 from public.profiles where id = auth.uid() and rol = 'admin')
      or public.es_admin();
$function$;

-- @@ 2) y 3) perfiles de correspondencia (como un administrador activo del ERP)
select set_config('request.jwt.claims',
  json_build_object('sub', (select pf.id from public.perfiles pf where pf.rol = 'admin' and pf.activo order by pf.id limit 1),
                    'role', 'authenticated')::text, true);

update public.profiles pr set rol = 'admin'
 where pr.rol <> 'admin'
   and exists (select 1 from public.perfiles pf where pf.id = pr.id and pf.rol = 'admin' and pf.activo);

update public.profiles pr
   set area_id = coalesce(pr.area_id, (select a.id from public.areas a where a.activo
                                        and lower(a.nombre) in ('gestión humana', 'gestion humana') order by a.nombre limit 1)),
       radica_correspondencia = true
 where pr.created_at >= timestamptz '2026-12-17 00:00:00-05'
   and not pr.radica_correspondencia
   and exists (select 1 from public.perfiles pf where pf.id = pr.id and pf.rol = 'gh_comunicaciones');

-- @@ comprobación (solo lectura)
select
  (select count(*) from public.perfiles pf join public.profiles pr on pr.id = pf.id
    where pf.rol = 'admin' and pf.activo and pr.rol = 'admin')                                     as admins_erp_con_admin_corr,
  (select count(*) from public.perfiles pf where pf.rol = 'admin' and pf.activo)                    as admins_erp_activos,
  (select count(*) from public.perfiles pf join public.profiles pr on pr.id = pf.id
    where pf.rol = 'gh_comunicaciones' and pr.radica_correspondencia and pr.area_id is not null)     as ghc_listas,
  (select count(*) from public.perfiles pf where pf.rol = 'gh_comunicaciones')                       as ghc_total;
