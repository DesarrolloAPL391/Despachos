-- 284: El taller de APL dibujado en el mapa.
--
-- Lo que pidió el usuario (23/12/2026, después de publicar la portería con entrada y salida por GPS, v438):
--   «puedes dibujar el taller en el mapa es importante».
--
-- Qué hace: una sola función de lectura, taller_mapa(), para el mapa de la app (el en vivo, el flotante y el Recorrido de
-- cada bus usan el mismo mapa). Devuelve la zona que usa el GPS en la puerta del taller (sql/283: el punto, «adentro» hasta
-- r_adentro metros y «la puerta» hasta r_afuera), así el dibujo es SIEMPRE el mismo que usa la base para decidir si un
-- bus entró o salió. A administración, coordinador y taller además les dice qué carros ve el GPS adentro, sus casos
-- abiertos en la bitácora (con la etapa) y los últimos pasos por la puerta. Los demás que ven el mapa (despachadores,
-- auditores y afiliados solo ven los carros de sus rutas o los suyos) reciben solo la zona.
-- Solo lee. Solo authenticated (nunca anon) y con la sesión vigente.

create or replace function public.taller_mapa()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  v_rol text;
  k public.porteria_gps_config;
  v jsonb;
begin
  if not public.es_sesion_vigente() then
    return jsonb_build_object('ok', false, 'error', 'La sesión no está vigente.');
  end if;
  select p.rol into v_rol from public.perfiles p where p.id = auth.uid() and p.activo;
  if v_rol is null or v_rol in ('vigilante', 'lider') then
    return jsonb_build_object('ok', false, 'error', 'Sin permiso.');
  end if;
  select * into k from public.porteria_gps_config where id;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'El taller no tiene zona.');
  end if;
  v := jsonb_build_object('ok', true, 'lat', k.lat, 'lon', k.lon, 'r_adentro', k.r_adentro, 'r_afuera', k.r_afuera,
                          'iniciado', k.iniciado_en, 'ver', false);
  if v_rol not in ('admin', 'coordinador', 'taller') then
    return v;
  end if;
  return v || jsonb_build_object(
    'ver', true,
    -- lo que el GPS ve adentro (con margen en la puerta, sql/283) y cuándo reportó por última vez
    'adentro', (select coalesce(jsonb_agg(jsonb_build_object('movil', e.movil, 'desde', e.desde, 'gps', e.ult_gps, 'dist', e.ult_dist)
                                          order by e.desde nulls last, e.movil), '[]'::jsonb)
                  from public.porteria_gps_estado e where e.adentro),
    -- los carros con caso abierto en la bitácora: el caso más viejo de cada uno, su etapa y cuántos tiene
    'casos', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'movil', c.movil, 'desde', c.llegada_en,
                                                           'etapa', public._tcaso_etapa(c), 'casos', x.n)
                                        order by c.llegada_en), '[]'::jsonb)
                from public.taller_casos c
                join (select movil, count(*) n from public.taller_casos where salida_en is null group by movil) x on x.movil = c.movil
               where c.salida_en is null
                 and not exists (select 1 from public.taller_casos c2
                                  where c2.movil = c.movil and c2.salida_en is null
                                    and (c2.llegada_en, c2.id) < (c.llegada_en, c.id))),
    -- los últimos pasos por la puerta según el GPS (12 horas)
    'pasos', (select coalesce(jsonb_agg(jsonb_build_object('movil', p.movil, 'sentido', p.sentido, 'en', p.en) order by p.en desc), '[]'::jsonb)
                from (select s.movil, s.sentido, s.en from public.porteria_gps_pasos s
                       where s.en >= now() - interval '12 hours' order by s.en desc limit 10) p));
end
$function$;

revoke all on function public.taller_mapa() from public, anon;
grant execute on function public.taller_mapa() to authenticated;
comment on function public.taller_mapa() is 'El taller de APL en el mapa (sql/284): la zona del GPS de la puerta (sql/283); a admin/coordinador/taller, los carros adentro, sus casos y los pasos.';

notify pgrst, 'reload schema';
