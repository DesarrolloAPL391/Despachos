-- 273 · 🚪 Portería del taller: solo llegadas y salidas (22/12/2026)
-- El usuario: «lo único que debe de ver [portería] son los ingresos de los vehículos y las salidas».
-- El link (taller-porteria.html, sql/272) le mostraba a portería, de cada bus que está en el taller, el paso en que va
-- (por diagnosticar, esperando repuestos, en reparación…), la fecha estimada de salida y de dónde vino la llegada.
-- Ahora la base solo le manda si el bus está «en el taller» o «listo para salir» (lo que necesita para dejarlo salir):
-- ni la etapa, ni la fecha estimada, ni el origen salen de la base hacia el link.
-- Misma firma y mismos permisos (create or replace no los cambia). Nada más cambia.
set lock_timeout = '5s';

create or replace function public.tport_inicio(p_token text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare s record; v_hoy date := (now() at time zone 'America/Bogota')::date;
begin
  select * into s from public._tport_sesion(p_token);
  if s.s_id is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Su sesión terminó. Vuelva a ingresar.'); end if;
  perform public._tcaso_desde_hoja();
  return jsonb_build_object('ok', true, 'debe_cambiar', s.s_debe, 'nombre', s.s_nombre, 'ahora', now(), 'hoy', v_hoy,
    'usuario', (select usuario from public.taller_porteros where id = s.s_id),
    'adentro', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'movil', c.movil, 'placa', c.placa, 'llegada_en', c.llegada_en,
                   'listo', c.listo is not null)
                   order by (c.listo is not null) desc, c.llegada_en)
                 from public.taller_casos c where c.salida_en is null), '[]'::jsonb),
    'hoy_mov', coalesce((select jsonb_agg(m order by (m->>'en')::timestamptz desc) from (
                   select jsonb_build_object('id', c.id, 'movil', c.movil, 'placa', c.placa, 'que', 'LLEGADA', 'en', c.llegada_en,
                          'por', coalesce(c.llegada->>'nombre', ''), 'mio', (c.llegada->>'portero') = s.s_id::text) m
                     from public.taller_casos c where (c.llegada_en at time zone 'America/Bogota')::date = v_hoy
                   union all
                   select jsonb_build_object('id', c.id, 'movil', c.movil, 'placa', c.placa, 'que', 'SALIDA', 'en', c.salida_en,
                          'por', coalesce(c.salida->>'nombre', ''), 'mio', (c.salida->>'portero') = s.s_id::text)
                     from public.taller_casos c where c.salida_en is not null and (c.salida_en at time zone 'America/Bogota')::date = v_hoy
                   limit 200) z), '[]'::jsonb));
end $$;

create or replace function public.tport_bus(p_token text, p_texto text)
returns jsonb language plpgsql volatile security definer set search_path to 'public'
as $$
declare s record; b record; c public.taller_casos; t text := regexp_replace(upper(coalesce(p_texto, '')), '[^A-Z0-9]', '', 'g');
begin
  select * into s from public._tport_sesion(p_token);
  if s.s_id is null then return jsonb_build_object('ok', false, 'sesion', false, 'error', 'Su sesión terminó. Vuelva a ingresar.'); end if;
  if length(t) < 1 or length(t) > 10 then return jsonb_build_object('ok', false, 'error', 'Escriba el número del bus o la placa.'); end if;
  select * into b from public._tport_bus(t);
  if b.o_movil is null then
    return jsonb_build_object('ok', false, 'error', 'Ese bus no está en el parque automotor. Revise el número o escriba la placa.',
      'parecidos', coalesce((select jsonb_agg(jsonb_build_array(btrim(p.numero_interno), p.placa) order by p.numero_interno)
                               from (select numero_interno, placa from public.parque_automotor
                                      where coalesce(estado, 'Activo') <> 'Desvinculado' and t ~ '^\d{2,}$'
                                        and regexp_replace(upper(coalesce(numero_interno, '')), '[^A-Z0-9]', '', 'g') like '%' || t
                                      order by numero_interno limit 6) p), '[]'::jsonb));
  end if;
  if b.o_estado = 'Desvinculado' then
    return jsonb_build_object('ok', false, 'error', format('El bus %s está desvinculado en el parque automotor. Avísele a administración.', b.o_movil));
  end if;
  select * into c from public.taller_casos where movil = b.o_movil and salida_en is null order by id limit 1;
  return jsonb_build_object('ok', true, 'movil', b.o_movil, 'placa', b.o_placa, 'marca', b.o_marca,
    'km_ultimo', (select greatest(max(km), max(salida_km)) from public.taller_casos where movil = b.o_movil),
    'adentro', case when c.id is not null then jsonb_build_object('id', c.id, 'llegada_en', c.llegada_en, 'km', c.km,
                    'listo', c.listo is not null) end);
end $$;

notify pgrst, 'reload schema';

-- Comprobación: mismos permisos que en sql/272 (anon y authenticated pueden llamarlas; validan la sesión por dentro)
select p.proname,
       has_function_privilege('anon', p.oid, 'execute') as anon,
       has_function_privilege('authenticated', p.oid, 'execute') as authenticated,
       pg_get_functiondef(p.oid) !~ '''etapa''|''estimada''|''origen''' as sin_etapa
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.proname in ('tport_inicio', 'tport_bus') order by 1;
