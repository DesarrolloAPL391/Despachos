-- 279: ✍️ FIRMA DEL EMPLEADO EN LA SOLICITUD DE VACACIONES (FO-GH-82).
--
-- Pedido (23/12/2026): "en las vacaciones poner directamente la firma para que el conductor o la persona que pida
-- las vacaciones, firme el documento."
--
--   * vacaciones_firmas: la firma con el dedo de quien pide las vacaciones, aparte de vacaciones (como perfil_firmas y
--     vac_acuerdo_firmas: una imagen por fila volvería pesada la lista). Una por solicitud; no se cambia.
--   * vacaciones_radicar (el link vacaciones.html): recibe p_firma. La página la pide antes de enviar. Si llega sin
--     firma (una página vieja que quedó abierta) la solicitud entra igual y se firma en el papel, como antes.
--   * vacaciones_registrar (Gestión Humana desde la app): p_firma opcional, por si la persona está presente.
--   * El formato impreso pone la firma en la casilla «Empleado» con la fecha y por dónde firmó.
--   * Lee: los mismos que ven las vacaciones (es_vac_ver: Gestión Humana, Gerencia, Nómina, administración).
--   * Se borran las dos funciones de antes (para que PostgREST no tenga dos candidatas); las nuevas tienen p_firma con
--     valor por defecto, así las páginas y la app de antes siguen funcionando igual.
--
-- Deshacer:
--   drop function public.vacaciones_radicar(text, date, text, date, integer, integer, text, text, text, text, text);
--   drop function public.vacaciones_registrar(text, text, date, integer, integer, text, text, boolean, text, text);
--   volver a crear las dos de antes (sql/163-169: las vivas del 23/12 están en el scratchpad docvar/vivo);
--   drop function if exists public._vac_firmar(bigint, text, text, text), public._vac_firma_ok(text);
--   drop table if exists public.vacaciones_firmas;

set lock_timeout = '5s';

-- ---- 1) La firma, aparte ----
create table if not exists public.vacaciones_firmas (
  vacacion_id    bigint primary key references public.vacaciones(id) on delete cascade,
  firma          text not null check (firma like 'data:image/png;base64,%' and length(firma) between 500 and 400000),
  origen         text not null check (origen in ('LINK', 'APP')),
  firmado_en     timestamptz not null default now(),
  registrado_por text                                    -- en la app: quién la tomó (correo); en el link: null
);
comment on table public.vacaciones_firmas is
  'Firma con el dedo del empleado en su solicitud de vacaciones FO-GH-82 (sql/279). Una por solicitud; no se cambia.';
alter table public.vacaciones_firmas enable row level security;
drop policy if exists vacaciones_firmas_ver on public.vacaciones_firmas;
create policy vacaciones_firmas_ver on public.vacaciones_firmas
  for select to authenticated using ((select public.es_vac_ver()));
revoke all on public.vacaciones_firmas from public, anon, authenticated;
grant select on public.vacaciones_firmas to authenticated;

-- ---- 2) ¿Es una firma? (PNG del recuadro: ni vacía ni gigante) ----
create or replace function public._vac_firma_ok(p text)
returns boolean language sql immutable set search_path = public as $$
  select p is not null and p like 'data:image/png;base64,%' and length(p) between 500 and 400000
     and substr(p, 23) ~ '^[A-Za-z0-9+/]+={0,2}$';
$$;

create or replace function public._vac_firmar(p_id bigint, p_firma text, p_origen text, p_por text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_id is null or not public._vac_firma_ok(p_firma) then return; end if;
  insert into vacaciones_firmas (vacacion_id, firma, origen, registrado_por)
  values (p_id, p_firma, p_origen, nullif(p_por, ''))
  on conflict (vacacion_id) do nothing;
end $$;

-- ---- 3) El link: la firma llega con la solicitud ----
drop function if exists public.vacaciones_radicar(text, date, text, date, integer, integer, text, text, text, text);
create or replace function public.vacaciones_radicar(p_cedula text, p_fecha_nacimiento date, p_periodo text, p_inicio date,
  p_dias_disfrute integer, p_dias_dinero integer, p_reemplaza text default null, p_solicitada_por text default 'EMPLEADO',
  p_celular text default null, p_observacion text default null, p_firma text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id jsonb := public._vac_identificar(p_cedula, p_fecha_nacimiento); v_r jsonb;
begin
  if not (v_id->>'ok')::boolean then return v_id; end if;
  -- sql/279: una firma dañada no deja radicar (si no llega firma, entra como antes y se firma en el papel)
  if p_firma is not null and not public._vac_firma_ok(p_firma) then
    return jsonb_build_object('ok', false, 'error', 'No se pudo leer tu firma. Toca «Borrar firma» y firma de nuevo.');
  end if;
  v_r := public._vac_crear(v_id->>'cedula', p_periodo, p_inicio, p_dias_disfrute, p_dias_dinero,
                           left(p_reemplaza, 120), p_solicitada_por, null, p_celular,
                           left(p_observacion, 400), 'LINK', null);
  if coalesce((v_r->>'ok')::boolean, false) and p_firma is not null then
    perform public._vac_firmar((v_r->>'id')::bigint, p_firma, 'LINK', null);
    v_r := v_r || jsonb_build_object('firmada', true);
  end if;
  return v_r - 'id';
end $$;

-- ---- 4) La app (Gestión Humana): firma opcional, si la persona está presente ----
drop function if exists public.vacaciones_registrar(text, text, date, integer, integer, text, text, boolean, text);
create or replace function public.vacaciones_registrar(p_cedula text, p_periodo text, p_inicio date, p_dias_disfrute integer,
  p_dias_dinero integer, p_reemplaza text, p_solicitada_por text, p_sabado_habil boolean, p_observacion text,
  p_firma text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_r jsonb;
begin
  if not public.es_talento_humano() then
    return jsonb_build_object('ok', false, 'error', 'Solo Talento Humano registra vacaciones.');
  end if;
  if p_firma is not null and not public._vac_firma_ok(p_firma) then
    return jsonb_build_object('ok', false, 'error', 'No se pudo leer la firma. Bórrala y que la persona firme de nuevo.');
  end if;
  v_r := public._vac_crear(regexp_replace(coalesce(p_cedula, ''), '\D', '', 'g'), p_periodo, p_inicio,
    p_dias_disfrute, p_dias_dinero, left(p_reemplaza, 120), p_solicitada_por, p_sabado_habil, null,
    left(p_observacion, 400), 'APP', lower(coalesce(auth.email(), '')));
  if coalesce((v_r->>'ok')::boolean, false) and p_firma is not null then
    perform public._vac_firmar((v_r->>'id')::bigint, p_firma, 'APP', lower(coalesce(auth.email(), '')));
    v_r := v_r || jsonb_build_object('firmada', true);
  end if;
  return v_r;
end $$;

-- ---- 5) Permisos ----
revoke all on function public._vac_firma_ok(text) from public, anon, authenticated;
revoke all on function public._vac_firmar(bigint, text, text, text) from public, anon, authenticated;
revoke all on function public.vacaciones_radicar(text, date, text, date, integer, integer, text, text, text, text, text) from public;
grant execute on function public.vacaciones_radicar(text, date, text, date, integer, integer, text, text, text, text, text) to anon, authenticated;
revoke all on function public.vacaciones_registrar(text, text, date, integer, integer, text, text, boolean, text, text) from public, anon;
grant execute on function public.vacaciones_registrar(text, text, date, integer, integer, text, text, boolean, text, text) to authenticated;
