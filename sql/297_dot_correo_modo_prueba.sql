-- 297 · Dotación: MODO PRUEBA del correo del acta (sobre sql/296).
--
-- Pedido del usuario (29/12): mientras se prueba en producción (entradas y salidas del Kardex), TODOS los correos de
-- las actas van a UN correo de prueba y a ningún afiliado. Cuando empiecen las entregas de verdad se apaga el modo
-- prueba y el correo vuelve a ir al afiliado (propietario del bus en el parque automotor), como dejó sql/296.
--
-- CÓMO FUNCIONA
--   · El correo de prueba está en Vault con el nombre DOT_CORREO_PRUEBA. Se carga aparte: NO va en este archivo ni en el
--     repositorio, igual que la cédula de pruebas.
--   · Si DOT_CORREO_PRUEBA existe, cada acta firmada en el ERP se manda SOLO a ese correo. También las que en producción
--     no saldrían: administrativos, supernumerarios y buses sin correo. El asunto lleva [PRUEBA] y arriba del acta sale
--     un recuadro «Correo de prueba» que dice a quién iría en producción, o por qué no saldría.
--   · El acta queda con correo_estado 'PRUEBA' y en correo_detalle a quién iría en producción.
--     correo_propietario no se toca.
--   · Sin DOT_CORREO_PRUEBA todo es como en sql/296: solo al afiliado y nunca al conductor ni al administrador.
--
-- PASAR A PRODUCCIÓN (cuando el usuario lo pida):
--   delete from vault.secrets where name = 'DOT_CORREO_PRUEBA';
--   y quitar la cédula de pruebas de dot_cedulas_prueba.
-- Las actas que salieron en PRUEBA no se reenvían solas. Con dot_reenviar_correo(acta) se pueden mandar al afiliado.
--
-- Idempotente. DESHACER: volver a correr la función _dot_enviar_acta de sql/296.
set lock_timeout = '5s';

create or replace function public._dot_enviar_acta(p_acta bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  a public.dot_actas%rowtype;
  v_bus jsonb;
  v_para text[];
  v_modo text[];
  v_prueba boolean;
  v_url text;
  v_estado text;
  v_det text;
  v_asunto text;
  v_aviso text;
  v_html text;
begin
  select * into a from public.dot_actas where id = p_acta;
  if not found then
    return jsonb_build_object('ok', false, 'estado', 'ERROR', 'detalle', 'No existe el acta');
  end if;
  begin
    v_prueba := exists (select 1 from public.dot_cedulas_prueba c where c.cedula = a.cedula);
    v_modo := public._dot_correos(public._dot_secreto('DOT_CORREO_PRUEBA'));
    v_bus := public._dot_bus_acta(a.id);
    if v_prueba then
      v_para := public._dot_correos(a.creado_por);
      v_det := 'Cédula de pruebas: va a quien registró la entrega';
    else
      v_para := coalesce(array(select jsonb_array_elements_text(v_bus->'para')), '{}');
      v_det := coalesce(v_bus->>'motivo', 'Bus hallado por ' || (v_bus->>'via'));
    end if;

    -- MODO PRUEBA: todo va al correo de prueba; se anota a quién iría en producción
    if cardinality(v_modo) > 0 then
      if cardinality(v_para) > 0 then
        v_aviso := 'En producción iría a: <b>' || public._dot_esc(array_to_string(v_para, ', ')) || '</b>'
                || coalesce(' (móvil ' || public._dot_esc(nullif(v_bus->>'movil', '')) || ')', '') || '.';
        v_det := 'Modo prueba. En producción iría a: ' || array_to_string(v_para, ', ') || '. ' || v_det;
      else
        v_aviso := 'En producción <b>no saldría</b>: ' || public._dot_esc(v_det) || '.';
        v_det := 'Modo prueba. En producción no saldría: ' || v_det;
      end if;
      v_para := v_modo;
    end if;

    if cardinality(v_para) = 0 then
      v_estado := 'SIN_DESTINO';
      if v_prueba then
        v_det := 'Cédula de pruebas y quien registró no tiene correo';
      end if;
    else
      v_url := public._dot_secreto('DOT_WEBHOOK_URL');
      if v_url is null then
        v_estado := 'SIN_WEBHOOK';
        v_det := 'Falta cargar el webhook de Dotación (DOT_WEBHOOK_URL). ' || v_det;
      else
        v_asunto := case when v_prueba or v_aviso is not null then '[PRUEBA] ' else '' end
                 || 'Acta de entrega de dotación N.° ' || a.id
                 || coalesce(' · Móvil ' || nullif(v_bus->>'movil', ''), '');
        v_html := public._dot_html_acta(a.id, v_bus);
        if v_aviso is not null then
          v_html := replace(v_html, 'max-width:600px;">',
            'max-width:600px;"><tr><td style="padding:0 0 12px;">'
            || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" border="0" bgcolor="#fff7e6" '
            || 'style="background:#fff7e6;border:2px dashed #f59e0b;border-radius:6px;"><tr>'
            || '<td style="font-family:Arial,Helvetica,sans-serif;font-size:13px;line-height:19px;color:#7c2d12;padding:10px 14px;">'
            || '🧪 <b>CORREO DE PRUEBA</b>: no le llegó a ningún afiliado.<br>' || v_aviso
            || '</td></tr></table></td></tr>');
        end if;
        perform net.http_post(
          url := v_url,
          body := jsonb_build_object('origen', 'dotacion', 'acta', a.id, 'movil', v_bus->>'movil',
                                     'prueba', v_prueba or v_aviso is not null,
                                     'para', array_to_string(v_para, ','), 'cc', '', 'asunto_correo', v_asunto,
                                     'html', v_html),
          params := '{}'::jsonb, headers := jsonb_build_object('Content-Type', 'application/json'),
          timeout_milliseconds := 5000);
        v_estado := case when v_aviso is not null then 'PRUEBA' else 'EN_COLA' end;
      end if;
    end if;
  exception when others then
    v_estado := 'ERROR';
    v_det := left(sqlerrm, 300);
    v_para := '{}';
  end;

  update public.dot_actas
     set correo_estado = v_estado,
         correo_detalle = v_det,
         correo_propietario = case when v_estado = 'EN_COLA' then array_to_string(v_para, ', ') else correo_propietario end,
         correo_enviado_at = case when v_estado in ('EN_COLA', 'PRUEBA') then now() else correo_enviado_at end
   where id = a.id;
  return jsonb_build_object('ok', v_estado in ('EN_COLA', 'PRUEBA'), 'estado', v_estado, 'detalle', v_det,
                            'destinatarios', cardinality(v_para));
end $$;
revoke all on function public._dot_enviar_acta(bigint) from public, anon, authenticated;

comment on column public.dot_actas.correo_estado is 'Correo del acta (sql/296-297): EN_COLA, PRUEBA (modo prueba), SIN_DESTINO, SIN_WEBHOOK o ERROR. Vacío = acta del Excel.';
