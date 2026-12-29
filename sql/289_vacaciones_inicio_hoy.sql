-- 289 · Vacaciones de hoy para hoy (28/12/2026)
-- Pedido: «deben hacer vacaciones de hoy para hoy, o sea que se pueda registrar».
-- Antes: por el link (vacaciones.html) la fecha de inicio tenía que ser posterior a hoy.
-- Ahora: puede ser HOY. Una fecha pasada sigue sin pasar por el link. En la app (➕ Registrar de
-- Talento humano) no cambia nada: ya dejaba hoy y hasta 180 días atrás.
-- Las notas del formato siguen igual: menos de 15 días de anticipación queda como alerta, no bloquea.
-- Solo cambia una condición de _vac_crear (misma firma: los permisos se conservan).
-- Para volver atrás: la misma función con  p_inicio <= v_hoy  y el texto «debe ser posterior a hoy».

CREATE OR REPLACE FUNCTION public._vac_crear(p_cedula text, p_periodo text, p_inicio date, p_disfrute integer, p_dinero integer, p_reemplaza text, p_solicitada_por text, p_sabado boolean, p_celular text, p_observacion text, p_origen text, p_por text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_p jsonb := public._vac_persona(p_cedula);
  v_hoy date := (now() at time zone 'America/Bogota')::date;
  v_dis int := coalesce(p_disfrute, 0);
  v_din int := coalesce(p_dinero, 0);
  v_sab boolean;
  v_f jsonb := jsonb_build_object('ok', false);
  v_al text[] := '{}';
  v_per jsonb;
  v_otro int;
  v_id bigint; v_rad int; v_n int;
begin
  if v_p is null then
    return jsonb_build_object('ok', false, 'error', 'Esa persona no está en el Perfil.');
  end if;
  if v_p->>'estado' <> 'ACTIVO' then
    return jsonb_build_object('ok', false, 'error', 'El registro aparece inactivo. Comunícate con Gestión Humana.');
  end if;
  if coalesce(trim(p_periodo), '') = '' then
    return jsonb_build_object('ok', false, 'error', 'Elige el período de vacaciones.');
  end if;
  if v_dis < 0 or v_dis > 30 or v_din < 0 or v_din > 15 or v_dis + v_din = 0 then
    return jsonb_build_object('ok', false, 'error', 'Revisa los días: de disfrute (0 a 30) y en dinero (0 a 15).');
  end if;
  if coalesce(p_solicitada_por, 'EMPLEADO') not in ('EMPLEADO', 'AFILIADO', 'EMPRESA') then
    return jsonb_build_object('ok', false, 'error', 'Quién la solicita no es válido.');
  end if;

  v_sab := coalesce(p_sabado, (v_p->>'sabado_habil')::boolean, false);
  if v_dis > 0 then
    if p_inicio is null then
      return jsonb_build_object('ok', false, 'error', 'Falta la fecha en que empiezan las vacaciones.');
    end if;
    -- sql/289: por el link se puede empezar HOY (antes era desde mañana). Lo pasado sigue sin pasar;
    -- la poca anticipación queda marcada (ANTICIPACION) para que Gestión Humana decida.
    if p_origen = 'LINK' and p_inicio < v_hoy then
      return jsonb_build_object('ok', false, 'error', 'La fecha de inicio no puede ser anterior a hoy.');
    end if;
    if p_inicio < v_hoy - 180 or p_inicio > v_hoy + 365 then
      return jsonb_build_object('ok', false, 'error', 'La fecha de inicio está fuera de rango.');
    end if;
    v_f := public.vacaciones_fechas(p_inicio, v_dis, v_sab);

    -- Dos solicitudes vivas de la misma persona no se pueden cruzar.
    select radicado into v_otro from public.vacaciones v
     where v.cedula = v_p->>'cedula' and v.estado not in ('ANULADO', 'NEGADO')
       and v.fecha_inicio is not null
       and daterange(v.fecha_inicio, v.fecha_fin, '[]') && daterange(p_inicio, (v_f->>'fin')::date, '[]')
     limit 1;
    if v_otro is not null then
      return jsonb_build_object('ok', false, 'error',
        'Ya hay una solicitud de vacaciones que se cruza con esas fechas (radicado # ' || v_otro || ').');
    end if;
  end if;

  -- Freno simple para el link: una persona no radica más de 3 el mismo día.
  if p_origen = 'LINK' then
    select count(1) into v_n from public.vacaciones
     where cedula = v_p->>'cedula' and creado_en > now() - interval '1 day';
    if v_n >= 3 then
      return jsonb_build_object('ok', false, 'error', 'Ya radicaste varias solicitudes hoy. Comunícate con Gestión Humana.');
    end if;
  end if;

  -- Lo que dicen las notas del formato: se marca para Gestión Humana, no bloquea.
  if v_dis > 0 and p_inicio - v_hoy < 15 then v_al := array_append(v_al, 'ANTICIPACION'); end if;
  if v_dis between 1 and 7 then v_al := array_append(v_al, 'MENOS_8'); end if;
  if v_din > 7 then v_al := array_append(v_al, 'DINERO_MAS_7'); end if;
  if v_dis + v_din > 15 then v_al := array_append(v_al, 'MAS_15'); end if;
  select e.value into v_per from jsonb_array_elements(v_p->'periodos') e where e.value->>'texto' = trim(p_periodo);
  if v_per is not null and not (v_per->>'cumplido')::boolean then v_al := array_append(v_al, 'PERIODO_EN_CURSO'); end if;
  if exists (select 1 from public.vacaciones v where v.cedula = v_p->>'cedula' and v.periodo = trim(p_periodo)
               and v.estado not in ('ANULADO', 'NEGADO')) then
    v_al := array_append(v_al, 'PERIODO_REPETIDO');
  end if;

  insert into public.vacaciones
    (cedula, nombre, cargo, area, tipo_personal, codigo, vehiculo, afiliado, flota_propia, req_gerencia,
     periodo, fecha_inicio, dias_disfrute, dias_dinero, fecha_fin, fecha_regreso, sabado_habil, festivos,
     reemplaza, solicitada_por, origen, registrada_por, celular, observacion, anticipacion, alertas)
  values
    (v_p->>'cedula', v_p->>'nombre', v_p->>'cargo', v_p->>'area', v_p->>'tipo', v_p->>'codigo',
     v_p->>'vehiculo', v_p->>'afiliado', (v_p->>'flota_propia')::boolean,
     -- Al conductor de un afiliado lo autoriza el afiliado, no Gerencia (nota del formato).
     not (v_p->>'tipo' = 'CONDUCTOR' and (v_p->>'flota_propia')::boolean is false),
     trim(p_periodo), case when v_dis > 0 then p_inicio end, v_dis, v_din,
     (v_f->>'fin')::date, (v_f->>'regreso')::date, v_sab, coalesce(v_f->'festivos', '[]'::jsonb),
     nullif(trim(coalesce(p_reemplaza, '')), ''), coalesce(p_solicitada_por, 'EMPLEADO'), p_origen, p_por,
     nullif(regexp_replace(coalesce(p_celular, ''), '\D', '', 'g'), ''),
     nullif(trim(coalesce(p_observacion, '')), ''),
     case when v_dis > 0 then p_inicio - v_hoy end, v_al)
  returning id, radicado into v_id, v_rad;

  return jsonb_build_object('ok', true, 'id', v_id, 'radicado', v_rad, 'fin', v_f->'fin',
                            'regreso', v_f->'regreso', 'alertas', to_jsonb(v_al));
end $function$;
