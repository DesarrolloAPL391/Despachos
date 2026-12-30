// Configuración de conexión a Supabase (la anon key es pública por diseño)
export const SUPABASE_URL = 'https://ggbyeftqatnahlpunqek.supabase.co';
export const SUPABASE_ANON_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImdnYnllZnRxYXRuYWhscHVucWVrIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODE2MzU5NzksImV4cCI6MjA5NzIxMTk3OX0.VnJ24ahyhBeWqh38uZoeWFLxQkp_s8Ji9I8HQsYRW60';

// Clave de TomTom para la CAPA DE TRÁFICO del mapa (gratuita: developer.tomtom.com).
// Es una clave pública de cliente, como la anon de Supabase. Déjala vacía para desactivar
// el tráfico. En producción conviene restringirla por dominio en el panel de TomTom.
export const TOMTOM_KEY = '465FQuidHJ1iGwmTWyGQJOkuXO1JF9MU';

export const PAGE_SIZE = 50;

// Versión visible del aplicativo (mantener igual al número de caché en sw.js)
export const APP_VERSION = 'v455';

// Etiqueta para opciones de un FK (string = columna, función = formato libre)
const labelVeh = (r) => `${r.numero ?? ''}${r.placa ? ' · ' + r.placa : ''}`;

// Novedades operativas (tomadas de los datos reales de despachos y tablas)
const NOVEDADES = [
  'PESCA', 'TALLER', 'NO MADRUGA', 'SIN INFORMACION', 'REEMPLAZA OTRO VEHICULO', 'SIN CONDUCTOR', 'SIN ORDEN DE DESPACHO','ERROR DESPACHADOR', 'CAMBIO DE TABLA', 'CAMBIO DE RUTA', 'SUSPENDIDO',
  'REQUERIMIENTO EMPRESA', 'VACACIONES', 'PERMISO', 'CONDUCTOR EN OTRA RUTA', 'CONDUCTOR EN OTRO VEHICULO',
  'INCAPACIDAD EPS', 'CITA MEDICA EPS', 'RESTRICCION MEDICA', 'RESTRICCION OPERACIONAL', 'SINIESTRO VIAL', 'CDA', 'ADELANTADO', 'ABANDONA EL SERVICIO', 'CONGESTION VEHICULAR',
];

export const TABLE_ORDER = [
  'despachos', 'despachos_sonar', 'resumen', 'asistencia', 'horarios', 'puestos', 'perfiles', 'tablas_despacho', 'ubicaciones', 'vehiculosgps',
  'conductores_sonar', 'parque_automotor', 'restricciones_rutas', 'itinerarios', 'perfilsociodemografico', 'perfil_vinculaciones',
  'siniestros',
  'infracciones_transito',   // 🚓 infracciones de tránsito (sql/211) — admin + seguridad vial (04/12/2026)
  'accidentes_transito',     // 💥 accidentes de tránsito (sql/212) — admin + seguridad vial (04/12/2026)
  'pqrsf',
  'eventos_bus',
  'preoperacionales',   // inspeccion preoperacional (sql/127) — por ahora SOLO el admin la ve
];

// Listas unificadas del PERFIL SOCIODEMOGRÁFICO. Las usan el formulario del admin y el link público
// de actualización de datos (actualizar-datos.html), para que los datos no se vuelvan a desordenar.

// Tipos de permiso del formato F-GH-07 (v5) y la LÓGICA de sus soportes (sql/165).
// El papel imprime una lista fija por tipo; aquí cada soporte depende de lo que pasó (el caso) y de
// quién es el familiar (el parentesco), y dice CUÁNDO se puede entregar:
//   YA       existe antes del permiso y se adjunta al radicar: sin él no se radica.
//   DESPUES  solo existe cuando el permiso pasó (la asistencia a la cita, el registro de defunción…)
//            o es una emergencia: se radica sin él y se entrega por el mismo link hasta la fecha límite.
//   OPC      ayuda, pero no se exige.
// Los plazos de ley: luto y paternidad, 30 días desde el hecho (Ley 1280 de 2009, Ley 2114 de 2021).
// Los demás, 5 días desde el regreso. La base valida los mismos tipos, casos y parentescos
// (_perm_regla en sql/165): si se agrega uno aquí, se agrega allá.
const ya = (k, txt) => ({ k, txt, cuando: 'YA' });
const despues = (k, txt, dias = 5, base = 'FIN') => ({ k, txt, cuando: 'DESPUES', dias, base });
const opc = (k, txt) => ({ k, txt, cuando: 'OPC' });

// Con qué se prueba cada parentesco: el registro civil del empleado solo sirve para los padres.
const PAR = {
  'PADRE O MADRE': ['Padre o madre', [['rc_tuyo', 'Tu registro civil de nacimiento (ahí aparecen tus padres)']]],
  'HIJO(A)': ['Hijo(a)', [['rc_hijo', 'Registro civil de nacimiento de tu hijo(a)']]],
  'HIJO(A) ADOPTIVO(A)': ['Hijo(a) adoptivo(a)', [['rc_adopcion', 'Registro civil de nacimiento de tu hijo(a) o la sentencia de adopción']]],
  'HERMANO(A)': ['Hermano(a)', [['rc_tuyo', 'Tu registro civil de nacimiento'],
    ['rc_hermano', 'Registro civil de nacimiento de tu hermano(a)']]],
  'ABUELO(A)': ['Abuelo(a)', [['rc_tuyo', 'Tu registro civil de nacimiento'],
    ['rc_padre', 'Registro civil de nacimiento de tu padre o madre (el hijo de tu abuelo)']]],
  'NIETO(A)': ['Nieto(a)', [['rc_nieto', 'Registro civil de nacimiento de tu nieto(a)'],
    ['rc_hijo', 'Registro civil de nacimiento de tu hijo(a), el padre o la madre de tu nieto']]],
  CONYUGE: ['Cónyuge (esposo o esposa)', [['rc_matrimonio', 'Registro civil de matrimonio']]],
  'COMPANERO(A) PERMANENTE': ['Compañero(a) permanente', [['extrajuicio', 'Declaración extrajuicio de unión marital de hecho']]],
  'HIJASTRO(A)': ['Hijastro(a)', [['union', 'Registro civil de matrimonio o declaración extrajuicio con su padre o madre'],
    ['rc_hijastro', 'Registro civil de nacimiento de tu hijastro(a)']]],
  'SUEGRO(A)': ['Suegro(a)', [['union', 'Registro civil de matrimonio o declaración extrajuicio con tu pareja'],
    ['rc_pareja', 'Registro civil de nacimiento de tu pareja']]],
};
const parentescos = (keys) => keys.map((key) => ({ key, label: PAR[key][0], prueba: PAR[key][1] }));
// Luto: hasta 2º de consanguinidad, 1º de afinidad y 1º civil (Ley 1280 de 2009).
const PAR_LUTO = parentescos(['PADRE O MADRE', 'HIJO(A)', 'HIJO(A) ADOPTIVO(A)', 'HERMANO(A)', 'ABUELO(A)', 'NIETO(A)',
  'CONYUGE', 'COMPANERO(A) PERMANENTE', 'HIJASTRO(A)', 'SUEGRO(A)']);
// Calamidad por hospitalización: los que dice el formato (padres, hijos, cónyuge, hijastros o suegros).
const PAR_CALAMIDAD = parentescos(['PADRE O MADRE', 'HIJO(A)', 'HIJO(A) ADOPTIVO(A)', 'CONYUGE', 'COMPANERO(A) PERMANENTE',
  'HIJASTRO(A)', 'SUEGRO(A)']);
const EMERGENCIA = 'Es una emergencia: radica ya y entrega los soportes en los 5 días siguientes a tu regreso.';
const AUTORIZA_OPC = opc('autorizacion', 'Pantallazo o nota de la autorización de tu jefe (si la tienes)');

// repone: NO = licencia de ley o el permiso ya es la compensación; PREGUNTA = el empleado dice si repone.
// antes: es un permiso que se pide con anticipación (si se radica ya empezado, queda la alerta).
export const PERMISO_TIPOS = [
  { key: 'CITA MEDICA', label: 'Cita médica', icon: '🩺', repone: 'PREGUNTA',
    nota: 'Si el médico te incapacita, la incapacidad se entrega aparte: no es un permiso.',
    casos: [
      { key: 'PROGRAMADA', label: 'Tengo una cita programada', antes: true, soportes: [
        ya('cita', 'Asignación de la cita (mensaje, correo o pantallazo de la EPS)'),
        despues('asistencia', 'Comprobante de asistencia con el horario de atención')] },
      { key: 'URGENCIA', label: 'Fui o voy a urgencias', soportes: [
        despues('urgencias', 'Soporte de la atención de urgencias, con la hora de ingreso y de salida')] }] },
  { key: 'MATERNIDAD O PATERNIDAD', label: 'Licencia de maternidad o paternidad', icon: '👶', repone: 'NO',
    casos: [
      { key: 'MATERNIDAD', label: 'Maternidad', dias: 126,
        ley: 'La licencia de maternidad es de 18 semanas (Ley 2114 de 2021) y empieza una o dos semanas antes de la fecha probable del parto.',
        soportes: [
          ya('cert_medico', 'Certificado médico con el estado de embarazo, la fecha probable del parto y el día en que empieza la licencia'),
          despues('licencia_eps', 'Licencia de maternidad expedida por la EPS', 30, 'INICIO')] },
      { key: 'PATERNIDAD', label: 'Paternidad', dias: 14,
        ley: 'La licencia de paternidad es de 2 semanas desde el nacimiento (Ley 2114 de 2021). El registro civil del bebé se entrega dentro de los 30 días siguientes.',
        soportes: [despues('rc_bebe', 'Registro civil de nacimiento del bebé', 30, 'INICIO')] }] },
  { key: 'PERSONAL', label: 'Personal', icon: '🙋', repone: 'PREGUNTA', antes: true, autoriza: true,
    soportes: [AUTORIZA_OPC] },
  { key: 'MATRIMONIO', label: 'Matrimonio', icon: '💍', repone: 'PREGUNTA', antes: true,
    nota: 'El registro civil existe después de la boda: lo entregas al regresar.',
    soportes: [despues('rc_matrimonio', 'Registro civil o certificado de matrimonio', 30)] },
  { key: 'CALAMIDAD DOMESTICA', label: 'Calamidad doméstica', icon: '🏠', repone: 'PREGUNTA', nota: EMERGENCIA,
    casos: [
      { key: 'HOSPITALIZACION', label: 'Hospitalización de un familiar', parentescos: PAR_CALAMIDAD, soportes: [
        despues('clinica', 'Certificado de la clínica con la fecha y hora de ingreso'),
        despues('doc_paciente', 'Documento de identidad del paciente')] },
      { key: 'DESASTRE', label: 'Desastre en tu vivienda (inundación, incendio, deslizamiento…)', soportes: [
        despues('fotos', 'Fotos del lugar afectado'),
        despues('fachada', 'Foto de frente de la vivienda donde se vea la placa con la dirección')] },
      { key: 'OTRA', label: 'Otra calamidad', soportes: [
        despues('prueba', 'Un documento que pruebe la calamidad (denuncia, constancia o fotos)')] }] },
  { key: 'GRAVE CALAMIDAD DOMESTICA', label: 'Grave calamidad doméstica', icon: '⚠️', repone: 'PREGUNTA', nota: EMERGENCIA,
    casos: [
      { key: 'HOSPITALIZACION', label: 'Hospitalización prolongada de un familiar', parentescos: PAR_CALAMIDAD, prueba: true,
        soportes: [
          despues('clinica', 'Certificado de la clínica con la fecha y hora de ingreso'),
          despues('doc_paciente', 'Documento de identidad del paciente')] },
      { key: 'DESASTRE', label: 'Desastre en tu vivienda (inundación, incendio, deslizamiento…)', soportes: [
        despues('fotos', 'Fotos del lugar afectado'),
        despues('fachada', 'Foto de frente de la vivienda donde se vea la placa con la dirección'),
        despues('predial', 'Copia del impuesto predial, o del contrato de arrendamiento si vives en arriendo')] }] },
  { key: 'LUTO', label: 'Licencia de luto', icon: '🖤', repone: 'NO', habiles: 5,
    parentescos: PAR_LUTO, prueba: { dias: 30, base: 'INICIO' },
    ley: 'La licencia de luto es de 5 días hábiles remunerados (Ley 1280 de 2009). Los soportes se entregan dentro de los 30 días siguientes al fallecimiento.',
    soportes: [
      despues('defuncion', 'Registro civil de defunción (o certificado de defunción)', 30, 'INICIO'),
      opc('cedula_fallecido', 'Copia de la cédula del fallecido (si la tiene)')] },
  { key: 'COMPENSATORIO', label: 'Compensatorio', icon: '⏱️', repone: 'NO',
    casos: [
      { key: 'TIEMPO', label: 'Por tiempo que trabajé de más (domingo, festivo u horas extra)', antes: true, autoriza: true,
        compensa: '¿Qué día trabajaste ese tiempo?', soportes: [AUTORIZA_OPC] },
      { key: 'SEPELIO', label: 'Sepelio de un compañero de trabajo',
        nota: 'Lo autoriza Gerencia en la app: no hay que adjuntar nada. Escribe en el motivo el nombre del compañero.', soportes: [] },
      { key: 'VOTACION', label: 'Por votar (media jornada)', antes: true, compensa: '¿Qué día votaste?',
        ley: 'Por votar tienes media jornada de descanso remunerado dentro del mes siguiente a las elecciones (Ley 403 de 1997).',
        soportes: [ya('cert_electoral', 'Certificado electoral')] },
      { key: 'JURADO', label: 'Por ser jurado de votación (1 día)', antes: true, compensa: '¿Qué día fuiste jurado?',
        ley: 'Como jurado tienes 1 día de descanso remunerado dentro de los 45 días siguientes a las elecciones (Ley 163 de 1994).',
        soportes: [ya('cert_jurado', 'Certificado de jurado de votación')] }] },
  { key: 'ESTUDIO', label: 'Estudio', icon: '🎓', repone: 'PREGUNTA', antes: true,
    soportes: [ya('matricula', 'Matrícula'), ya('cert_estudio', 'Certificado de estudio'), ya('horario', 'Horario de clases')] },
];

// Lo que pide un permiso según su tipo, su caso y el parentesco. Lo usan el link y la app, así la
// lista de soportes que ve el empleado es la misma con la que Gestión Humana revisa.
export function permisoReglas(tipo, caso, parentesco) {
  const T = PERMISO_TIPOS.find((t) => t.key === tipo) || null;
  const C = (T && T.casos && T.casos.find((c) => c.key === caso)) || null;
  const de = (k) => (C && C[k] !== undefined ? C[k] : T ? T[k] : undefined);
  const pars = de('parentescos') || null;
  const P = (pars && pars.find((p) => p.key === parentesco)) || null;
  const soportes = [...(de('soportes') || [])];
  const prueba = de('prueba');
  if (prueba && P) {
    const t = prueba === true ? { dias: 5, base: 'FIN' } : prueba;
    P.prueba.forEach(([k, txt]) => { if (!soportes.some((s) => s.k === k)) soportes.push(despues(k, txt, t.dias, t.base)); });
  }
  return {
    T, C, P, parentescos: pars, soportes,
    repone: de('repone') || 'PREGUNTA', antes: !!de('antes'), autoriza: !!de('autoriza'),
    compensa: de('compensa') || null, ley: de('ley') || null, nota: de('nota') || null,
    dias: de('dias') || null, habiles: de('habiles') || null,
    // Lo que falta elegir para saber qué soportes pedir.
    falta: !T ? 'tipo' : T.casos && !C ? 'caso' : pars && !P ? 'parentesco' : null,
  };
}

// Hasta cuándo se puede entregar un soporte (aaaa-mm-dd). Los de YA debían llegar al radicar.
export function permisoVence(s, desde, hasta, radicado) {
  if (s.cuando === 'OPC') return null;
  const dia = (v) => String(v || '').slice(0, 10);
  if (s.cuando === 'YA') return dia(radicado) || null;
  const d = new Date(`${dia(s.base === 'INICIO' ? desde : hasta)}T12:00:00`);
  if (Number.isNaN(d.getTime())) return null;
  d.setDate(d.getDate() + s.dias);
  return d.toISOString().slice(0, 10);
}

// "¿Quién te reemplaza?" (sql/170): la base manda la lista solo cuando aplica (administrativos que no
// son despachadores ni gestores; null = no se pregunta). Son los administrativos activos, agrupados por
// área y la del empleado primero. El valor es el nombre tal como está en el Perfil.
export function reemplazoOpciones(lista, vacio = '— Todavía no se sabe —') {
  const e = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const nombre = (s) => String(s || '').toLowerCase().replace(/(^|\s)(\S)/g, (m, a, b) => a + b.toUpperCase());
  const frase = (s) => { const t = String(s || '').toLowerCase(); return t.charAt(0).toUpperCase() + t.slice(1); };
  let h = `<option value="">${e(vacio)}</option>`, area;
  (lista || []).forEach((p, i) => {
    if (i === 0 || (p.a || '') !== area) {
      if (i) h += '</optgroup>';
      area = p.a || '';
      h += `<optgroup label="${e(area ? frase(area) : 'Sin área')}">`;
    }
    h += `<option value="${e(p.n)}">${e(nombre(p.n))}${p.c ? ' · ' + e(frase(p.c)) : ''}</option>`;
  });
  return (lista || []).length ? h + '</optgroup>' : h;
}

// ¿Quién te reemplaza?, con la lista partida (pedido del 23/11/2026, sql/201): primero SOLO las
// personas de su área y, de última, "Es de otra área…", que abre una segunda lista con las demás.
// La base marca con m=true a los de su misma área; si todavía no lo manda, su área es la del
// primero de la lista (la base siempre la pone primero). Si no tiene compañeros de área, sale la
// lista completa como antes. Lo elegido se lee con reemplazoValor(), no con sel.value.
export const REEMPLAZO_OTRA = '__otra_area__';
export function montarReemplazo(sel, lista, vacio = '— Todavía no se sabe —') {
  if (!sel) return;
  const todos = Array.isArray(lista) ? lista : [];
  const marca = todos.some((p) => typeof p.m === 'boolean');
  const area0 = todos.length ? (todos[0].a || '') : '';
  const mia = (p) => (marca ? p.m === true : (p.a || '') === area0);
  const propios = todos.filter(mia), otros = todos.filter((p) => !mia(p));
  let w2 = sel._reempOtra || null;
  if (!propios.length || !otros.length) {
    sel.innerHTML = reemplazoOpciones(todos, vacio);
    if (w2) { w2.hidden = true; w2.querySelector('select').innerHTML = ''; }
    sel.onchange = null;
    return;
  }
  sel.innerHTML = reemplazoOpciones(propios, vacio) + `<option value="${REEMPLAZO_OTRA}">➕ Es de otra área…</option>`;
  if (!w2) {
    const wrap = sel.closest('label') || sel.parentNode;
    w2 = document.createElement('label');
    w2.className = wrap.className;            // mismo ancho que el campo de arriba en la grilla
    w2.setAttribute('data-reemp-otra', '');
    w2.append('¿Quién, de otra área? ');
    w2.appendChild(document.createElement('select'));
    wrap.insertAdjacentElement('afterend', w2);
    sel._reempOtra = w2;
  }
  const s2 = w2.querySelector('select');
  s2.innerHTML = reemplazoOpciones(otros, '— Elige a la persona —');
  w2.hidden = true;
  sel.onchange = () => {
    const otra = sel.value === REEMPLAZO_OTRA;
    w2.hidden = !otra;
    if (otra) s2.focus(); else s2.value = '';
  };
}
// Lo que se guarda: la persona elegida, sea de su área o de otra ('' = todavía no se sabe).
export function reemplazoValor(sel) {
  if (!sel) return '';
  if (sel.value !== REEMPLAZO_OTRA) return sel.value;
  return sel._reempOtra ? sel._reempOtra.querySelector('select').value : '';
}

export const PERFIL_LISTAS = {
  tipo: ['CONDUCTOR', 'ADMINISTRATIVO'],
  estado: ['ACTIVO', 'INACTIVO'],
  tipo_ingreso: ['NUEVO', 'REINGRESO', 'PROVEEDOR'],
  tipo_contrato: ['INDEFINIDO', 'FIJO', 'APRENDIZAJE', 'OBRA O LABOR', 'PRESTACIÓN DE SERVICIOS'],
  area: ['OPERATIVA', 'ADMINISTRATIVA', 'CONTROL', 'RUTAS', 'CONTABILIDAD', 'TALLER', 'RECURSO HUMANO', 'GERENCIA',
    'SEGURIDAD VIAL', 'OPERACIONES', 'GESTION DE FLOTAS', 'APRENDIZ',
    // sql/262 (21/12/2026): las áreas de los centros de costos de los administrativos que faltaban
    'ADMINISTRATIVO', 'TESORERIA', 'CARTERA', 'FACTURACION', 'COMPRAS', 'JURIDICA', 'SALUD OCUPACIONAL', 'CAPACITACION',
    'BIENESTAR Y COMPENSACION', 'DOTACION GENERAL'],
  eps: ['SURA', 'SALUD TOTAL', 'NUEVA EPS', 'SAVIA SALUD', 'SANITAS', 'COOSALUD', 'COOMEVA', 'MEDIMÁS', 'COMPENSAR',
    'FAMISANAR', 'CAJACOPI', 'SANIDAD MILITAR', 'FAMILIAR DE COLOMBIA'],
  afp: ['PROTECCIÓN', 'PORVENIR', 'COLPENSIONES', 'COLFONDOS', 'SKANDIA', 'NO APLICA'],
  // Colpensiones no maneja cesantías; el Fondo Nacional del Ahorro sí (sql/222)
  fondo_cesantias: ['PORVENIR', 'PROTECCIÓN', 'COLFONDOS', 'SKANDIA', 'FONDO NACIONAL DEL AHORRO', 'NO APLICA'],
  sexo: ['MASCULINO', 'FEMENINO'],
  tipo_sangre: ['O+', 'O-', 'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-'],
  estado_civil: ['SOLTERO(A)', 'UNIÓN LIBRE', 'CASADO(A)', 'SEPARADO(A)', 'DIVORCIADO(A)', 'VIUDO(A)'],
  si_no: ['SI', 'NO'],
  tipo_vivienda: ['ARRENDADA', 'FAMILIAR', 'PROPIA', 'COMPARTIDA'],
  estrato: ['1', '2', '3', '4', '5', '6'],
  departamento: ['ANTIOQUIA', 'AMAZONAS', 'ARAUCA', 'ATLÁNTICO', 'BOGOTÁ D.C.', 'BOLÍVAR', 'BOYACÁ', 'CALDAS', 'CAQUETÁ',
    'CASANARE', 'CAUCA', 'CESAR', 'CHOCÓ', 'CÓRDOBA', 'CUNDINAMARCA', 'GUAINÍA', 'GUAVIARE', 'HUILA', 'LA GUAJIRA',
    'MAGDALENA', 'META', 'NARIÑO', 'NORTE DE SANTANDER', 'PUTUMAYO', 'QUINDÍO', 'RISARALDA', 'SAN ANDRÉS', 'SANTANDER',
    'SUCRE', 'TOLIMA', 'VALLE DEL CAUCA', 'VAUPÉS', 'VICHADA', 'VENEZUELA'],
  ciudad: ['MEDELLÍN', 'BELLO', 'ITAGÜÍ', 'ENVIGADO', 'SABANETA', 'CALDAS', 'LA ESTRELLA', 'COPACABANA', 'GIRARDOTA',
    'BARBOSA', 'SAN ANTONIO DE PRADO', 'MARINILLA', 'RIONEGRO', 'GUARNE'],
  escolaridad: ['PRIMARIA INCOMPLETA', 'PRIMARIA', 'SECUNDARIA INCOMPLETA', 'BACHILLER', 'TÉCNICO', 'TECNÓLOGO',
    'PROFESIONAL', 'POSGRADO'],
  personas_a_cargo: ['NINGUNA', '1 A 3 PERSONAS', '4 A 6 PERSONAS', 'MÁS DE 6 PERSONAS'],
  parentesco: ['CÓNYUGE/PAREJA', 'MADRE', 'PADRE', 'HERMANO(A)', 'HIJO(A)', 'NOVIO(A)', 'TÍO(A)', 'PRIMO(A)',
    'ABUELO(A)', 'SUEGRO(A)', 'CUÑADO(A)', 'SOBRINO(A)', 'OTRO FAMILIAR', 'AMIGO(A)'],
  categoria_licencia: ['A1', 'A2', 'B1', 'B2', 'B3', 'C1', 'C2', 'C3'],
  estado_restriccion: ['CONDUCTOR NUEVO', 'REINGRESO', 'PROVEEDOR'],   // lo que trae la hoja (sql/288: no es la restricción)
  // Hoja de vida FO-GH-03 (sql/150)
  tipo_documento: ['C.C.', 'T.I.', 'C.E.', 'PPT'],
  libreta_clase: ['PRIMERA CLASE', 'SEGUNDA CLASE', 'NO TIENE'],
  vinculacion_por: ['APL', 'AFILIADO'],
  nivel_estudio: ['BÁSICA PRIMARIA', 'BÁSICA SECUNDARIA', 'MEDIA (BACHILLER)', 'TÉCNICA', 'TECNOLÓGICA', 'UNIVERSITARIA', 'POSGRADO'],
  parentesco_familia: ['CÓNYUGE/PAREJA', 'HIJO', 'HIJA', 'MADRE', 'PADRE', 'HERMANO(A)', 'ABUELO(A)', 'NIETO(A)', 'SUEGRO(A)',
    'OTRO FAMILIAR', 'OTRA PERSONA'],
};
const PL = PERFIL_LISTAS;

// 🏢 Centros de costos de los administrativos (sql/262, 21/12/2026): al contratar se elige el ÁREA y con ella queda
// el número. ESPEJO de la tabla centros_costo (la base vuelve a comprobar y amarra número y área).
export const CENTROS_COSTO_ADMIN = [
  { c: '101', a: 'GERENCIA' }, { c: '102', a: 'ADMINISTRATIVO' }, { c: '201', a: 'CONTABILIDAD' }, { c: '202', a: 'TESORERIA' },
  { c: '203', a: 'CARTERA' }, { c: '204', a: 'FACTURACION' }, { c: '205', a: 'COMPRAS' }, { c: '301', a: 'GESTION DE FLOTAS' },
  { c: '302', a: 'TALLER' }, { c: '401', a: 'OPERACIONES' }, { c: '410', a: 'RUTAS' }, { c: '501', a: 'JURIDICA' },
  { c: '601', a: 'SEGURIDAD VIAL' }, { c: '701', a: 'SALUD OCUPACIONAL' }, { c: '702', a: 'CAPACITACION' },
  { c: '703', a: 'RECURSO HUMANO' }, { c: '704', a: 'BIENESTAR Y COMPENSACION' }, { c: '705', a: 'DOTACION GENERAL' },
  { c: '801', a: 'CONTROL' },
];

// ---- 📋 HOJA DE VIDA FO-GH-03 (sql/150) ----
// Las listas del formato: una fila por estudio, familiar o empleo. Las usan el link del
// colaborador, el de aspirantes y la ficha de Gestión Humana, para que los tres pidan lo mismo.
export const HV_LISTAS = {
  estudios: { label: 'Estudios', uno: 'estudio', max: 10, campos: [
    { k: 'nivel', l: 'Nivel', t: 'enum', o: PL.nivel_estudio, req: true },
    { k: 'institucion', l: 'Institución', req: true },
    { k: 'titulo', l: 'Título obtenido o último grado aprobado' },
    { k: 'fecha_grado', l: 'Fecha de graduación', t: 'date' },
    { k: 'ciudad', l: 'Ciudad' },
    { k: 'departamento', l: 'Departamento', t: 'enum', o: PL.departamento },
    { k: 'contacto', l: 'Sitio web o correo de la institución' },
    { k: 'observaciones', l: 'Observaciones (en curso, incompleto, homologaciones…)' },
  ] },
  familiares: { label: 'Familiares', uno: 'familiar', max: 20, campos: [
    { k: 'nombre', l: 'Nombres y apellidos', req: true },
    { k: 'parentesco', l: 'Parentesco', t: 'enum', o: PL.parentesco_familia, req: true },
    { k: 'edad', l: 'Edad', t: 'number' },
    { k: 'ocupacion', l: 'Ocupación' },
    { k: 'depende', l: '¿Depende económicamente?', t: 'enum', o: PL.si_no, req: true },
    { k: 'convive', l: '¿Convive con usted?', t: 'enum', o: PL.si_no, req: true },
  ] },
  empleos: { label: 'Empleos', uno: 'empleo', max: 8, campos: [
    { k: 'empresa', l: 'Empresa', req: true },
    { k: 'cargo', l: 'Cargo', req: true },
    { k: 'jefe', l: 'Jefe inmediato' },
    { k: 'telefono', l: 'Teléfono', t: 'tel' },
    { k: 'funciones', l: 'Funciones principales', t: 'textarea' },
    { k: 'fecha_ingreso', l: 'Fecha de ingreso', t: 'date' },
    { k: 'fecha_retiro', l: 'Fecha de retiro', t: 'date' },
    { k: 'motivo_retiro', l: 'Motivo de retiro' },
  ] },
};
// "2 años y 3 meses" entre dos fechas YYYY-MM-DD (sin retiro = hasta hoy). Es el "tiempo laborado" del formato.
export function tiempoEntre(desde, hasta) {
  const a = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(desde || '')); if (!a) return '';
  const h = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(hasta || '')) || /^(\d{4})-(\d{2})-(\d{2})/.exec(new Date().toISOString());
  let m = (Number(h[1]) - Number(a[1])) * 12 + (Number(h[2]) - Number(a[2])) - (Number(h[3]) < Number(a[3]) ? 1 : 0);
  if (m < 0) return '';
  const y = Math.floor(m / 12); m %= 12;
  const t = [y ? `${y} año${y === 1 ? '' : 's'}` : '', m ? `${m} mes${m === 1 ? '' : 'es'}` : ''].filter(Boolean).join(' y ');
  return t || 'menos de 1 mes';
}
const _fechaCo = (v) => { const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(v || '')); return m ? `${m[3]}/${m[2]}/${m[1]}` : ''; };
// Una fila de la lista en una línea (Excel y comparación de actualizaciones)
export function hvFilaTexto(lista, f) {
  if (lista === 'estudios') {
    return [f.nivel, f.titulo, f.institucion, _fechaCo(f.fecha_grado), [f.ciudad, f.departamento].filter(Boolean).join(', '), f.observaciones]
      .filter(Boolean).join(' · ');
  }
  if (lista === 'familiares') {
    return [f.nombre, f.parentesco, f.edad ? `${f.edad} años` : '', f.ocupacion,
      f.depende === 'SI' ? 'depende' : '', f.convive === 'SI' ? 'convive' : ''].filter(Boolean).join(' · ');
  }
  return [f.empresa, f.cargo, f.jefe ? `jefe ${f.jefe}` : '', f.telefono,
    f.fecha_ingreso ? `${_fechaCo(f.fecha_ingreso)} a ${f.fecha_retiro ? _fechaCo(f.fecha_retiro) : 'hoy'} (${tiempoEntre(f.fecha_ingreso, f.fecha_retiro)})` : '',
    f.motivo_retiro ? `retiro: ${f.motivo_retiro}` : ''].filter(Boolean).join(' · ');
}
export const hvListaTexto = (lista, arr) => (Array.isArray(arr) ? arr : []).map((f) => hvFilaTexto(lista, f)).join(' | ');
// Los datos del núcleo familiar que el perfil ya tenía (y que alimentan las estadísticas) salen
// de la lista de familiares, para no preguntarle dos veces lo mismo a la persona.
export function hvResumenFamilia(fam) {
  const L = Array.isArray(fam) ? fam : [];
  const edades = (xs) => xs.filter((f) => String(f.edad || '').trim()).map((f) => `${String(f.edad).trim()} AÑOS`).join(', ');
  const pareja = L.find((f) => f.parentesco === 'CÓNYUGE/PAREJA');
  const hijos = L.filter((f) => f.parentesco === 'HIJO'), hijas = L.filter((f) => f.parentesco === 'HIJA');
  const otros = L.filter((f) => !['CÓNYUGE/PAREJA', 'HIJO', 'HIJA'].includes(f.parentesco) && f.depende === 'SI');
  const n = L.filter((f) => f.depende === 'SI').length;
  return {
    personas_a_cargo: n === 0 ? 'NINGUNA' : n <= 3 ? '1 A 3 PERSONAS' : n <= 6 ? '4 A 6 PERSONAS' : 'MÁS DE 6 PERSONAS',
    convive_pareja: pareja ? 'SI' : 'NO',
    nombre_pareja: pareja ? pareja.nombre : '',
    edad_pareja: pareja && pareja.edad ? String(pareja.edad) : '',
    tiene_hijos: hijos.length || hijas.length ? 'SI' : 'NO',
    edades_hijos: edades(hijos),
    edades_hijas: edades(hijas),
    otros_a_cargo: [...new Set(otros.map((f) => f.parentesco))].join(', '),
    edades_otros: edades(otros),
  };
}
// El estudio más alto de la lista llena los campos de educación que el perfil ya tenía
export function hvEstudioPrincipal(est) {
  const L = (Array.isArray(est) ? est : []).filter((e) => e.nivel);
  if (!L.length) return {};
  const e = L.reduce((a, b) => (PL.nivel_estudio.indexOf(b.nivel) > PL.nivel_estudio.indexOf(a.nivel) ? b : a));
  return { escolaridad_detalle: e.titulo || e.nivel, institucion_educativa: e.institucion || '', fecha_ultimo_grado: e.fecha_grado || '',
    ciudad_estudio: e.ciudad || '', departamento_estudio: e.departamento || '' };
}
// Las listas para prellenar el enlace personal: las nuevas si ya existen; si no, armadas con lo que
// el perfil tenía antes (escolaridad, pareja y edades de los hijos, referencia laboral). Así la
// persona completa y corrige en vez de empezar de cero.
const _NIVEL_DE = { 'PRIMARIA INCOMPLETA': 'BÁSICA PRIMARIA', PRIMARIA: 'BÁSICA PRIMARIA', 'SECUNDARIA INCOMPLETA': 'BÁSICA SECUNDARIA',
  BACHILLER: 'MEDIA (BACHILLER)', 'TÉCNICO': 'TÉCNICA', 'TECNÓLOGO': 'TECNOLÓGICA', PROFESIONAL: 'UNIVERSITARIA', POSGRADO: 'POSGRADO' };
export function hvListasDesdePerfil(r) {
  const lleno = (v) => Array.isArray(v) && v.length;
  const estudios = lleno(r.estudios) ? r.estudios
    : (r.escolaridad_detalle || r.institucion_educativa) ? [{ nivel: _NIVEL_DE[r.escolaridad] || '', titulo: r.escolaridad_detalle || '',
      institucion: r.institucion_educativa || '', fecha_grado: r.fecha_ultimo_grado || '', ciudad: r.ciudad_estudio || '',
      departamento: r.departamento_estudio || '' }] : [];
  let familiares = lleno(r.familiares) ? r.familiares : [];
  if (!familiares.length) {
    const edades = (t) => String(t || '').split(',').map((x) => x.replace(/\D/g, '')).filter(Boolean);
    if (r.nombre_pareja) familiares.push({ nombre: r.nombre_pareja, parentesco: 'CÓNYUGE/PAREJA', edad: String(r.edad_pareja || '').replace(/\D/g, ''), convive: 'SI' });
    edades(r.edades_hijos).forEach((e) => familiares.push({ parentesco: 'HIJO', edad: e }));
    edades(r.edades_hijas).forEach((e) => familiares.push({ parentesco: 'HIJA', edad: e }));
  }
  const empleos = lleno(r.empleos) ? r.empleos
    : r.ref_empresa ? [{ empresa: r.ref_empresa, cargo: r.ref_cargo || '', telefono: r.ref_telefono_jefe || '',
      fecha_ingreso: r.ref_fecha_ingreso || '', fecha_retiro: r.ref_fecha_retiro || '' }] : [];
  return { estudios, familiares, empleos };
}
// Qué le falta a la persona de la hoja de vida FO-GH-03 (se pide por el link de actualización).
// La foto y la cédula viven en otras tablas: quien las conoce lo dice con o.sinFoto / o.sinCedula.
export function hojaVidaFaltantes(r, o = {}) {
  const vacia = (v) => !Array.isArray(v) || !v.length;
  return [
    o.sinFoto && 'foto',
    o.sinCedula && 'foto de la cédula',
    !r.tipo_documento && 'tipo de documento',
    !r.lugar_nacimiento && 'lugar de nacimiento',
    r.sexo === 'MASCULINO' && !r.libreta_militar_clase && 'libreta militar',
    vacia(r.estudios) && 'estudios',
    vacia(r.familiares) && 'familia',
    (r.experiencia_anios == null || r.experiencia_anios === '') && 'información laboral',
    vacia(r.empleos) && 'experiencia laboral',
    !r.declaracion_aceptada_en && 'firma de la declaración',
  ].filter(Boolean);
}
// 7. ESPACIO EXCLUSIVO DEL EMPLEADOR: uno por vinculación (perfil_vinculaciones.seleccion)
const _ANTEC = ['SIN ANTECEDENTES', 'CON ANTECEDENTES'];
export const PERFIL_SELECCION = [
  { grupo: 'Información general', campos: [
    { k: 'fecha', l: 'Fecha', t: 'date' }, { k: 'area', l: 'Área', t: 'enum', o: PL.area },
    { k: 'filtro1', l: 'Proceso de selección · Filtro I' }, { k: 'filtro2', l: 'Filtro II' },
    { k: 'responsable', l: 'Responsable' }] },
  { grupo: 'Validaciones internas', campos: [
    { k: 'vinculado_antes', l: '¿Ha estado vinculado anteriormente (APL)?', t: 'enum', o: PL.si_no },
    { k: 'motivo_retiro_anterior', l: 'Motivo de retiro (si aplica)' },
    { k: 'runt_licencia', l: 'RUNT / Licencia N°' },
    { k: 'estado', l: 'Estado del proceso', t: 'enum', o: ['APROBADO', 'NO APROBADO'] }] },
  { grupo: 'Verificación de antecedentes', antecedentes: true, campos: [
    { k: 'procuraduria', l: 'Procuraduría', o: _ANTEC }, { k: 'contraloria', l: 'Contraloría', o: _ANTEC },
    { k: 'policia', l: 'Policía', o: _ANTEC }, { k: 'simit', l: 'SIMIT', o: ['SIN MULTAS', 'CON MULTAS PENDIENTES', 'CON ACUERDO DE PAGO'] }] },
  { grupo: 'Multas y observaciones', campos: [
    { k: 'acuerdo_pago', l: '¿Presenta acuerdo de pago?', t: 'enum', o: PL.si_no },
    { k: 'fotomultas', l: '¿Registra fotomultas?', t: 'enum', o: PL.si_no },
    { k: 'observaciones', l: 'Observaciones generales', t: 'textarea' }] },
  { grupo: 'Aprobaciones', campos: [
    { k: 'aprob_gerencia', l: 'Aprobado por Gerencia' }, { k: 'aprob_gerencia_fecha', l: 'Fecha', t: 'date' },
    { k: 'aprob_afiliado', l: 'Aprobado por el afiliado' }, { k: 'aprob_afiliado_fecha', l: 'Fecha', t: 'date' },
    { k: 'aprob_junta', l: 'Aprobado por Junta Directiva (si aplica)' }, { k: 'aprob_junta_fecha', l: 'Fecha', t: 'date' },
    { k: 'comentarios', l: 'Comentarios de aprobación', t: 'textarea' }] },
];

// Verificación de antecedentes obligatoria por ingreso (sql/166). Desde esta fecha de ingreso, cada
// entidad necesita resultado, fecha y el documento de la consulta, y la firma de Gestión Humana; sin
// ella el ingreso no se aprueba. SIMIT solo para cargos de conducción (lo dice el formato).
// Espejo de _antec_desde, _antec_conductor y _antec_faltan en la base: si cambia uno, cambia el otro.
export const ANTECEDENTES_DESDE = '2026-11-01';
export const ANTECEDENTES_ENT = [['procuraduria', 'Procuraduría'], ['contraloria', 'Contraloría'], ['policia', 'Policía'], ['simit', 'SIMIT']];
export const antecedentesObligatoria = (v) => !!(v && v.fecha_ingreso && String(v.fecha_ingreso).slice(0, 10) >= ANTECEDENTES_DESDE);
export const antecedentesEsConductor = (v) => !!v && (v.tipo === 'CONDUCTOR' || /conduct/i.test(v.cargo || ''));
export function antecedentesFaltan(sel, conductor) {
  const s = sel || {}, falta = [];
  ANTECEDENTES_ENT.forEach(([k, l]) => {
    if (k === 'simit' && !conductor) return;
    if (!String(s[k + '_resultado'] || '').trim()) falta.push(`${l}: resultado`);
    if (!String(s[k + '_fecha'] || '').trim()) falta.push(`${l}: fecha`);
    if (!s[k + '_doc'] || typeof s[k + '_doc'] !== 'object') falta.push(`${l}: documento`);
  });
  return falta;
}

// Aprobación de ingresos (sql/167): lo que Gestión Humana chequea antes de su visto bueno. Los de
// conducción solo para esos cargos. La verificación de antecedentes no está aquí: sale de la firma
// de la sección 7 (sql/166). Espejo de _ing_requisitos en la base: si cambia uno, cambia el otro.
export const INGRESO_REQUISITOS = [
  { k: 'hoja_vida', l: 'Hoja de vida FO-GH-03 y documentos personales (cédula, certificados)' },
  { k: 'referencias', l: 'Referencias laborales verificadas' },
  { k: 'entrevista', l: 'Entrevista con Gestión Humana' },
  { k: 'examen_medico', l: 'Examen médico de ingreso con concepto apto' },
  { k: 'seguridad_social', l: 'Afiliación a EPS, pensión, ARL y caja de compensación' },
  { k: 'contrato', l: 'Contrato de trabajo firmado' },
  { k: 'licencia', l: 'Licencia de conducción vigente, verificada en el RUNT', conductor: true },
  { k: 'psicotecnicas', l: 'Pruebas psicotécnica y psicosensométrica', conductor: true },
  { k: 'prueba_manejo', l: 'Prueba de manejo aprobada', conductor: true },
];
export const ingresoRequisitos = (conductor) => INGRESO_REQUISITOS.filter((r) => !r.conductor || conductor);

// ---- 🧑‍✈️ PROCESO DE ASPIRANTES A CONDUCTOR (sql/77) ----
// Lo usan el link público (trabaja-con-nosotros.html) y la pantalla del admin.
export const ASPIRANTE_LISTAS = {
  vehiculos: ['BUS', 'BUSETA', 'MICROBÚS', 'CAMIÓN', 'TAXI', 'CAMIONETA'],
  como_se_entero: ['REFERIDO POR UN CONDUCTOR O EMPLEADO', 'REDES SOCIALES', 'PORTAL DE EMPLEO', 'AVISO EN LA EMPRESA', 'OTRO'],
  disponibilidad: ['INMEDIATA', 'EN 15 DÍAS', 'EN 1 MES O MÁS'],
  // Documentos que sube el aspirante (máx. 15 archivos en total, lo controla el servidor)
  documentos: [
    { key: 'cedula', label: 'Cédula (ambas caras)', req: true, max: 2 },
    { key: 'licencia', label: 'Licencia de conducción (ambas caras)', req: true, max: 2 },
    { key: 'hoja_vida', label: 'Hoja de vida', max: 2 },
    { key: 'certificados', label: 'Certificados laborales', max: 3 },
    { key: 'antecedentes', label: 'Antecedentes (Policía, Procuraduría, Contraloría, SIMIT)', max: 4 },
    { key: 'otros', label: 'Otros documentos', max: 2 },
  ],
  // Documentos que agrega el admin durante el proceso (resultados de pruebas, exámenes, contrato)
  documentos_admin: [
    { key: 'antecedentes', label: 'Antecedentes consultados' },
    { key: 'psicotecnicas', label: 'Resultado psicotécnicas' },
    { key: 'prueba_manejo', label: 'Formato prueba de manejo' },
    { key: 'examen_medico', label: 'Examen médico de ingreso' },
    { key: 'visita_domiciliaria', label: 'Visita domiciliaria' },
    { key: 'contrato', label: 'Contrato firmado' },
    { key: 'otros', label: 'Otros documentos' },
  ],
  motivos_descarte: ['DOCUMENTOS INCOMPLETOS O NO VÁLIDOS', 'LICENCIA NO VÁLIDA O VENCIDA', 'ANTECEDENTES', 'MULTAS O COMPARENDOS PENDIENTES',
    'NO APROBÓ ENTREVISTA O PSICOTÉCNICAS', 'NO APROBÓ LA PRUEBA DE MANEJO', 'NO APTO EN EXAMEN MÉDICO', 'VISITA DOMICILIARIA NO FAVORABLE',
    'NO ASISTIÓ O NO RESPONDE', 'DESISTIÓ', 'OTRO'],
};
// Etapas en orden, con su lista de chequeo (cada ítem: ✅ cumple / ❌ no cumple / N/A) y datos extra.
// filtro = a cuál de los 3 filtros del libro de GH pertenece (sql/229); solo = la hace solo ese tipo de cargo.
export const ASPIRANTE_ETAPAS = [
  { key: 'DOCUMENTOS', icon: '📄', label: 'Documentos y antecedentes', corto: 'Documentos', filtro: 1,
    checks: [['hoja_vida', 'Hoja de vida'], ['cedula', 'Cédula'], ['licencia', 'Licencia C2/C3 vigente (verificada en RUNT)'],
      ['policia', 'Antecedentes Policía Nacional'], ['procuraduria', 'Antecedentes Procuraduría'], ['contraloria', 'Antecedentes Contraloría'],
      ['simit', 'SIMIT sin multas pendientes'], ['referencias', 'Certificados y referencias laborales verificadas']] },
  { key: 'ENTREVISTA', icon: '🗣️', label: 'Entrevista y psicotécnicas', corto: 'Entrevista', filtro: 1,
    checks: [['entrevista', 'Entrevista con Gestión Humana'], ['psicotecnica', 'Prueba psicotécnica'], ['psicosensometrica', 'Prueba psicosensométrica']],
    campos: [{ key: 'entrevistador', label: 'Entrevistó', type: 'text' }, { key: 'concepto', label: 'Concepto / puntaje', type: 'text' }] },
  { key: 'APROBACION', icon: '🏛️', label: 'Aprobación de Gerencia y Junta', corto: 'Aprobación', filtro: 2,
    checks: [['gerencia', 'Aval de Gerencia'], ['junta', 'Aval de la Junta Directiva (si aplica)'], ['afiliado', 'El afiliado está de acuerdo (conductores)']],
    campos: [{ key: 'acta', label: 'Acta o correo de la aprobación', type: 'text' }] },
  { key: 'MANEJO', icon: '🚌', label: 'Prueba de manejo', corto: 'Manejo', filtro: 3, solo: 'CONDUCTOR',
    checks: [['conduccion', 'Conducción en ruta'], ['maniobras', 'Maniobras, reversa y parqueo'], ['normas', 'Normas de tránsito y trato al pasajero']],
    campos: [{ key: 'instructor', label: 'Instructor', type: 'text' }, { key: 'movil', label: 'Móvil usado', type: 'text' },
      { key: 'calificacion', label: 'Calificación (0 a 100)', type: 'number' }] },
  { key: 'MEDICOS', icon: '🩺', label: 'Médicos y visita domiciliaria', corto: 'Médicos', filtro: 3,
    checks: [['examen_medico', 'Examen médico de ingreso'], ['visita', 'Visita domiciliaria'], ['estudio_seguridad', 'Estudio de seguridad']],
    campos: [{ key: 'concepto_medico', label: 'Concepto médico', type: 'enum', options: ['APTO', 'APTO CON RESTRICCIONES', 'NO APTO'] }] },
];
// Los 3 filtros del libro de Gestión Humana (de ahí salen los indicadores de hojas de vida)
export const ASPIRANTE_FILTROS = [
  { n: 1, label: '1er filtro · Gestión Humana', corto: 'GH' },
  { n: 2, label: '2º filtro · Gerencia y Junta', corto: 'Gerencia / Junta' },
  { n: 3, label: '3er filtro · Exámenes y prueba', corto: 'Exámenes' },
];
// Por dónde llegó una hoja de vida que Gestión Humana registra a mano (sql/229 aspirante_registrar)
export const ASPIRANTE_ORIGENES = [['PAPEL', '📄 En papel'], ['WHATSAPP', '💬 WhatsApp'], ['CORREO', '✉️ Correo'],
  ['REFERIDO', '🤝 Referido'], ['PORTAL', '🌐 Portal de empleo'], ['OTRO', 'Otro']];
// Datos de la inscripción, en el orden en que se muestran y se exportan
export const ASPIRANTE_CAMPOS = [
  { grupo: 'Contacto y vivienda', campos: [['celular', 'Celular'], ['telefono', 'Otro teléfono'], ['correo', 'Correo'], ['direccion', 'Dirección'],
    ['barrio', 'Barrio'], ['localidad_comuna', 'Localidad / comuna'], ['ciudad', 'Municipio'], ['departamento', 'Departamento'], ['estrato', 'Estrato'],
    ['tipo_vivienda', 'Tipo de vivienda']] },
  { grupo: 'Licencia y experiencia', campos: [['categoria_licencia', 'Categoría de licencia'], ['numero_licencia', 'Número de licencia'],
    ['licencia_expedicion', 'Expedición de la licencia'], ['licencia_vencimiento', 'Vencimiento de la licencia'], ['restricciones_licencia', 'Restricciones de la licencia'],
    ['experiencia_anios', 'Años de experiencia (servicio público)'], ['vehiculos_conducidos', 'Vehículos que ha conducido'],
    ['comparendos_pendientes', '¿Tiene comparendos pendientes?'], ['trabajo_antes_apl', '¿Trabajó antes en APL?'], ['disponibilidad', 'Disponibilidad'],
    ['como_se_entero', '¿Cómo se enteró?'], ['referido_por', 'Referido por']] },
  { grupo: 'Datos personales', campos: [['tipo_documento', 'Tipo de documento'], ['lugar_nacimiento', 'Lugar de nacimiento'], ['sexo', 'Sexo'],
    ['tipo_sangre', 'Tipo de sangre'], ['estado_civil', 'Estado civil'], ['uso_lentes', '¿Usa lentes?'],
    ['libreta_militar_clase', 'Libreta militar'], ['libreta_militar', 'N° de libreta militar'], ['ocupacion_actual', 'Ocupación actual'],
    ['eps', 'EPS'], ['afp', 'Fondo de pensiones'], ['escolaridad', 'Escolaridad'], ['escolaridad_detalle', 'Último grado o título'],
    ['institucion_educativa', 'Institución educativa'], ['estudios', 'Estudios']] },
  { grupo: 'Núcleo familiar', campos: [['personas_a_cargo', 'Personas a cargo'], ['convive_pareja', '¿Tiene pareja?'], ['nombre_pareja', 'Nombre de la pareja'],
    ['edad_pareja', 'Edad de la pareja'], ['tiene_hijos', '¿Tiene hijos?'], ['edades_hijos', 'Edades de los hijos'], ['edades_hijas', 'Edades de las hijas'],
    ['otros_a_cargo', 'Otras personas a cargo'], ['edades_otros', 'Edades de otras personas a cargo'], ['familiares', 'Familiares']] },
  { grupo: 'Contacto de emergencia', campos: [['emergencia_nombre', 'Nombre'], ['emergencia_parentesco', 'Parentesco'],
    ['emergencia_telefono1', 'Teléfono 1'], ['emergencia_telefono2', 'Teléfono 2'], ['emergencia_direccion', 'Dirección'],
    ['emergencia2_nombre', 'Contacto 2'], ['emergencia2_parentesco', 'Parentesco (contacto 2)'], ['emergencia2_telefono1', 'Teléfono (contacto 2)'],
    ['emergencia2_telefono2', 'Otro teléfono (contacto 2)'], ['emergencia2_direccion', 'Dirección (contacto 2)']] },
  { grupo: 'Información y experiencia laboral', campos: [['trayectoria_laboral', 'Trayectoria laboral'],
    ['vinculado_antes_detalle', 'Área, cargo o afiliado (si estuvo en APL)'], ['laboro_exterior', '¿Trabajó fuera del país?'],
    ['exterior_detalle', 'País(es) y actividad'], ['periodo_sin_vinculacion', 'Período más largo sin trabajo'],
    ['actividades_sin_vinculacion', 'Qué hacía en ese período'], ['empleos', 'Empleos'], ['experiencia_observaciones', 'Observaciones']] },
  { grupo: 'Declaración y firma', campos: [['declaracion_aceptada_en', 'Firmó la declaración y la autorización de antecedentes'],
    ['declaracion_firma', 'Firma'], ['declaracion_no_firma_motivo', 'Motivo de no firma']] },
  { grupo: 'Referencias', campos: [['ref_empresa', 'Última empresa'], ['ref_cargo', 'Cargo'], ['ref_nombre_jefe', 'Jefe inmediato'],
    ['ref_telefono_jefe', 'Teléfono del jefe'], ['ref_fecha_ingreso', 'Fecha de ingreso'], ['ref_fecha_retiro', 'Fecha de retiro'],
    ['ref_motivo_retiro', 'Motivo de retiro'], ['refp_nombre', 'Referencia personal'], ['refp_parentesco', 'Relación'], ['refp_telefono', 'Teléfono referencia personal']] },
];

// Años cumplidos entre una fecha (YYYY-MM-DD) y otra (por defecto hoy)
function aniosEntre(desde, hasta) {
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(desde || '')); if (!m) return '';
  const h = hasta ? new Date(String(hasta).slice(0, 10) + 'T12:00:00') : new Date();
  let a = h.getFullYear() - Number(m[1]);
  if (h.getMonth() + 1 < Number(m[2]) || (h.getMonth() + 1 === Number(m[2]) && h.getDate() < Number(m[3]))) a--;
  return a >= 0 && a < 120 ? a : '';
}
export const edadPerfil = (r) => aniosEntre(r.fecha_nacimiento);
export const antiguedadPerfil = (r) => aniosEntre(r.fecha_ingreso, r.fecha_retiro);

// 🚫 Etapa de una restricción (sql/303). No se guarda: sale de la fecha. VIGENTE con fecha de mañana en adelante =
// PRELIMINAR (avisa, no bloquea); VIGENTE de hoy o antes = DEFINITIVA (ese día bloquea sola). CONGELADA y CANCELADA no
// bloquean. «hoy» es el de Colombia.
export const hoyColombia = () => new Date().toLocaleDateString('en-CA', { timeZone: 'America/Bogota' });
export const restrEtapa = (r, hoy) => {
  const e = String((r && r.estado) || 'VIGENTE').toUpperCase();
  if (e !== 'VIGENTE') return e;
  const dia = r && r.fecha_restriccion ? String(r.fecha_restriccion).slice(0, 10) : '';
  return dia && dia > (hoy || hoyColombia()) ? 'PRELIMINAR' : 'DEFINITIVA';
};
// Campos de la ficha del empleado (se reutilizan para exportar TODO a Excel)
const PERFIL_FIELDS = [
  { key: 'cedula', label: 'Cédula', type: 'text', required: true, section: 'Identificación', hint: 'Solo números. Es la llave de la persona: no se repite.' },
  { key: 'tipo_documento', label: 'Tipo de documento', type: 'enum', options: PL.tipo_documento, section: 'Identificación' },
  { key: 'nombre', label: 'Apellidos y nombre', type: 'text', required: true, section: 'Identificación' },
  { key: 'tipo', label: 'Tipo de empleado', type: 'enum', options: PL.tipo, required: true, section: 'Identificación' },
  { key: 'estado', label: 'Estado', type: 'enum', options: PL.estado, required: true, section: 'Identificación', hint: 'Al retirar a alguien: INACTIVO + fecha de retiro. Al reintegrarlo: ACTIVO + la nueva fecha de ingreso (queda en el historial).' },
  { key: 'codigo', label: 'Código', type: 'text', section: 'Identificación' },
  { key: 'correo', label: 'Correo electrónico', type: 'text', section: 'Identificación' },
  { key: 'celular', label: 'Celular', type: 'text', section: 'Identificación' },
  { key: 'telefono', label: 'Teléfono fijo', type: 'text', section: 'Identificación' },
  { key: 'fecha_ingreso', label: 'Fecha de ingreso', type: 'date', required: true, section: 'Laboral' },
  { key: 'fecha_retiro', label: 'Fecha de retiro', type: 'date', section: 'Laboral' },
  { key: 'tipo_ingreso', label: 'Tipo de ingreso', type: 'enum', options: PL.tipo_ingreso, section: 'Laboral' },
  { key: 'tipo_contrato', label: 'Tipo de contrato', type: 'enum', options: PL.tipo_contrato, section: 'Laboral' },
  { key: 'cargo', label: 'Cargo', type: 'text', required: true, section: 'Laboral' },
  { key: 'area', label: 'Área', type: 'enum', options: PL.area, section: 'Laboral' },
  { key: 'salario', label: 'Salario', type: 'number', min: 0, section: 'Laboral' },
  { key: 'centro_costos', label: 'Centro de costos', type: 'text', section: 'Laboral' },
  { key: 'nombre_propietario', label: 'Nombre propietario (vehículo / empleador)', type: 'text', section: 'Laboral' },
  { key: 'vinculacion_por', label: '¿Se vinculó por APL o por un afiliado?', type: 'enum', options: PL.vinculacion_por, section: 'Laboral' },
  { key: 'placa', label: 'Placa', type: 'text', section: 'Laboral' },
  { key: 'novedad_retiro', label: 'Novedad de retiro', type: 'text', section: 'Laboral' },
  { key: 'eps', label: 'EPS', type: 'enum', options: PL.eps, section: 'Seguridad social' },
  { key: 'afp', label: 'Fondo de pensiones (AFP)', type: 'enum', options: PL.afp, section: 'Seguridad social' },
  { key: 'fondo_cesantias', label: 'Fondo de cesantías', type: 'enum', options: PL.fondo_cesantias, section: 'Seguridad social',
    hint: 'Llega de la columna «FONDO DE CESANTIAS» de la hoja de personal (si viene vacía no borra) o del link de actualización.' },
  { key: 'arl', label: 'ARL', type: 'text', section: 'Seguridad social' },
  { key: 'categoria_licencia', label: 'Categoría de licencia', type: 'enum', options: PL.categoria_licencia, section: 'Licencia y restricción', hint: 'Aplica a conductores.' },
  { key: 'numero_licencia', label: 'Número de licencia', type: 'text', section: 'Licencia y restricción' },
  { key: 'licencia_expedicion', label: 'Expedición de la licencia', type: 'date', section: 'Licencia y restricción' },
  { key: 'licencia_vencimiento', label: 'Vencimiento de la licencia', type: 'date', section: 'Licencia y restricción' },
  { key: 'restricciones_licencia', label: 'Restricciones de la licencia', type: 'text', section: 'Licencia y restricción' },
  // sql/288: estas dos columnas vienen de la hoja de personal y NO bloquean nada. La restricción de verdad (la que no deja
  // volver a vincular) es la de 🚫 Restricciones de vinculación, en la ficha de la persona.
  { key: 'estado_restriccion', label: 'Estado en la hoja de GH (nuevo / reingreso)', type: 'enum', options: PL.estado_restriccion, section: 'Licencia y restricción',
    hint: 'Llega de la columna «ESTADO CONDUCTOR» de la hoja de personal. No restringe: para que no la vuelvan a vincular use 🚫 Restricciones de vinculación, en su ficha.' },
  { key: 'motivo_restriccion', label: 'Motivo de restricción (hoja de GH)', type: 'textarea', section: 'Licencia y restricción',
    hint: 'Lo que dice la hoja de personal. La restricción que bloquea la vinculación (y su motivo) está en 🚫 Restricciones de vinculación, en su ficha.' },
  { key: 'sexo', label: 'Sexo', type: 'enum', options: PL.sexo, section: 'Datos personales' },
  { key: 'fecha_nacimiento', label: 'Fecha de nacimiento', type: 'date', section: 'Datos personales' },
  { key: 'lugar_nacimiento', label: 'Lugar de nacimiento', type: 'text', section: 'Datos personales' },
  { key: 'tipo_sangre', label: 'Tipo de sangre', type: 'enum', options: PL.tipo_sangre, section: 'Datos personales' },
  { key: 'estado_civil', label: 'Estado civil', type: 'enum', options: PL.estado_civil, section: 'Datos personales' },
  { key: 'uso_lentes', label: '¿Usa lentes?', type: 'enum', options: PL.si_no, section: 'Datos personales' },
  { key: 'libreta_militar', label: 'Libreta militar N°', type: 'text', section: 'Datos personales' },
  { key: 'libreta_militar_clase', label: 'Clase de libreta militar', type: 'enum', options: PL.libreta_clase, section: 'Datos personales' },
  { key: 'ocupacion_actual', label: 'Actividad u ocupación actual', type: 'text', section: 'Datos personales' },
  { key: 'direccion', label: 'Dirección', type: 'text', section: 'Vivienda' },
  { key: 'barrio', label: 'Barrio', type: 'text', section: 'Vivienda' },
  { key: 'localidad_comuna', label: 'Localidad / comuna', type: 'text', section: 'Vivienda' },
  { key: 'ciudad', label: 'Ciudad / municipio', type: 'text', section: 'Vivienda' },
  { key: 'departamento', label: 'Departamento', type: 'enum', options: PL.departamento, section: 'Vivienda' },
  { key: 'estrato', label: 'Estrato', type: 'number', min: 0, section: 'Vivienda' },
  { key: 'tipo_vivienda', label: 'Tipo de vivienda', type: 'enum', options: PL.tipo_vivienda, section: 'Vivienda' },
  { key: 'escolaridad', label: 'Escolaridad', type: 'enum', options: PL.escolaridad, section: 'Educación' },
  { key: 'escolaridad_detalle', label: 'Detalle de escolaridad', type: 'text', section: 'Educación', hint: 'Último grado o título (ej. OCTAVO, TÉCNICO EN MECÁNICA).' },
  { key: 'institucion_educativa', label: 'Institución educativa', type: 'text', section: 'Educación' },
  { key: 'fecha_ultimo_grado', label: 'Fecha del último grado', type: 'date', section: 'Educación' },
  { key: 'ciudad_estudio', label: 'Ciudad donde estudió', type: 'text', section: 'Educación' },
  { key: 'departamento_estudio', label: 'Departamento donde estudió', type: 'enum', options: PL.departamento, section: 'Educación' },
  { key: 'estudios', label: 'Estudios', type: 'lista', section: 'Educación', hint: 'Superior, media y básica, como en el formato FO-GH-03.' },
  { key: 'personas_a_cargo', label: 'Personas a cargo', type: 'enum', options: PL.personas_a_cargo, section: 'Núcleo familiar' },
  { key: 'convive_pareja', label: '¿Tiene esposo(a) / pareja?', type: 'enum', options: PL.si_no, section: 'Núcleo familiar' },
  { key: 'nombre_pareja', label: 'Nombre de la pareja', type: 'text', section: 'Núcleo familiar' },
  { key: 'edad_pareja', label: 'Edad de la pareja', type: 'text', section: 'Núcleo familiar' },
  { key: 'tiene_hijos', label: '¿Tiene hijos?', type: 'enum', options: PL.si_no, section: 'Núcleo familiar' },
  { key: 'edades_hijos', label: 'Edades de los hijos', type: 'text', section: 'Núcleo familiar' },
  { key: 'edades_hijas', label: 'Edades de las hijas', type: 'text', section: 'Núcleo familiar' },
  { key: 'otros_a_cargo', label: 'Otras personas a cargo', type: 'text', section: 'Núcleo familiar' },
  { key: 'edades_otros', label: 'Edades de otras personas a cargo', type: 'text', section: 'Núcleo familiar' },
  { key: 'familiares', label: 'Familiares', type: 'lista', section: 'Núcleo familiar' },
  { key: 'emergencia_nombre', label: 'Contacto de emergencia', type: 'text', section: 'Contacto de emergencia' },
  { key: 'emergencia_parentesco', label: 'Parentesco', type: 'enum', options: PL.parentesco, section: 'Contacto de emergencia' },
  { key: 'emergencia_telefono1', label: 'Teléfono 1', type: 'text', section: 'Contacto de emergencia' },
  { key: 'emergencia_telefono2', label: 'Teléfono 2', type: 'text', section: 'Contacto de emergencia' },
  { key: 'emergencia_direccion', label: 'Dirección del contacto', type: 'text', section: 'Contacto de emergencia' },
  { key: 'emergencia2_nombre', label: 'Contacto 2', type: 'text', section: 'Contacto de emergencia' },
  { key: 'emergencia2_parentesco', label: 'Parentesco (contacto 2)', type: 'enum', options: PL.parentesco, section: 'Contacto de emergencia' },
  { key: 'emergencia2_telefono1', label: 'Teléfono principal (contacto 2)', type: 'text', section: 'Contacto de emergencia' },
  { key: 'emergencia2_telefono2', label: 'Teléfono alterno (contacto 2)', type: 'text', section: 'Contacto de emergencia' },
  { key: 'emergencia2_direccion', label: 'Dirección (contacto 2)', type: 'text', section: 'Contacto de emergencia' },
  { key: 'recomendado_por', label: 'Recomendado por (nombre y cargo)', type: 'text', section: 'Información laboral' },
  { key: 'trayectoria_laboral', label: 'Trayectoria laboral', type: 'textarea', section: 'Información laboral' },
  { key: 'experiencia_anios', label: 'Años de experiencia en la actividad o cargo', type: 'number', min: 0, section: 'Información laboral' },
  { key: 'vinculado_antes', label: '¿Ha estado vinculado antes con la empresa?', type: 'enum', options: PL.si_no, section: 'Información laboral' },
  { key: 'vinculado_antes_detalle', label: 'Área, cargo o afiliado relacionado', type: 'text', section: 'Información laboral' },
  { key: 'vinculado_antes_obs', label: 'Observaciones (vinculación anterior)', type: 'text', section: 'Información laboral' },
  { key: 'laboro_exterior', label: '¿Ha laborado fuera del país?', type: 'enum', options: PL.si_no, section: 'Información laboral' },
  { key: 'exterior_detalle', label: 'País(es) y actividad realizada', type: 'text', section: 'Información laboral' },
  { key: 'periodo_sin_vinculacion', label: 'Período más largo sin vinculación laboral', type: 'text', section: 'Información laboral', hint: 'Ej: DICIEMBRE 2024 - MARZO 2025' },
  { key: 'actividades_sin_vinculacion', label: '¿Qué actividades realizaba en ese período?', type: 'textarea', section: 'Información laboral' },
  { key: 'empleos', label: 'Empleos', type: 'lista', section: 'Experiencia laboral', hint: 'Los últimos tres empleos o los más relevantes para el cargo.' },
  { key: 'experiencia_observaciones', label: 'Observaciones', type: 'textarea', section: 'Experiencia laboral' },
  { key: 'ref_empresa', label: 'Empresa (referencia laboral)', type: 'text', section: 'Referencia laboral' },
  { key: 'ref_cargo', label: 'Cargo desempeñado', type: 'text', section: 'Referencia laboral' },
  { key: 'ref_telefono_jefe', label: 'Teléfono del jefe inmediato', type: 'text', section: 'Referencia laboral' },
  { key: 'ref_fecha_ingreso', label: 'Fecha de ingreso (referencia)', type: 'date', section: 'Referencia laboral' },
  { key: 'ref_fecha_retiro', label: 'Fecha de retiro (referencia)', type: 'date', section: 'Referencia laboral' },
  { key: 'declaracion_aceptada_en', label: 'Firmó la declaración y la autorización de antecedentes', type: 'datetime', readOnly: true, section: 'Declaración y autorización', hint: 'Lo firma la persona por el link de actualización de datos o al inscribirse como aspirante.' },
  { key: 'declaracion_no_firma_motivo', label: 'Motivo de no firma', type: 'text', section: 'Declaración y autorización' },
  { key: 'por_corregir', label: 'Campos por corregir', type: 'text', readOnly: true, section: 'Control de datos', hint: 'Vinieron dañados o incoherentes del archivo de origen. Cada campo sale de esta lista solo, al corregirlo y guardar.' },
  { key: 'origen', label: 'Origen del registro', type: 'text', readOnly: true, section: 'Control de datos' },
  { key: 'actualizado_por', label: 'Última actualización por', type: 'text', readOnly: true, section: 'Control de datos' },
];
// Las tablas por puesto (laureles, etc.) se descubren solas desde la tabla `puestos`
// y se registran en tiempo de ejecución (ver app.js). No hay que editar config por cada una.

// Mapa de encabezados (normalizados) -> campo, para la importación de horarios de usuarios
const IMPORT_MAP_HORARIOS = {
  'usuarios': 'email', 'usuario': 'email', 'email': 'email', 'correo': 'email', 'id': 'email',
  'nombre': 'nombre', 'hora de inicio': 'hora_inicio', 'hora finalizacion labor': 'hora_fin',
  'observacion': 'observacion', 'fecha': 'fecha',
};

// Mapa de encabezados (normalizados) -> campo, para la importación de despachos
const IMPORT_MAP_DESPACHOS = {
  'key': 'key', 'fecha': 'fecha', 'vehiculo': 'vehiculo', 'hora': 'hora', 'ruta': 'ruta',
  'despachado': 'despachado', 'codigo': 'codigo', 'conductor': 'conductor', 'viajes': 'viajes',
  'despachador': 'despachador', 'ubicacion': 'ubicacion', 'vehiculo programado': 'veh_prog',
  'hora programada': 'hora_prog', 'ruta programada': 'ruta_prog', 'cambio': 'cambio',
  'hora real despacho': 'hora_real', 'hora de finalizacion': 'hora_fin', 'duracion viaje': 'duracion',
  'completo si/no': 'completo', 'perdida deliberada de tiempo si/no': 'perdida',
  'abandono de ruta si/no': 'abandono', 'hora abandono de ruta 1': 'h_ab1',
  'hora abandono de ruta 2': 'h_ab2', 'hora abandono de ruta 3': 'h_ab3',
  'direccion abandono de ruta 1': 'd_ab1', 'direccion abandono de ruta 2': 'd_ab2',
  'direccion abandono de ruta 3': 'd_ab3', 'novedades': 'novedades', 'observacion': 'observacion',
  'auditador': 'auditador', 'fecha y hora auditoria': 'fecha_aud', 'control interno': 'control_interno',
  'hora llegada control': 'h_lleg_control', 'hora de salida control': 'h_sal_control',
  'estado': 'estado', 'hora de llegada': 'hora_llegada',
};

// Mapa de encabezados -> campo para importar TABLAS por puesto (acepta los encabezados
// propios de las tablas: "viaje programado", "nombre de conductor", etc.)
const IMPORT_MAP_TABLAS = {
  ...IMPORT_MAP_DESPACHOS,
  'tabla': 'tabla_destino', 'tabla destino': 'tabla_destino', // recordatorio/validación de a qué tabla va
  'viaje programado': 'ruta_prog',
  'hora de salida programada': 'hora_prog', 'hora de salida programado': 'hora_prog', 'hora de despacho programada': 'hora_prog',
  'nombre de conductor': 'conductor', 'nombre conductor': 'conductor',
  'codigo de conductor': 'codigo',
  'hora de salida': 'hora', // en las tablas la salida real = hora del viaje
  'estado': 'despachado',   // en las tablas "estado" es el estado del despacho (SIN DESPACHO / DESPACHADO)
};

// Mapa de encabezados (normalizados) -> campo, para la importación de resumen
const IMPORT_MAP_RESUMEN = {
  'keys': 'key', 'key': 'key', 'fecha': 'fecha', 'ruta': 'ruta', 'codigo': 'codigo',
  'viajes': 'viajes', 'total de pasajeros': 'total_pasajeros', 'nombre de conductor': 'conductor',
  'conductor': 'conductor', 'vehiculo': 'vehiculo', 'puesto': 'puesto', 'despachador': 'despachador',
  'ubicacion': 'ubicacion', 'hora de cerrada de vehiculo': 'hora_cierre', 'estado': 'estado',
};

// Claves de las tablas de puesto (para condicionar los campos de Restricciones de rutas).
// 'despachos' es la vista general (restricción por vehículo + conductor + franja).
const PUESTO_TABLE_KEYS = ['laureles', 't_130', 't_132a', 't_133_133d', 't_135_sab', 't_193', 't_287', 't_313'];

export const TABLES = {
  despachos: {
    label: 'Despachos',
    icon: '🚍',
    pk: 'id',
    dispatchable: true, // permite despachar/cancelar a SONAR desde las filas
    eventosSonar: true, // botón 🔎 de eventos del bus (auditor/admin). Lo heredan las tablas de puesto
    // El ADMIN sí puede eliminar un despacho fila por fila (botón 🗑️; solo admin, RLS es_admin()).
    // Lo heredan las tablas de puesto. Ojo: si el viaje ya tiene regId de SONAR, borrarlo aquí NO
    // lo cancela en SONAR (se avisa al confirmar). Para borrar todo el día está "🗑️ Borrar día".
    confirmSave: true, // pide confirmación antes de guardar cambios
    despachador: true, // visible para despachadores (filtrado por sus rutas)
    // Al elegir/cambiar la ruta, el "Móvil (real)" se limita a los carros del GRUPO de esa ruta
    // (vía ruta_grupos + parque_automotor). Evita despachar carros que no son de la tabla.
    // Al elegir el móvil, trae el conductor (SONAR) registrado, igual que en Despachos.
    vehByGroup: { route: 'ruta_id', veh: 'vehiculo_id', cond: 'conductor_id', fecha: 'fecha' },
    pkEditable: true, // el KEY lo escribe el usuario al crear
    // keyField:'fecha' → NO se exige KEY por fila; si falta, la función lo genera del contenido (como en las tablas de puesto)
    import: { rpc: 'importar_despachos', map: IMPORT_MAP_DESPACHOS, keyField: 'fecha', kept: 'duplicados_omitidos', keptLabel: 'Ya existían (omitidos)' },
    select: '*, ruta:ruta_id(nombre), rutap:ruta_programada_id(nombre), veh:vehiculo_id(numero,placa), vehp:vehiculo_programado_id(numero,placa), cond:conductor_id(nombre), desp:despachador_id(nombre), aud:auditor_id(nombre)',
    searchCols: ['id', 'estado_despacho', 'estado'],
    // 🔎 El buscador entiende móvil (exacto), placa, hora o conductor (todas las palabras, sin tildes) y filtra por
    // estos ids, en el servidor y en el día cargado (app.js, bqResolver). Lo heredan las tablas de las rutas (14/12/2026).
    // El móvil es el que HACE el viaje (columna «Móvil»): el programado que no fue saldría como «otro carro».
    busca: { veh: ['vehiculo_id'], cond: ['conductor_id'], ruta: 'ruta_id', hora: 'hora' },
    defaultOrder: { col: 'fecha', asc: false, then: { col: 'hora', asc: true } },
    filters: [
      { col: 'fecha', label: 'Fecha', type: 'date' },
      { col: 'ruta_id', label: 'Ruta', type: 'checklist', source: 'rutas' },
      { col: 'tipo', label: 'Tipo', options: ['TABLA', 'LIBRE'] },
      { col: 'estado_despacho', label: 'Despacho', options: ['SIN DESPACHO', 'SI', 'DESPACHADO', 'PENDIENTE SONAR', 'NO REALIZA EL VIAJE', 'NO SE REALIZA POR OTRO MOTIVO', 'CANCELADO'] },
      { col: 'estado', label: 'Novedad', options: NOVEDADES },
    ],
    columns: [
      { key: 'tipo', label: 'Tipo', badge: true },
      { key: 'fecha', label: 'Fecha' },
      { key: 'hora', label: 'Hora', m: true },
      // Hora REAL a la que el despachador despachó (despachado_en), con la diferencia en minutos
      // frente a la hora enviada. Solo auditor/admin (para detectar que despacharon antes/después).
      { key: 'despachado_en', label: 'Hora real', horaReal: true, auditCol: true },
      { path: 'ruta.nombre', label: 'Ruta', m: true },
      // Cambio de RUTA: ruta programada → ruta despachada (cuando difieren). Solo auditor/admin.
      { label: 'Cambio ruta', cambioRuta: true, auditCol: true },
      { path: 'vehp.numero', label: 'Móvil prog.' },
      { path: 'veh.numero', label: 'Móvil', m: true },
      // ✅ La revisión del viaje (sql/206-208): por revisar / ✅ listo. Va junto al móvil para que el monitor la vea sin
      // desplazar la tabla (al final quedaba tapada por los botones fijos). Administración y monitores (puedeVerRevision).
      { label: '✅ Revisión', revision: true, auditCol: true, m: true, noExport: true },
      // 🚨 Lo que vio el Vigilante de ruta en ESTE viaje (sql/193), con la sugerencia de si hay que verificarlo.
      // Solo monitores (sus rutas) y admin. Se arma al cargar la tabla; no es una columna de la base.
      // Va pegado a la revisión (09/12/2026): antes quedaba de 16.ª y el monitor tenía que correr la tabla para verlo.
      { label: '🚨 Vigilante', vigilante: true, auditCol: true, m: true, noExport: true },
      { key: 'cambio', label: 'Cambio móvil' },
      { path: 'cond.nombre', label: 'Conductor' },
      { path: 'desp.nombre', label: 'Despachador' },
      { key: 'estado_despacho', label: 'Despacho', badge: true, m: true },
      { key: 'realizo_programado', label: 'Prog. realizó', badge: true },
      { key: 'estado', label: 'Novedad', badge: true },
      { key: 'ubicacion', label: 'Ubicación', maps: true },
      // ----- Control / Auditoría ----- (auditCol: solo las ven el admin y el auditor)
      { key: 'control_interno', label: 'Control interno', auditCol: true },
      { key: 'hora_llegada_control', label: 'Lleg. control', auditCol: true },
      { key: 'hora_salida_control', label: 'Sal. control', auditCol: true },
      { path: 'aud.nombre', label: 'Auditor', auditCol: true },
      { key: 'fecha_hora_auditoria', label: 'Auditado el', dt: true, auditCol: true },
      // Placa y regId SONAR quedan solo en el detalle.
    ],
    fields: [
      // ----- General -----
      { key: 'tipo', label: 'Tipo de despacho', type: 'enum', options: ['TABLA', 'LIBRE'], required: true, default: 'TABLA', section: 'General' },
      { key: 'id', label: 'KEY (id único)', type: 'text', required: true, section: 'General' },
      { key: 'fecha', label: 'Fecha', type: 'date', section: 'General' },
      { key: 'hora', label: 'Hora', type: 'time', section: 'General' },
      { key: 'ruta_id', label: 'Ruta', type: 'fk', fk: { table: 'rutas', sel: 'id,nombre', label: 'nombre', order: 'nombre' }, section: 'General' },
      // Control del despachador: marca si el viaje se realizó (SI) o no (NO REALIZA EL VIAJE).
      // Es lo que el auditor luego contrasta contra lo que dice SONAR (Auditoría SONAR).
      { key: 'estado_despacho', label: '¿Se realizó el viaje?', type: 'enum',
        options: ['SIN DESPACHO', 'SI', 'NO REALIZA EL VIAJE', 'NO SE REALIZA POR OTRO MOTIVO'], section: 'General' },
      // Lo llena el despacho a SONAR. Si queda editable los despachadores escriben ahí el motivo
      // del viaje no hecho y el cron de estados SONAR se cae para toda la flota (sql/153).
      { key: 'sonar_regid', label: 'regId SONAR', type: 'text', section: 'General', readOnly: true,
        hint: 'Lo pone SONAR al despachar. Las notas van en Observación.' },
      { key: 'codigo', label: 'Código (turno)', type: 'text', section: 'General', formHide: true },
      { key: 'cambio', label: 'Cambio (automático)', type: 'text', section: 'General', readOnly: true, autoCambio: true, hint: 'Se registra solo al elegir un móvil distinto al programado.' },

      // ----- Programado (solo TABLA) -----
      { key: 'vehiculo_programado_id', label: 'Móvil programado', type: 'fk', fk: { table: 'vehiculos', sel: 'id,numero,placa', label: labelVeh, order: 'numero' }, section: 'Programado en tabla', showWhen: { field: 'tipo', in: ['TABLA'] } },
      { key: 'hora_programada', label: 'Hora programada', type: 'time', section: 'Programado en tabla', showWhen: { field: 'tipo', in: ['TABLA'] } },
      { key: 'ruta_programada_id', label: 'Ruta programada', type: 'fk', fk: { table: 'rutas', sel: 'id,nombre', label: 'nombre', order: 'nombre' }, section: 'Programado en tabla', showWhen: { field: 'tipo', in: ['TABLA'] } },

      // ----- Real -----
      // qr: el bus se identifica escaneando su QR (número o placa). Las tablas de puesto
      // heredan este campo vía configTablaPuesto → el lector queda en todas sin tocar nada más.
      { key: 'vehiculo_id', label: 'Vehículo despachado', type: 'fk', qr: true, fk: { table: 'vehiculos', sel: 'id,numero,placa', label: labelVeh, order: 'numero' }, section: 'General' },
      { key: 'conductor_id', label: 'Conductor (SONAR)', type: 'sonardrv', nameFrom: 'cond.nombre', section: 'General', required: true },
      { key: 'despachador_id', label: 'Despachador', type: 'fk', fk: { table: 'despachadores', sel: 'id,nombre', label: 'nombre', order: 'nombre' }, section: 'General', readOnly: true },
      // Horas de seguimiento: ocultas en el formulario en TODAS las tablas (se registran aparte)
      { key: 'hora_real_despacho', label: 'Hora real de despacho', type: 'time', section: 'General', postDispatch: true, formHide: true },
      { key: 'hora_finalizacion', label: 'Hora finalización', type: 'time', section: 'General', postDispatch: true, formHide: true },
      { key: 'hora_llegada', label: 'Hora de llegada', type: 'time', section: 'General', postDispatch: true, formHide: true },
      { key: 'ubicacion', label: 'Ubicación (GPS lat, lng)', type: 'text', section: 'General', postDispatch: true, readOnly: true },
      // Si el viaje NO se realizó, la novedad (el motivo) es obligatoria.
      { key: 'estado', label: 'Novedad operativa', type: 'enum', options: NOVEDADES, section: 'General', postDispatch: true,
        requiredWhen: { field: 'estado_despacho', in: ['NO REALIZA EL VIAJE', 'NO SE REALIZA POR OTRO MOTIVO'] } },
      { key: 'realizo_programado', label: '¿El carro programado realizó el viaje?', type: 'boolean', section: 'General', postDispatch: true, audit: true },

      // ----- Indicadores ----- (editables después de despachar y por el auditor)
      { key: 'completo', label: '¿Completo?', type: 'boolean', section: 'Indicadores', postDispatch: true, audit: true },
      { key: 'perdida_deliberada_tiempo', label: '¿Pérdida deliberada de tiempo?', type: 'boolean', section: 'Indicadores', postDispatch: true, audit: true },
      { key: 'abandono_ruta', label: '¿Abandono de ruta?', type: 'boolean', section: 'Indicadores', postDispatch: true, audit: true },

      // ----- Notas ----- (editables después de despachar y por el auditor)
      { key: 'novedades', label: 'Novedades', type: 'textarea', section: 'Notas', postDispatch: true, audit: true },
      { key: 'observacion', label: 'Observación', type: 'textarea', section: 'Notas', postDispatch: true, audit: true },

      // ----- Control / Auditoría ----- (solo auditor/admin; auditor sí los edita)
      // audit:true → el auditor puede editarlos; auditOnly:true → el despachador no los ve
      { key: 'control_interno', label: 'Control interno', type: 'textarea', section: 'Control / Auditoría', audit: true, auditOnly: true },
      // 09/12/2026: el punto de control se OCULTA del formulario (pedido del usuario; en 30 días nadie llenó estas horas).
      // Las columnas siguen en la base y en la tabla (▦ Columnas); para volver a pedirlas basta quitar formHide.
      { key: 'hora_llegada_control', label: 'Hora de llegada a control', type: 'time', section: 'Control / Auditoría', audit: true, auditOnly: true, formHide: true },
      { key: 'hora_salida_control', label: 'Hora de salida de control', type: 'time', section: 'Control / Auditoría', audit: true, auditOnly: true, formHide: true },
    ],
  },

  // Despachos REALES traídos de SONAR (los trae sync_despachos_sonar, nadie los escribe a mano).
  // El auditor solo ve los de SUS rutas (RLS) y su trabajo es revisar los INCOMPLETOS.
  // El estado lo calcula la base con la regla oficial (lclose + lcanceled), no se edita.
  despachos_sonar: {
    label: 'Auditoría SONAR',
    icon: '🧾',
    pk: 'itl_id',
    pkEditable: false,
    noDelete: true,
    // Una vez AUDITADO, la fila queda bloqueada: no se puede volver a auditar ni editar.
    rowLocked: (row) => row.auditado === true,
    lockedHint: 'Ya auditado — no se puede volver a auditar',
    eventosSonar: true, // 🔎 en cada fila: ver el recorrido y saber POR QUÉ quedó incompleto
    select: '*',
    // La descarga del auditor sale COMPLETA: incluye quién auditó, cuándo y el comentario.
    exportCols: [
      { key: 'fecha', label: 'Fecha' },
      { key: 'hora_inicio', label: 'Hora' },
      { key: 'ruta', label: 'Ruta' },
      { key: 'movil', label: 'Móvil' },
      { key: 'placa', label: 'Placa' },
      { key: 'conductor', label: 'Conductor' },
      { key: 'estado', label: 'Estado' },
      { key: 'comentario', label: 'Comentario SONAR' },
      { key: 'auditado', label: 'Auditado' },
      { key: 'auditor_email', label: 'Auditor' },
      { key: 'auditado_en', label: 'Fecha auditoría' },
      { key: 'observacion', label: 'Observación del auditor' },
    ],
    searchCols: ['movil', 'placa', 'ruta', 'conductor'],
    defaultOrder: { col: 'fecha', asc: false, then: { col: 'hora_inicio', asc: true } },
    filters: [
      { col: 'fecha', label: 'Fecha', type: 'date' },
      { col: 'estado', label: 'Estado', options: ['Completo', 'Incompleto', 'Cancelado', 'En progreso'] },
      { col: 'auditado', label: 'Auditoría', options: [{ value: true, label: 'Auditados' }, { value: false, label: 'Pendientes por auditar' }] },
    ],
    columns: [
      { key: 'fecha', label: 'Fecha' },
      { key: 'hora_inicio', label: 'Hora', m: true },
      { key: 'ruta', label: 'Ruta', m: true },
      { key: 'movil', label: 'Móvil', m: true },
      { key: 'placa', label: 'Placa' },
      { key: 'conductor', label: 'Conductor' },
      { key: 'estado', label: 'Estado', badge: true, m: true },
      { key: 'auditado', label: 'Auditado', badge: true },
      { key: 'auditor_email', label: 'Auditor' },
      { key: 'observacion', label: 'Observación' },
    ],
    // Lo único editable es el trabajo del auditor; lo que vino de SONAR es de solo lectura.
    fields: [
      { key: 'ruta', label: 'Ruta', type: 'text', readOnly: true, section: 'Lo que dice SONAR' },
      { key: 'movil', label: 'Móvil', type: 'text', readOnly: true, section: 'Lo que dice SONAR' },
      { key: 'placa', label: 'Placa', type: 'text', readOnly: true, section: 'Lo que dice SONAR' },
      { key: 'conductor', label: 'Conductor', type: 'text', readOnly: true, section: 'Lo que dice SONAR' },
      { key: 'hora_inicio', label: 'Hora de inicio', type: 'time', readOnly: true, section: 'Lo que dice SONAR' },
      { key: 'estado', label: 'Estado (lo calcula SONAR)', type: 'text', readOnly: true, section: 'Lo que dice SONAR' },
      // sql/206: la revisión la escriben la base (completos sin novedad) y ✅ Revisión de viajes (el monitor dice qué pasó).
      { key: 'auditado', label: '¿Auditado?', type: 'boolean', section: 'Auditoría', readOnly: true,
        hint: 'Se revisa en ✅ Revisión de viajes: los completos sin novedad se revisan solos.' },
      { key: 'observacion', label: 'Observación del auditor', type: 'textarea', section: 'Auditoría' },
    ],
  },

  resumen: {
    label: 'Resumen',
    icon: '📊',
    despachador: true, // visible para los despachadores
    pk: 'id',
    pkEditable: true,
    // Si el vehículo ya está "Cerrado", la fila queda bloqueada (no se edita ni elimina)
    rowLocked: (row) => String(row.estado || '').trim().toUpperCase() === 'CERRADO',
    lockedHint: 'Cerrado: no editable',
    adminBypassLock: true, // el ADMIN sí puede editar/borrar filas "Cerrado" (el candado solo aplica a no-admin)
    // El KEY se genera solo (no se escribe a mano)
    genKey: () => 'R' + Date.now().toString(36).toUpperCase() + Math.random().toString(36).slice(2, 6).toUpperCase(),
    confirmSave: true, // pide confirmación antes de guardar/cerrar
    // Al elegir ruta → filtra Móvil por el GRUPO del parque de esa ruta (ruta_grupos +
    // parque_automotor), misma filosofía que Nuevo despacho y las tablas de puesto (incluye
    // el pool "Integradas" cuando la ruta es integrada). En Resumen el conductor se elige a mano.
    vehByGroup: { route: 'ruta_id', veh: 'vehiculo_id' },
    // La hora de cierre se llena sola con el momento de guardado
    autoStamp: 'hora_cierre',
    // Estado: 'Abierto' al crear; 'Cerrado' (y bloqueado) cuando al editar estén todos los campos
    stateField: 'estado',
    closeRequired: ['fecha', 'ruta_id', 'vehiculo_id', 'conductor_id', 'viajes'],
    closeRequiredDoble: ['jornada1_inicio', 'jornada1_fin', 'conductor2_id', 'jornada2_inicio', 'jornada2_fin'],
    // (Resumen NO permite importar archivos: el resumen se genera/edita en la app, no por importación.)
    select: '*, ruta:ruta_id(nombre), cond:conductor_id(nombre), cond2:conductor2_id(nombre), veh:vehiculo_id(numero,placa), desp:despachador_id(nombre)',
    searchCols: ['id', 'codigo', 'puesto', 'estado'],
    // 🔎 Móvil, placa o conductor (el 1.º o el 2.º de la jornada doble), igual que Despachos (14/12/2026)
    busca: { veh: ['vehiculo_id'], cond: ['conductor_id', 'conductor2_id'], ruta: 'ruta_id' },
    defaultOrder: { col: 'hora_cierre', asc: false },
    filters: [
      { col: 'fecha', label: 'Fecha', type: 'daterange' },
      { col: 'ruta_id', label: 'Ruta', type: 'checklist', source: 'rutas' },
      { col: 'estado', label: 'Estado', options: ['Cerrado', 'Abierto'] },
    ],
    columns: [
      { key: 'fecha', label: 'Fecha', m: true },
      { path: 'ruta.nombre', label: 'Ruta', m: true },
      { path: 'veh.numero', label: 'Móvil', m: true },
      { path: 'cond.nombre', label: 'Conductor' },
      { key: 'viajes', label: 'Viajes' },
      { key: 'puesto', label: 'Puesto' },
      { path: 'desp.nombre', label: 'Despachador' },
      // 🚪 Portería (sql/176): "Portería · vigilante" si lo abrió el vigilante en el patio. En local solo
      // administración y control (soloControl); al publicar se decide si lo ve el despachador.
      { key: 'abierto_por', label: 'Abrió en portería', soloControl: true },
      { key: 'hora_cierre', label: 'Cierre' },
      { key: 'estado', label: 'Estado', badge: true, m: true },
    ],
    fields: [
      { key: 'fecha', label: 'Fecha', type: 'date', section: 'General', required: true },
      { key: 'ruta_id', label: 'Ruta', type: 'fk', fk: { table: 'rutas', sel: 'id,nombre', label: 'nombre', order: 'nombre' }, section: 'General', required: true },
      { key: 'codigo', label: 'Código (turno)', type: 'text', section: 'General', formHide: true },
      // Puesto: se llena solo con el puesto del usuario logueado; el despachador no lo edita
      { key: 'puesto', label: 'Puesto', type: 'text', section: 'General', ctxValue: 'puesto', softReadOnlyDispatcher: true },

      // Móvil y Conductor: obligatorios para ABRIR el carro (apertura).
      { key: 'vehiculo_id', label: 'Móvil', type: 'fk', qr: true, fk: { table: 'vehiculos', sel: 'id,numero,placa', label: labelVeh, order: 'numero' }, section: 'Operación', required: true },
      // Despachador: quien ABRE. Se autocompleta con el usuario logueado (ctxValue) y no lo edita el
      // despachador (softReadOnly); el handler lo fija a la sesión SOLO al crear (no se sobrescribe cuando
      // otro despachador del turno de la tarde cierra). Obligatorio (el admin sí lo elige a mano).
      { key: 'despachador_id', label: 'Despachador (abre)', type: 'fk', fk: { table: 'despachadores', sel: 'id,nombre', label: 'nombre', order: 'nombre' }, section: 'Operación', required: true, ctxValue: 'despachador_id', softReadOnlyDispatcher: true },
      // Viajes: dato de CIERRE (lo llena el 2º despachador al terminar). Solo aparece al EDITAR,
      // no al abrir. No obligatorio para abrir; el registro queda 'Cerrado' cuando se llena (closeRequired).
      { key: 'viajes', label: 'Viajes', type: 'number', min: 0, editOnly: true, section: 'Operación' },
      { key: 'ubicacion', label: 'Ubicación (GPS lat, lng)', type: 'text', section: 'Operación', readOnly: true },
      // Estado y Total de pasajeros: ocultos. Hora de cierre: automática (momento de guardado).

      // ----- Conductor -----
      { key: 'conductor_id', label: 'Conductor (SONAR)', type: 'sonardrv', nameFrom: 'cond.nombre', section: 'Conductor', qr: true, required: true },
      { key: 'doble_turno', label: '¿Doble turno? (otro conductor en otra jornada)', type: 'boolean', section: 'Conductor' },
      // Las jornadas y el 2.º conductor solo aparecen si es doble turno. Son datos de CIERRE:
      // se exigen para cerrar (closeRequiredDoble), no para abrir el carro.
      { key: 'jornada1_inicio', label: 'Jornada 1 · inicia', type: 'time', section: 'Conductor', showWhen: { field: 'doble_turno', in: [true] } },
      { key: 'jornada1_fin', label: 'Jornada 1 · termina', type: 'time', section: 'Conductor', showWhen: { field: 'doble_turno', in: [true] } },
      { key: 'conductor2_id', label: 'Conductor jornada 2 (SONAR)', type: 'sonardrv', nameFrom: 'cond2.nombre', section: 'Conductor', qr: true, showWhen: { field: 'doble_turno', in: [true] } },
      { key: 'jornada2_inicio', label: 'Jornada 2 · inicia', type: 'time', section: 'Conductor', showWhen: { field: 'doble_turno', in: [true] } },
      { key: 'jornada2_fin', label: 'Jornada 2 · termina', type: 'time', section: 'Conductor', showWhen: { field: 'doble_turno', in: [true] } },
    ],
  },

  // Asistencia: marcación de ingreso/salida (con foto que NO se guarda + GPS obligatorio)
  asistencia: {
    label: 'Inicio y fin de labores',
    icon: '🕘',
    despachador: true, // visible para los despachadores (ven solo lo suyo por RLS)
    monitor: true, // los monitores (auditor/control) marcan lo suyo y VEN a todos (sql/124)
    asistenciaMarcar: true, // muestra los botones "Marcar ingreso/salida"
    readonly: true, // no se edita a mano; el ingreso/salida se marcan con los botones
    pk: 'id', pkEditable: false,
    select: '*',
    searchCols: ['email', 'nombre'],
    defaultOrder: { col: 'fecha', asc: false, then: { col: 'ingreso_en', asc: false } },
    filters: [
      { col: 'fecha', label: 'Fecha', type: 'daterange' },
    ],
    columns: [
      { key: 'fecha', label: 'Fecha', m: true },
      { key: 'hora_ingreso', label: 'Ingreso', m: true },
      // Estas dos NO están en la tabla: se calculan cruzando con el horario del día (ver
      // cruzarPuntualidad en app.js). 'prevista' es la hora a la que debía empezar.
      { key: 'prevista', label: 'Debía entrar', soloControl: true },
      { key: 'puntualidad', label: 'Puntualidad', punt: true, m: true, soloControl: true },
      { key: 'hora_salida', label: 'Salida', m: true },
      { key: 'horas', label: 'Horas', m: true },
      { key: 'nombre', label: 'Nombre', m: true },
      { key: 'email', label: 'Correo' },
      { key: 'ubic_ingreso', label: 'Ubic. ingreso', maps: true },
      { key: 'ubic_salida', label: 'Ubic. salida', maps: true },
    ],
    fields: [],
  },

  // INSPECCION PREOPERACIONAL (sql/127). La llena el conductor por link publico
  // (webapp/preoperacional.html) y aqui se revisa. Sin flag de rol => solo la ve el admin.
  preoperacionales: {
    label: 'Preoperacional',
    icon: '🧰',
    pk: 'id', pkEditable: false,
    readonly: true,              // no se edita a mano: cada fila abre la ficha completa
    fichaDetalle: true,          // el ojito abre el detalle con las 12 respuestas
    select: '*',
    searchCols: ['movil', 'placa', 'nombre', 'cedula'],
    defaultOrder: { col: 'fecha', asc: false, then: { col: 'creado_en', asc: false } },
    filters: [
      { col: 'fecha', label: 'Fecha', type: 'daterange' },
      { col: 'estado', label: 'Estado', options: ['SIN NOVEDAD', 'PENDIENTE', 'ATENDIDO'] },
    ],
    columns: [
      { key: 'fecha', label: 'Fecha', m: true },
      { key: 'movil', label: 'Bus', m: true },
      { key: 'placa', label: 'Placa' },
      { key: 'nombre', label: 'Conductor', m: true },
      { key: 'kms', label: 'Kilometraje' },
      { key: 'novedades', label: 'Novedades', m: true },   // sql/306: Mal + Regular (lo que mira el taller)
      { key: 'regulares', label: 'De ellas, regulares' },  // 🟡 sql/306
      { key: 'estado', label: 'Estado', badge: true, m: true },
      { key: 'atendido_por', label: 'Atendido por' },
    ],
    fields: [],
  },

  horarios: {
    label: 'Horarios usuarios',
    icon: '🕒',
    pk: 'id',
    pkEditable: false,
    import: { rpc: 'importar_horarios', map: IMPORT_MAP_HORARIOS, keyField: 'email', kept: 'actualizados', keptLabel: 'Actualizados' },
    select: '*',
    searchCols: ['email', 'nombre', 'observacion'],
    defaultOrder: { col: 'fecha', asc: false },
    filters: [{ type: 'multidate', col: 'fecha', label: 'Fechas' }],
    columns: [
      { key: 'fecha', label: 'Fecha' },
      { key: 'nombre', label: 'Nombre', m: true },
      { key: 'email', label: 'Usuario' },
      { key: 'hora_inicio', label: 'Inicio', m: true },
      { key: 'hora_fin', label: 'Fin', m: true },
      { key: 'grupos', label: 'Grupos', m: true },
      { key: 'observacion', label: 'Puesto(s)' },
    ],
    fields: [
      { key: 'fecha', label: 'Fecha', type: 'date', required: true },
      { key: 'email', label: 'Usuario (correo)', type: 'text', required: true },
      { key: 'nombre', label: 'Nombre', type: 'textsel', optionsFrom: { table: 'perfiles', col: 'nombre', where: ['activo', true] } },
      { key: 'hora_inicio', label: 'Hora de inicio', type: 'time' },
      { key: 'hora_fin', label: 'Hora finalización labor', type: 'time' },
      { key: 'grupos', label: 'Grupos de ruta (opcional)', type: 'multisel', optionsFrom: { table: 'parque_automotor', col: 'ruta' }, hint: 'Opcional: agrega grupos extra además de los del puesto.' },
      { key: 'observacion', label: 'Puesto(s)', type: 'multisel', csv: true, optionsFrom: { table: 'puestos', col: 'nombre', where: ['activo', true] }, hint: 'Marca uno o varios puestos. El despachador verá y despachará las rutas de todos.' },
    ],
  },

  puestos: {
    label: 'Puestos',
    icon: '📌',
    pk: 'id',
    pkEditable: false,
    select: '*',
    searchCols: ['nombre', 'rutas'],
    defaultOrder: { col: 'nombre', asc: true },
    columns: [
      { key: 'nombre', label: 'Puesto', m: true },
      { key: 'rutas', label: 'Rutas que cubre', m: true },
      { key: 'activo', label: 'Activo', badge: true, m: true },
    ],
    fields: [
      { key: 'nombre', label: 'Nombre del puesto', type: 'text', required: true },
      { key: 'rutas', label: 'Rutas que cubre', type: 'multisel', csv: true, optionsFrom: { table: 'rutas', col: 'nombre' }, hint: 'Marca las rutas de este puesto (usa el buscador). Se guardan separadas por coma.' },
      { key: 'activo', label: '¿Activo?', type: 'boolean', default: true },
    ],
  },

  perfiles: {
    label: 'Perfiles / Accesos',
    icon: '🔐',
    pk: 'id',
    pkEditable: false,
    noCreate: true, // los accesos se crean junto con el login, no como fila suelta
    select: '*',
    searchCols: ['email', 'nombre', 'rol'],
    defaultOrder: { col: 'email', asc: true },
    filters: [
      { col: 'rol', label: 'Rol', options: ['admin', 'despachador'] },
    ],
    columns: [
      { key: 'email', label: 'Correo', m: true },
      { key: 'nombre', label: 'Nombre' },
      { key: 'rol', label: 'Rol', badge: true, m: true },
      { key: 'activo', label: 'Activo', badge: true, m: true },
    ],
    fields: [
      { key: 'email', label: 'Correo', type: 'text' },
      { key: 'nombre', label: 'Nombre', type: 'text' },
      { key: 'rol', label: 'Rol', type: 'enum', options: ['admin', 'despachador'], required: true },
      { key: 'activo', label: '¿Acceso activo?', type: 'boolean', default: true, hint: 'Desactívalo para bloquear el ingreso de ese usuario.' },
    ],
  },

  // Administración de las TABLAS DE DESPACHO por puesto (las que se descubren en caliente).
  // La tabla física se crea por SQL (setup_tabla_puesto); aquí el admin la ENCIENDE/APAGA en el
  // menú (activo) y ajusta su nombre visible / puesto. Solo el admin la ve (menuOrder). Escribe
  // con la sesión del propio admin (RLS td_all + en_horario()=true para admin).
  tablas_despacho: {
    label: 'Tablas de despacho',
    icon: '🚌',
    pk: 'tabla',
    pkEditable: false,
    noCreate: true, // las tablas físicas se crean por SQL (setup_tabla_puesto), no como fila suelta
    noDelete: true, // quitar la fila la saca del menú de TODOS; se hace por SQL a conciencia
    select: '*',
    searchCols: ['label', 'tabla', 'puesto'],
    defaultOrder: { col: 'label', asc: true },
    columns: [
      { key: 'label', label: 'Nombre', m: true },
      { key: 'tabla', label: 'Tabla (BD)' },
      { key: 'puesto', label: 'Puesto', m: true },
      { key: 'activo', label: 'Activa', badge: true, m: true },
      { key: 'sin_sonar', label: 'Sin SONAR', badge: true },
    ],
    fields: [
      { key: 'tabla', label: 'Tabla (BD)', type: 'text', hint: 'Nombre físico en la base. No se edita: se define al crearla por SQL.' },
      { key: 'label', label: 'Nombre visible', type: 'text', required: true, hint: 'Como aparece en el menú (ej. 136II).' },
      { key: 'puesto', label: 'Puesto', type: 'textsel', optionsFrom: { table: 'puestos', col: 'nombre' }, hint: 'Debe coincidir con el puesto: define quién (qué despachador) la ve.' },
      { key: 'activo', label: '¿Activa? (aparece en el menú)', type: 'boolean', default: false, hint: 'Enciéndela para que la tabla salga en el submenú 🚌 Despachos. Apágala para ocultarla.' },
      { key: 'sin_sonar', label: '¿Registra sin enviar a SONAR?', type: 'boolean', default: false, hint: 'Si está activo, al despachar solo se guarda el registro local (quién despachó, móvil, conductor, hora, GPS) y NO se envía a SONAR.' },
    ],
  },

  ubicaciones: {
    label: 'Ubicaciones',
    icon: '📍',
    readonly: true,
    pk: 'mid',
    pkEditable: false,
    select: '*',
    searchCols: ['movil', 'placa', 'driver_name', 'address', 'ruta'],
    defaultOrder: { col: 'movil', asc: true },
    filters: [
      { col: 'motor', label: 'Motor', options: ['Encendido', 'Apagado'] },
    ],
    columns: [
      { key: 'movil', label: 'Móvil', m: true },
      { key: 'placa', label: 'Placa' },
      { key: 'ruta', label: 'Última ruta', m: true },
      { key: 'motor', label: 'Motor', badge: true, m: true },
      { key: 'driver_name', label: 'Conductor', m: true },
      { key: 'speed', label: 'Vel. (km/h)' },
      { key: 'address', label: 'Dirección' },
      { key: 'gps_gmt', label: 'Hora GPS' },
      { key: 'actualizado', label: 'Actualizado' },
    ],
    fields: [
      { key: 'movil', label: 'Móvil', type: 'text' },
      { key: 'placa', label: 'Placa', type: 'text' },
      { key: 'latitude', label: 'Latitud', type: 'number' },
      { key: 'longitude', label: 'Longitud', type: 'number' },
      { key: 'speed', label: 'Velocidad', type: 'number' },
      { key: 'address', label: 'Dirección', type: 'text' },
      { key: 'driver_name', label: 'Conductor', type: 'text' },
      { key: 'gps_gmt', label: 'Hora GPS', type: 'datetime' },
    ],
  },

  vehiculos: {
    label: 'Vehículos',
    icon: '🚐',
    pk: 'id',
    pkEditable: false,
    select: '*, prop:propietario_id(nombre)',
    searchCols: ['numero', 'placa'],
    defaultOrder: { col: 'numero', asc: true },
    columns: [
      { key: 'numero', label: 'Móvil', m: true },
      { key: 'placa', label: 'Placa', m: true },
      { path: 'prop.nombre', label: 'Propietario', m: true },
    ],
    fields: [
      { key: 'numero', label: 'Móvil', type: 'text', required: true },
      { key: 'placa', label: 'Placa', type: 'text' },
      { key: 'propietario_id', label: 'Propietario', type: 'fk', fk: { table: 'propietarios', sel: 'id,nombre', label: 'nombre', order: 'nombre' } },
    ],
  },

  vehiculosgps: {
    label: 'Vehículos GPS',
    icon: '📍',
    readonly: true,
    pk: 'id',
    pkEditable: false,
    select: '*',
    searchCols: ['movil', 'placa', 'tracker_id'],
    defaultOrder: { col: 'movil', asc: true },
    columns: [
      { key: 'tracker_id', label: 'Tracker', m: true },
      { key: 'gps_vehiculo_id', label: 'ID GPS' },
      { key: 'placa', label: 'Placa', m: true },
      { key: 'movil', label: 'Móvil', m: true },
    ],
    fields: [
      { key: 'tracker_id', label: 'Tracker', type: 'text' },
      { key: 'gps_vehiculo_id', label: 'ID GPS', type: 'text' },
      { key: 'placa', label: 'Placa', type: 'text' },
      { key: 'movil', label: 'Móvil', type: 'text' },
    ],
  },

  parque_automotor: {
    label: 'Parque automotor',
    icon: '🚍',
    readonly: true,        // solo consulta
    despachador: true,     // visible para despachadores y admin
    pk: 'id',
    pkEditable: false,
    select: '*',
    searchCols: ['numero_interno', 'placa', 'ruta', 'propietario', 'marca'],
    privateCols: ['propietario'], // no se busca por el dueño si el rol no puede verlo
    // Sin permiso para ver al dueño, los datos personales NI SIQUIERA se piden: la consulta
    // enumera las demás columnas en vez de traer '*', así no viajan al navegador.
    selectSinPrivados: 'id,numero_interno,placa,centro_costos,sistema_ruta,ruta,marca,combustible,tecnologia_emision,clase_vehiculo,tipo_carroceria,color,cap_sentados,cap_pie,capacidad_to,linea,cilindraje,modelo,fecha_matricula,num_matricula,num_tarjeta_operacion,vence_tarjeta_operacion,num_soat,vence_soat,aseguradora_soat,num_tecnomecanica,vence_tecnomecanica,estado',
    defaultOrder: { col: 'numero_interno', asc: true },
    baseFilter: [{ col: 'estado', op: 'neq', val: 'Desvinculado' }], // ocultar desvinculados
    filters: [
      { col: 'estado', label: 'Estado', options: ['Activo', 'Inactivo'] },
    ],
    columns: [
      { key: 'numero_interno', label: 'Móvil', m: true },
      { key: 'placa', label: 'Placa', m: true },
      { label: 'QR', qr: 'placa' },
      { key: 'ruta', label: 'Ruta', m: true },
      { key: 'vence_soat', label: 'SOAT', band: true, m: true },
      { key: 'vence_tecnomecanica', label: 'Tecnomec.', band: true, m: true },
      { key: 'vence_tarjeta_operacion', label: 'T. operación', band: true },
      { key: 'estado', label: 'Estado', badge: true },
      { label: 'Docs', docsbtn: true, m: true },
    ],
    fields: [
      { key: 'numero_interno', label: 'Móvil (N° interno)', type: 'text', section: 'General' },
      { key: 'placa', label: 'Placa', type: 'text', section: 'General' },
      { key: 'estado', label: 'Estado', type: 'text', section: 'General' },
      { key: 'centro_costos', label: 'Centro de costos', type: 'text', section: 'General' },
      { key: 'sistema_ruta', label: 'Sistema de ruta', type: 'text', section: 'General' },
      { key: 'ruta', label: 'Ruta', type: 'text', section: 'General' },
      { key: 'marca', label: 'Marca', type: 'text', section: 'Técnico' },
      { key: 'modelo', label: 'Modelo (año)', type: 'number', section: 'Técnico' },
      { key: 'linea', label: 'Línea', type: 'text', section: 'Técnico' },
      { key: 'cilindraje', label: 'Cilindraje', type: 'text', section: 'Técnico' },
      { key: 'combustible', label: 'Combustible', type: 'text', section: 'Técnico' },
      { key: 'tecnologia_emision', label: 'Tecnología emisión', type: 'text', section: 'Técnico' },
      { key: 'clase_vehiculo', label: 'Clase', type: 'text', section: 'Técnico' },
      { key: 'tipo_carroceria', label: 'Carrocería', type: 'text', section: 'Técnico' },
      { key: 'color', label: 'Color', type: 'text', section: 'Técnico' },
      { key: 'cap_sentados', label: 'Cap. sentados', type: 'number', section: 'Técnico' },
      { key: 'cap_pie', label: 'Cap. de pie', type: 'number', section: 'Técnico' },
      { key: 'capacidad_to', label: 'Capacidad T.O.', type: 'number', section: 'Técnico' },
      // `privado`: datos personales del dueño del bus. Los ven administración y operaciones,
      // que son quienes gestionan con el afiliado; el resto de roles ni los ve ni busca por ellos.
      { key: 'propietario', label: 'Propietario', type: 'text', section: 'Propietario', privado: true },
      { key: 'identificacion', label: 'Identificación', type: 'text', section: 'Propietario', privado: true },
      { key: 'direccion', label: 'Dirección', type: 'text', section: 'Propietario', privado: true },
      { key: 'telefono', label: 'Teléfono', type: 'text', section: 'Propietario', privado: true },
      { key: 'correo', label: 'Correo', type: 'text', section: 'Propietario', privado: true },
      { key: 'administrador', label: 'Administrador', type: 'text', section: 'Propietario', privado: true },
      { key: 'correo_admin', label: 'Correo administrador', type: 'text', section: 'Propietario', privado: true },
      { key: 'fecha_matricula', label: 'Fecha matrícula', type: 'date', section: 'Documentos' },
      { key: 'num_matricula', label: 'N° matrícula', type: 'text', section: 'Documentos' },
      { key: 'num_tarjeta_operacion', label: 'N° tarjeta operación', type: 'text', section: 'Documentos' },
      { key: 'vence_tarjeta_operacion', label: 'Vence tarjeta operación', type: 'date', section: 'Documentos' },
      { key: 'num_soat', label: 'N° SOAT', type: 'text', section: 'Documentos' },
      { key: 'vence_soat', label: 'Vence SOAT', type: 'date', section: 'Documentos' },
      { key: 'aseguradora_soat', label: 'Aseguradora SOAT', type: 'text', section: 'Documentos' },
      { key: 'num_tecnomecanica', label: 'N° tecnomecánica', type: 'text', section: 'Documentos' },
      { key: 'vence_tecnomecanica', label: 'Vence tecnomecánica', type: 'date', section: 'Documentos' },
    ],
  },

  conductores: {
    label: 'Conductores', icon: '👤', pk: 'id', pkEditable: false, select: '*',
    searchCols: ['nombre'], defaultOrder: { col: 'nombre', asc: true },
    columns: [{ key: 'nombre', label: 'Nombre', m: true }],
    fields: [{ key: 'nombre', label: 'Nombre', type: 'text', required: true }],
  },
  conductores_sonar: {
    label: 'Conductores SONAR', icon: '🪪', readonly: true, despachador: true, pk: 'id', pkEditable: false, select: '*',
    baseFilter: [{ col: 'status', op: 'eq', val: 'ENABLED' }], // solo conductores habilitados (ocultar DISABLED)
    searchCols: ['nombre', 'cedula', 'codigo'], defaultOrder: { col: 'nombre', asc: true },
    columns: [
      { key: 'dr_id', label: 'DrvId' },
      { key: 'nombre', label: 'Nombre', m: true },
      { key: 'cedula', label: 'Cédula', despHide: true }, // dato sensible: oculto al despachador
      { key: 'codigo', label: 'Código', m: true, despHide: true }, // oculto al despachador
      { key: 'cellphone', label: 'Celular' },
      { key: 'status', label: 'Estado', badge: true, m: true },
    ],
    fields: [
      { key: 'dr_id', label: 'DrvId (SONAR)', type: 'text' },
      { key: 'nombre', label: 'Nombre', type: 'text' },
      { key: 'cedula', label: 'Cédula', type: 'text' },
      { key: 'codigo', label: 'Código', type: 'text' },
      { key: 'cellphone', label: 'Celular', type: 'text' },
      { key: 'email', label: 'Email', type: 'text' },
      { key: 'mid', label: 'mId', type: 'text' },
      { key: 'status', label: 'Estado', type: 'text' },
    ],
  },
  restricciones_rutas: {
    label: 'Restricciones de rutas',
    icon: '🚫',
    despachador: true,     // el despachador la ve (solo lectura); el AUDITOR las crea/edita
    pk: 'id',
    pkEditable: false,
    select: '*',
    searchCols: ['vehiculo', 'conductor', 'ruta', 'novedad', 'propietario'],
    privateCols: ['propietario'],
    selectSinPrivados: 'id,key_origen,ruta,fecha_novedad,fecha_restriccion,vehiculo,novedad,conductor,viajes_hora,hora_inicial,hora_finalizacion,estado,observaciones,usuario,accion_usuario,despachador_am,numero_am,despachador_pm,numero_pm,creado_en,ruta_restringida,modo,tabla,hora_viaje,levantada_en,levantada_por,levantada_motivo,creado_por_uid',
    defaultOrder: { col: 'id', asc: false },   // la ultima que se monto, de primera (creado_en empata en las 815 del CSV)
    filters: [
      // sql/303: la etapa sale de la fecha (applyQueryFilters arma la consulta de «etapa_restr»)
      { col: 'etapa_restr', label: 'Estado', chips: true, options: [
        { value: 'PRELIMINAR', label: '⚠️ Preliminar' }, { value: 'DEFINITIVA', label: '🚫 Definitiva' },
        { value: 'CONGELADA', label: '❄️ Congelada' }, { value: 'CANCELADA', label: '✖ Cancelada' }] },
    ],
    columns: [
      { key: 'fecha_novedad', label: 'F. novedad', m: true },
      { key: 'vehiculo', label: 'Móvil', m: true },
      { key: 'tabla', label: 'Tabla' },
      { key: 'ruta_restringida', label: 'Ruta restr.', m: true },
      { key: 'modo', label: 'Tipo' },
      { key: 'fecha_restriccion', label: 'F. restricción', m: true },
      { key: 'viajes_hora', label: 'Detalle' },
      { key: 'novedad', label: 'Novedad' },
      { key: 'estado', label: 'Estado', badge: true, m: true, calc: (r) => restrEtapa(r) },
    ],
    fields: [
      { key: 'fecha_novedad', label: 'Fecha novedad', type: 'date', section: 'General' },
      { key: 'ruta', label: 'Ruta infracción', type: 'textsel', optionsFrom: { table: 'itinerarios', col: 'nombre' }, section: 'General', hint: 'Ruta donde ocurrió la infracción (informativo). Elígela de la lista.' },
      { key: 'vehiculo', label: 'Móvil (N° interno)', type: 'textsel', optionsFrom: { table: 'vehiculos', col: 'numero' }, section: 'General', requiredWhen: { field: 'tabla', in: PUESTO_TABLE_KEYS }, hint: 'En tablas de puesto el bloqueo es por móvil (obligatorio ahí). En Despachos es opcional (ahí bloquea el conductor). Elígelo de la lista para que coincida con el despacho.' },
      { key: 'conductor', label: 'Conductor', type: 'textsel', optionsFrom: { table: 'conductores_sonar', col: 'nombre', where: ['status', 'ENABLED'] }, section: 'General', requiredWhen: { field: 'tabla', in: ['despachos'] }, hint: 'Con «despachos» la restricción es del CONDUCTOR: no lo deja despachar en ninguna tabla, ruta ni móvil dentro de la franja (obligatorio ahí). Elígelo de la lista para que coincida EXACTO con el despacho.' },
      { key: 'novedad', label: 'Novedad (qué incumplió)', type: 'text', section: 'General' },
      { key: 'tabla', label: 'Tabla / puesto donde aplica', type: 'enum', options: [...PUESTO_TABLE_KEYS, 'despachos'], required: true, default: 'despachos', section: 'Restricción', hint: '«despachos» = POR CONDUCTOR: no lo deja despachar en NINGUNA tabla, ruta ni móvil dentro de la franja horaria (sql/210). Una tabla de puesto (laureles, t_130, …) = bloquea un MÓVIL en una RUTA, solo en esa tabla.' },
      { key: 'fecha_restriccion', label: 'Fecha en que se cumple la restricción', type: 'date', required: true, section: 'Restricción', hint: 'Se monta como PRELIMINAR, de 1 a 3 días antes: avisa al despachador y al conductor y todavía no bloquea. Ese día pasa sola a DEFINITIVA y bloquea. La fecha debe ser de mañana en adelante (una para hoy solo la monta el líder de control).' },
      { key: 'ruta_restringida', label: 'Ruta a restringir', type: 'textsel', optionsFrom: { table: 'itinerarios', col: 'nombre' }, section: 'Restricción', showWhen: { field: 'tabla', in: PUESTO_TABLE_KEYS }, requiredWhen: { field: 'tabla', in: PUESTO_TABLE_KEYS }, hint: 'Ruta del viaje castigado (p. ej. 192). Elígela de la lista. Solo para tablas de puesto.' },
      { key: 'modo', label: 'Tipo de restricción', type: 'enum', options: ['VIAJE', 'HORA'], section: 'Restricción', showWhen: { field: 'tabla', in: PUESTO_TABLE_KEYS }, requiredWhen: { field: 'tabla', in: PUESTO_TABLE_KEYS }, hint: 'VIAJE = un viaje puntual (ruta + hora de salida). HORA = una franja. Solo para tablas de puesto.' },
      { key: 'hora_viaje', label: 'Hora del viaje a restringir', type: 'time', section: 'Restricción', showWhen: { field: 'modo', in: ['VIAJE'] }, hint: 'Hora de salida del viaje castigado. Se bloquea ±30 min alrededor.' },
      { key: 'hora_inicial', label: 'Hora inicial (franja)', type: 'time', section: 'Restricción', hint: 'Franja bloqueada: para la restricción por conductor o para tipo HORA (puesto). Sin franja, queda restringido todo el día.' },
      { key: 'hora_finalizacion', label: 'Hora finalización (franja)', type: 'time', section: 'Restricción' },
      { key: 'viajes_hora', label: 'Detalle (texto libre)', type: 'text', section: 'Restricción', hint: 'Opcional, p. ej. "se restringe viaje 10:45 ruta 192".' },
      // El estado ya no se escribe aquí (sql/303): se cancela, se congela o se reprograma con los botones de la fila
      { key: 'observaciones', label: 'Observaciones', type: 'text', section: 'Restricción' },
      { key: 'propietario', label: 'Propietario', type: 'text', section: 'Propietario', privado: true },
      { key: 'correo_propietario', label: 'Correo propietario', type: 'text', section: 'Propietario', privado: true },
      { key: 'celular_propietario', label: 'Celular propietario', type: 'text', section: 'Propietario', privado: true },
      { key: 'despachador_am', label: 'Despachador AM', type: 'text', section: 'Despacho' },
      { key: 'numero_am', label: 'Número AM', type: 'text', section: 'Despacho' },
      { key: 'despachador_pm', label: 'Despachador PM', type: 'text', section: 'Despacho' },
      { key: 'numero_pm', label: 'Número PM', type: 'text', section: 'Despacho' },
      { key: 'key_origen', label: 'KEY (origen)', type: 'text', section: 'Meta', readOnly: true },
      { key: 'usuario', label: 'Usuario', type: 'text', section: 'Meta' },
      { key: 'accion_usuario', label: 'Acción usuario', type: 'text', section: 'Meta' },
    ],
  },
  itinerarios: {
    label: 'Itinerarios SONAR', icon: '🧭', readonly: true, pk: 'id', pkEditable: false, select: '*',
    searchCols: ['nombre', 'grupo', 'itid'], defaultOrder: { col: 'nombre', asc: true },
    columns: [
      { key: 'itid', label: 'ItId' },
      { key: 'nombre', label: 'Nombre', m: true },
      { key: 'grupo', label: 'Grupo', m: true },
    ],
    fields: [
      { key: 'itid', label: 'ItId (SONAR)', type: 'text' },
      { key: 'nombre', label: 'Nombre', type: 'text' },
      { key: 'grupo', label: 'Grupo', type: 'text' },
    ],
  },
  rutas: {
    label: 'Rutas', icon: '🛣️', pk: 'id', pkEditable: false, select: '*',
    searchCols: ['nombre'], defaultOrder: { col: 'nombre', asc: true },
    columns: [{ key: 'nombre', label: 'Nombre', m: true }],
    fields: [{ key: 'nombre', label: 'Nombre', type: 'text', required: true }],
  },
  despachadores: {
    label: 'Despachadores', icon: '🧑‍💼', pk: 'id', pkEditable: false, select: '*',
    searchCols: ['nombre'], defaultOrder: { col: 'nombre', asc: true },
    columns: [{ key: 'nombre', label: 'Nombre', m: true }],
    fields: [{ key: 'nombre', label: 'Nombre', type: 'text', required: true }],
  },

  // PERFIL SOCIODEMOGRÁFICO (solo admin; RLS perfil_admin, sql/75): 1 fila por persona, conductores y
  // administrativos, activos e inactivos. "+ Nuevo" = empleado nuevo (crea su vinculación en el historial).
  perfilsociodemografico: {
    label: 'Perfil sociodemográfico',
    icon: '👥',
    pk: 'id',
    pkEditable: false,
    noDelete: true, // una persona no se borra: se pasa a INACTIVO (borrarla también borraría su historial)
    select: '*',
    searchCols: ['nombre', 'cedula', 'codigo', 'placa', 'cargo', 'celular'],
    // Del ingreso mas reciente al mas antiguo: lo que se consulta a diario es quien entro
    // ultimo. Los que no tienen fecha van al final, no de primeros.
    defaultOrder: { col: 'fecha_ingreso', asc: false, then: { col: 'nombre', asc: true } },
    filters: [
      { col: 'estado', label: 'Estado', options: PL.estado, chips: true },
      { col: 'tipo', label: 'Tipo', options: PL.tipo, chips: true },
      { col: 'calidad', label: 'Datos', options: ['POR CORREGIR', 'OK'], chips: true },
    ],
    columns: [
      { key: 'cedula', label: 'Cédula', m: true },
      { key: 'nombre', label: 'Nombre', m: true },
      { key: 'tipo', label: 'Tipo', badge: true, m: true },
      { key: 'estado', label: 'Estado', badge: true, m: true },
      { key: 'cargo', label: 'Cargo' },
      { key: 'celular', label: 'Celular' },
      { label: 'Edad', calc: edadPerfil },
      { label: 'Años en APL', calc: antiguedadPerfil },
      { key: 'eps', label: 'EPS' },
      { key: 'calidad', label: 'Datos', badge: true },
      { label: 'Hoja de vida', badge: true, calc: (r) => (hojaVidaFaltantes(r).length ? 'INCOMPLETO' : 'COMPLETO') },
    ],
    // Excel: TODA la ficha (cada campo) + edad y antigüedad calculadas
    exportCols: [
      ...PERFIL_FIELDS.map((f) => (f.type === 'lista'
        ? { label: f.label, calc: (r) => hvListaTexto(f.key, r[f.key]) }
        : { key: f.key, label: f.label })),
      { label: 'Hoja de vida: falta', calc: (r) => hojaVidaFaltantes(r).join(', ') },
      { label: 'Edad', calc: edadPerfil },
      { label: 'Años en APL', calc: antiguedadPerfil },
      { key: 'calidad', label: 'Calidad de datos' },
      { key: 'habeas_data_aceptado_en', label: 'Autorizó tratamiento de datos' },
      { key: 'actualizado_en', label: 'Actualizado en' },
      { key: 'key_appsheet', label: 'KEY AppSheet' },
      { key: 'adjuntos', label: 'Adjuntos AppSheet (rutas)' },
    ],
    fields: PERFIL_FIELDS,
  },
  // Siniestros de vehículos (sql/79). Vienen de AppSheet -> hoja de Google; la app los trae
  // con el botón "🔄 Traer siniestros". Aquí no se editan: se consultan, filtran y descargan.
  // PQRSF: lo que radican los usuarios del servicio. Se trae de la hoja publicada (sql/89) y
  // aqui solo se consulta: la radicacion sigue en AppSheet. El cumplimiento que se muestra es
  // el CALCULADO con las fechas, no la columna de la hoja (que se contradice consigo misma).
  pqrsf: {
    label: 'PQRSF',
    icon: '📣',
    readonly: true,
    fichaDetalle: true,
    pk: 'key',
    pkEditable: false,
    select: '*',
    searchCols: ['radicado', 'numero_interno', 'placa', 'ruta', 'motivo', 'descripcion',
      'usuario_nombre', 'responsable_destino', 'conductor'],
    defaultOrder: { col: 'fecha_radicado', asc: false },
    filters: [
      { col: 'tipo', label: 'Tipo', chips: true, options: [
        { value: 'QUEJA', label: 'Queja' }, { value: 'PETICION', label: 'Petici\u00f3n' },
        { value: 'RECLAMO', label: 'Reclamo' }, { value: 'SUGERENCIA', label: 'Sugerencia' },
        { value: 'FELICITACIONES', label: 'Felicitaci\u00f3n' }] },
      { col: 'cumplimiento', label: 'Cumplimiento', chips: true, options: [
        { value: 'A TIEMPO', label: '\u2705 A tiempo' }, { value: 'FUERA DE PLAZO', label: '\u23f0 Fuera de plazo' },
        { value: 'SIN RESPUESTA', label: '\u274c Sin respuesta' }] },
      { col: 'estado', label: 'Estado', chips: true, options: ['ABIERTA', 'CERRADA'] },
      { col: 'medio_recibido', label: 'Medio', options: ['TELEFONICO', 'CORREO', 'WHATSAAP', 'PAGINA WEB', 'PRESENCIAL'] },
      { col: 'fecha_radicado', label: 'Fecha', type: 'daterange' },
    ],
    columns: [
      { key: 'fecha_radicado', label: 'Radicado el', m: true },
      { key: 'radicado', label: 'Radicado', m: true },
      { key: 'tipo', label: 'Tipo', badge: true, m: true },
      { key: 'motivo', label: 'Motivo', m: true },
      { key: 'numero_interno', label: 'M\u00f3vil', m: true },
      { key: 'ruta', label: 'Ruta' },
      { key: 'conductor', label: 'Conductor' },
      { key: 'responsable_destino', label: '\u00c1rea de destino' },
      { key: 'estado', label: 'Estado', badge: true },
      { key: 'estado_app', label: 'En la app', badge: true },
      { key: 'cumplimiento', label: 'Cumplimiento', badge: true, m: true },
      { key: 'dias_respuesta', label: 'D\u00edas' },
      { key: 'fecha_limite', label: 'L\u00edmite' },
      { key: 'fecha_respuesta', label: 'Respondida' },
      { key: 'medio_recibido', label: 'Medio' },
      { key: 'urgencia', label: 'Urgencia' },
      { key: 'placa', label: 'Placa' },
    ],
    exportCols: ['fecha_radicado', 'radicado', 'tipo', 'motivo', 'urgencia', 'medio_recibido',
      'numero_interno', 'placa', 'ruta', 'propietario', 'conductor', 'conductor_cedula',
      'fecha_suceso', 'hora_suceso', 'direccion_suceso', 'descripcion',
      'responsable_radicacion', 'responsable_destino', 'estado', 'fecha_limite', 'fecha_respuesta',
      'dias_respuesta', 'cumplimiento', 'estado_app', 'respondido_por', 'respondido_el',
      'cumplimiento_origen', 'estado_envio', 'requiere_proceso',
      'consecutivo_proceso', 'decision_final', 'estado_descargos'],
  },
  siniestros: {
    label: 'Siniestros',
    icon: '🚨',
    readonly: true,
    fichaDetalle: true,   // no se edita, pero cada fila abre el reporte completo (ojito 👁️)
    pk: 'key',
    pkEditable: false,
    select: '*',
    searchCols: ['placa', 'numero_interno', 'conductor_nombre', 'conductor_codigo', 'conductor_cedula',
      'tercero_nombre', 'tercero_placa', 'ruta', 'afiliado', 'lugar'],
    defaultOrder: { col: 'fecha', asc: false },
    filters: [
      { col: 'gravedad', label: 'Gravedad', options: ['SOLO DAÑOS', 'HERIDO'], chips: true },
      { col: 'responsabilidad', label: 'Responsable', options: ['SI', 'NO', 'POR DEFINIR'], chips: true },
      { col: 'categorizacion', label: 'Categoría', options: ['LEVE', 'MODERADO', 'GRAVE'], chips: true },
      { col: 'estado', label: 'Estado', options: ['ABIERTO', 'CERRADO'], chips: true },
      { col: 'fecha', label: 'Fecha', type: 'daterange' },
    ],
    columns: [
      { key: 'fecha', label: 'Fecha', m: true },
      { key: 'numero_interno', label: 'Móvil', m: true },
      { key: 'placa', label: 'Placa', m: true },
      { key: 'ruta', label: 'Ruta' },
      { key: 'conductor_nombre', label: 'Conductor', m: true },
      { key: 'gravedad', label: 'Gravedad', badge: true, m: true },
      { key: 'responsabilidad', label: 'Responsable', badge: true },
      { key: 'categorizacion', label: 'Categoría', badge: true },
      { key: 'tipo_lesion', label: 'Tipo de lesión' },
      { key: 'estado', label: 'Estado', badge: true },
      { key: 'monto', label: 'Monto' },
    ],
    exportCols: [
      { key: 'key', label: 'KEY' }, { key: 'fecha', label: 'Fecha del siniestro' },
      { key: 'mes_reporte', label: 'Mes del reporte' }, { key: 'numero_interno', label: 'Móvil' },
      { key: 'placa', label: 'Placa' }, { key: 'ruta', label: 'Ruta' }, { key: 'afiliado', label: 'Afiliado' },
      { key: 'conductor_codigo', label: 'Código conductor' }, { key: 'conductor_cedula', label: 'Cédula conductor' },
      { key: 'conductor_nombre', label: 'Conductor' }, { key: 'conductor_celular', label: 'Celular conductor' },
      { key: 'conductor_fecha_ingreso', label: 'Ingreso del conductor' },
      { key: 'gravedad', label: 'Gravedad' }, { key: 'responsabilidad', label: 'Responsabilidad del conductor' },
      { key: 'categorizacion', label: 'Categorización' }, { key: 'tipo_lesion', label: 'Tipo de lesión' },
      { key: 'tipo_conciliacion', label: 'Tipo de conciliación' }, { key: 'monto', label: 'Monto' },
      { key: 'monto_texto', label: 'Monto en texto' }, { key: 'estado', label: 'Estado administrativo' },
      { key: 'estado_inicio', label: 'Estado inicio' }, { key: 'causa', label: 'Causa probable' },
      { key: 'norma', label: 'Norma' }, { key: 'hipotesis', label: 'Hipótesis' }, { key: 'factor', label: 'Factor' },
      { key: 'lugar', label: 'Lugar reportado' }, { key: 'coordenadas', label: 'Coordenadas' },
      { key: 'observaciones', label: 'Observaciones' }, { key: 'danos_empresa', label: 'Daños de la empresa' },
      { key: 'lesiones', label: 'Descripción de lesiones' },
      { key: 'tercero_nombre', label: 'Tercero afectado' }, { key: 'tercero_placa', label: 'Placa del tercero' },
      { key: 'tercero_cedula', label: 'Cédula del tercero' }, { key: 'tercero_telefono', label: 'Teléfono del tercero' },
      { key: 'tercero_correo', label: 'Correo del tercero' }, { key: 'tercero_aseguradora', label: 'Aseguradora del tercero' },
      { key: 'tercero_danos', label: 'Daños del tercero' },
      { key: 'usuario_app', label: 'Reportó (app)' }, { key: 'usuario_logistica', label: 'Usuario logística' },
      { key: 'autorizacion_datos', label: 'Autorización de datos' },
      { key: 'reportado_en', label: 'Reportado el', dt: true },
    ],
    fields: [],
  },
  // Eventos de conducción (sql/81-84): excesos de velocidad y puertas abiertas en marcha, con el
  // conductor que iba manejando. Los trae solo el barrido nocturno desde SONAR: aquí se consultan.
  // 🚓 Infracciones de tránsito (sql/211): el histórico que se llevaba en Excel + el archivo que llega cada
  // mes, en UN SOLO formato. No se edita: entra por «📥 Importar infracciones» (la base lo pasa al formato
  // del histórico) y cada fila abre su ficha, donde se corrige el conductor de los NN y Electrónicos.
  // La descarga a Excel sale con los MISMOS 19 encabezados del histórico y en su orden; lo nuevo, al final.
  infracciones_transito: {
    label: 'Infracciones de tránsito',
    icon: '🚓',
    readonly: true,
    fichaDetalle: true,
    pk: 'id',
    pkEditable: false,
    select: '*',
    searchCols: ['nombre_conductor', 'cedula_conductor', 'codigo_conductor', 'placa', 'numero_interno', 'nro_comparendo',
      'codigo_infraccion', 'ruta', 'infraccion'],
    defaultOrder: { col: 'fecha_infraccion', asc: false, then: { col: 'posible_hora', asc: false } },
    filters: [
      { col: 'tipo_comparendo', label: 'Tipo', chips: true, options: [
        { value: 'INFRACCIÓN', label: 'Infracción' }, { value: 'EDUCATIVO', label: 'Educativo' },
        { value: 'ELECTRÓNICO', label: 'Electrónico' }, { value: 'NN O STICKER', label: 'NN o Sticker' }] },
      { col: 'conductor_segun', label: 'Conductor', chips: true, options: [
        { value: 'COMPARENDO', label: 'El del comparendo' }, { value: 'SONAR', label: 'Según SONAR' },
        { value: 'MANUAL', label: 'Corregido a mano' }, { value: 'SIN DATO', label: 'Sin conductor' },
        { value: 'HISTORICO', label: 'Del histórico' }] },
      { col: 'fecha_infraccion', label: 'Fecha', type: 'daterange' },
    ],
    columns: [
      { key: 'fecha_infraccion', label: 'Fecha', m: true },
      { key: 'posible_hora', label: 'Hora' },
      { key: 'numero_interno', label: 'Móvil', m: true },
      { key: 'placa', label: 'Placa' },
      { key: 'ruta', label: 'Ruta' },
      { key: 'nombre_conductor', label: 'Conductor', m: true },
      { key: 'codigo_conductor', label: 'Código' },
      { key: 'codigo_infraccion', label: 'Infracción', m: true },
      { key: 'tipo_comparendo', label: 'Tipo', badge: true, m: true },
      { key: 'conductor_segun', label: 'Conductor según', badge: true },
      { key: 'nro_comparendo', label: 'Comparendo' },
    ],
    exportCols: [
      { key: 'anio_reporte', label: 'AÑO DEL REPORTE' }, { key: 'mes_reporte', label: 'MES DEL REPORTE' },
      { key: 'dia_reporte', label: 'DIA DEL REPORTE' }, { key: 'fecha_infraccion', label: 'FECHA DE LA INFRACCION' },
      { key: 'codigo_conductor', label: 'CODIGO DEL CONDUCTOR' }, { key: 'cedula_conductor', label: 'ID. CONDUCTOR' },
      { key: 'nombre_conductor', label: 'NOMBRE CONDUCTOR' }, { key: 'fecha_ingreso_conductor', label: 'FECHA DE INGRESO DEL CONDUCTOR' },
      { key: 'cat_licencia', label: 'CAT. LICENCIA DE CONDUCCIÓN' }, { key: 'licencia_expedicion', label: 'FCHA EXPEDICI' },
      { key: 'licencia_vencimiento', label: 'FECHA VENCIMIENTO' }, { key: 'posible_hora', label: 'POSIBLE HORA' },
      { key: 'codigo_infraccion', label: 'CODIGO DE LA INFRACCION' }, { key: 'placa', label: 'PLACA' },
      { key: 'numero_interno', label: 'NRO. INT.' }, { key: 'ruta', label: 'RUTA' },
      { key: 'afiliado', label: 'AFILIADO', privado: true }, { key: 'tipo_comparendo', label: 'TIPO DE COMPARENDO' },
      { key: 'nro_comparendo', label: 'NRO. COMPARENDO' },
      // lo que el histórico no tenía
      { key: 'infraccion', label: 'INFRACCIÓN' }, { key: 'conductor_segun', label: 'CONDUCTOR SEGÚN' },
      { key: 'cedula_infractor', label: 'CÉDULA EN EL COMPARENDO' }, { key: 'nombre_infractor', label: 'NOMBRE EN EL COMPARENDO' },
      { key: 'comparendo_impreciso', label: 'NÚMERO DAÑADO O REPETIDO' }, { key: 'origen', label: 'ORIGEN' },
    ],
    fields: [],
  },
  // 💥 Accidentes de tránsito (sql/212): la hoja ACCIDENTES del mismo archivo mensual de tránsito, en el formato
  // de las infracciones. Cada uno se cruza con los SINIESTROS reportados en la app (misma placa ±1 día): el que no
  // aparece es un accidente que el conductor no reportó. Entra por el mismo «📥 Importar infracciones».
  accidentes_transito: {
    label: 'Accidentes de tránsito',
    icon: '💥',
    readonly: true,
    fichaDetalle: true,
    pk: 'id',
    pkEditable: false,
    select: '*',
    searchCols: ['nombre_conductor', 'cedula_conductor', 'codigo_conductor', 'placa', 'numero_interno', 'nro_croquis',
      'direccion', 'ruta', 'clase_accidente'],
    defaultOrder: { col: 'fecha_accidente', asc: false, then: { col: 'hora', asc: false } },
    filters: [
      { col: 'clase_accidente', label: 'Clase', chips: true, options: [
        { value: 'CHOQUE', label: 'Choque' }, { value: 'ATROPELLO', label: 'Atropello' }, { value: 'OTRO', label: 'Otro' }] },
      { col: 'gravedad', label: 'Gravedad', chips: true, options: [
        { value: 'HERIDO', label: 'Herido' }, { value: 'MUERTO', label: 'Muerto' }, { value: 'SOLO DAÑOS', label: 'Solo daños' }] },
      { col: 'fecha_accidente', label: 'Fecha', type: 'daterange' },
    ],
    columns: [
      { key: 'fecha_accidente', label: 'Fecha', m: true },
      { key: 'hora', label: 'Hora' },
      { key: 'numero_interno', label: 'Móvil', m: true },
      { key: 'placa', label: 'Placa' },
      { key: 'ruta', label: 'Ruta' },
      { key: 'nombre_conductor', label: 'Conductor', m: true },
      { key: 'clase_accidente', label: 'Clase', badge: true, m: true },
      { key: 'gravedad', label: 'Gravedad', badge: true, m: true },
      { key: 'siniestro_key', label: 'Siniestro en la app', calc: (r) => (r.siniestro_key ? 'Reportado' : 'No aparece') },
      { key: 'direccion', label: 'Dirección' },
    ],
    exportCols: [
      { key: 'anio_reporte', label: 'AÑO DEL REPORTE' }, { key: 'mes_reporte', label: 'MES DEL REPORTE' },
      { key: 'dia_reporte', label: 'DIA DEL REPORTE' }, { key: 'fecha_accidente', label: 'FECHA DEL ACCIDENTE' },
      { key: 'hora', label: 'HORA' },
      { key: 'codigo_conductor', label: 'CODIGO DEL CONDUCTOR' }, { key: 'cedula_conductor', label: 'ID. CONDUCTOR' },
      { key: 'nombre_conductor', label: 'NOMBRE CONDUCTOR' }, { key: 'fecha_ingreso_conductor', label: 'FECHA DE INGRESO DEL CONDUCTOR' },
      { key: 'cat_licencia', label: 'CAT. LICENCIA DE CONDUCCIÓN' }, { key: 'licencia_expedicion', label: 'FCHA EXPEDICI' },
      { key: 'licencia_vencimiento', label: 'FECHA VENCIMIENTO' }, { key: 'placa', label: 'PLACA' },
      { key: 'numero_interno', label: 'NRO. INT.' }, { key: 'ruta', label: 'RUTA' },
      { key: 'afiliado', label: 'AFILIADO', privado: true }, { key: 'clase_accidente', label: 'CLASE DE ACCIDENTE' },
      { key: 'gravedad', label: 'GRAVEDAD' }, { key: 'nro_croquis', label: 'NRO. CROQUIS' }, { key: 'direccion', label: 'DIRECCIÓN' },
      { key: 'nro_comparendo', label: 'NRO. COMPARENDO' }, { key: 'conductor_segun', label: 'CONDUCTOR SEGÚN' },
      { key: 'siniestro_key', label: 'REPORTADO COMO SINIESTRO', calc: (r) => (r.siniestro_key ? 'SÍ' : 'NO') },
      { key: 'cedula_infractor', label: 'CÉDULA EN EL REPORTE' }, { key: 'nombre_infractor', label: 'NOMBRE EN EL REPORTE' },
    ],
    fields: [],
  },
  eventos_bus: {
    label: 'Conducción',
    icon: '🚦',
    readonly: true,
    pk: 'id',
    pkEditable: false,
    select: '*',
    searchCols: ['movil', 'conductor', 'conductor_cedula', 'ruta', 'direccion', 'evento'],
    defaultOrder: { col: 'ocurrido_en', asc: false },
    filters: [
      { col: 'categoria', label: 'Tipo', chips: true, options: [
        { value: 'VELOCIDAD', label: '🚦 Velocidad' }, { value: 'PUERTA ABIERTA', label: '🚪 Puerta abierta' }] },
      { col: 'tipo', label: 'Detalle', chips: true, options: [
        { value: 'velocidad', label: 'Más de 60 km/h' }, { value: 'exceso', label: 'Exceso del límite de la vía' },
        { value: 'puerta', label: 'Rodando con puerta abierta' }] },
      { col: 'fecha', label: 'Fecha', type: 'daterange' },
    ],
    columns: [
      { key: 'ocurrido_en', label: 'Cuándo', dt: true, m: true },
      { key: 'movil', label: 'Móvil', m: true },
      { key: 'conductor', label: 'Conductor', m: true },
      { key: 'categoria', label: 'Tipo', badge: true, m: true },
      { key: 'evento', label: 'Evento' },
      { key: 'velocidad', label: 'Velocidad' },
      { key: 'limite', label: 'Límite vía' },
      { key: 'exceso_kmh', label: 'Sobre el límite' },
      { key: 'ruta', label: 'Ruta' },
      { key: 'direccion', label: 'Dónde' },
    ],
    exportCols: [
      { key: 'fecha', label: 'Fecha' }, { key: 'ocurrido_en', label: 'Fecha y hora', dt: true },
      { key: 'movil', label: 'Móvil' }, { key: 'mid', label: 'Tracker' },
      { key: 'categoria', label: 'Tipo' }, { key: 'tipo', label: 'Detalle' },
      { key: 'evento', label: 'Evento SONAR' },
      { key: 'velocidad', label: 'Velocidad (km/h)' }, { key: 'limite', label: 'Límite de la vía' },
      { key: 'exceso_kmh', label: 'Km/h sobre el límite' }, { key: 'sobre_umbral', label: 'Pasó del umbral' },
      { key: 'conductor', label: 'Conductor' }, { key: 'conductor_cedula', label: 'Cédula' },
      { key: 'conductor_codigo', label: 'Código' }, { key: 'ruta', label: 'Ruta' },
      { key: 'direccion', label: 'Dónde' }, { key: 'lat', label: 'Latitud' }, { key: 'lon', label: 'Longitud' },
    ],
    fields: [],
  },
  // Historial de vinculaciones (ingresos / retiros / reingresos) de cada persona. Solo lectura: se
  // alimenta solo al crear, retirar o reintegrar desde el Perfil. `datos_origen` = fila original del CSV.
  perfil_vinculaciones: {
    label: 'Historial de vinculaciones',
    icon: '🗂️',
    readonly: true,
    pk: 'id',
    pkEditable: false,
    select: '*, per:perfilsociodemografico(nombre)',
    searchCols: ['cedula', 'cargo', 'placa', 'key_appsheet'],
    defaultOrder: { col: 'fecha_ingreso', asc: false },
    filters: [
      { col: 'estado', label: 'Estado', options: PL.estado, chips: true },
      { col: 'tipo', label: 'Tipo', options: PL.tipo, chips: true },
      { col: 'tipo_ingreso', label: 'Ingreso', options: PL.tipo_ingreso, chips: true },
    ],
    columns: [
      { key: 'cedula', label: 'Cédula', m: true },
      { path: 'per.nombre', label: 'Nombre', m: true },
      { key: 'tipo', label: 'Tipo', badge: true },
      { key: 'tipo_ingreso', label: 'Ingreso', badge: true, m: true },
      { key: 'fecha_ingreso', label: 'F. ingreso', m: true },
      { key: 'fecha_retiro', label: 'F. retiro', m: true },
      { key: 'estado', label: 'Estado', badge: true },
      { key: 'cargo', label: 'Cargo' },
      { key: 'origen', label: 'Origen' },
    ],
    exportCols: [
      { key: 'cedula', label: 'Cédula' }, { path: 'per.nombre', label: 'Nombre' }, { key: 'tipo', label: 'Tipo' },
      { key: 'tipo_ingreso', label: 'Tipo de ingreso' }, { key: 'fecha_ingreso', label: 'Fecha ingreso' },
      { key: 'fecha_retiro', label: 'Fecha retiro' }, { key: 'estado', label: 'Estado' },
      { key: 'tipo_contrato', label: 'Tipo de contrato' }, { key: 'cargo', label: 'Cargo' }, { key: 'area', label: 'Área' },
      { key: 'salario', label: 'Salario' }, { key: 'centro_costos', label: 'Centro de costos' }, { key: 'placa', label: 'Placa' },
      { key: 'nombre_propietario', label: 'Propietario' }, { key: 'novedad_retiro', label: 'Novedad de retiro' },
      { key: 'origen', label: 'Origen' }, { key: 'key_appsheet', label: 'KEY AppSheet' },
      { key: 'datos_origen', label: 'Fila original completa (CSV)' },
    ],
    fields: [
      { key: 'cedula', label: 'Cédula', type: 'text' },
      { key: 'tipo', label: 'Tipo', type: 'text' },
      { key: 'tipo_ingreso', label: 'Tipo de ingreso', type: 'text' },
      { key: 'fecha_ingreso', label: 'Fecha de ingreso', type: 'date' },
      { key: 'fecha_retiro', label: 'Fecha de retiro', type: 'date' },
      { key: 'estado', label: 'Estado', type: 'text' },
      { key: 'tipo_contrato', label: 'Tipo de contrato', type: 'text' },
      { key: 'cargo', label: 'Cargo', type: 'text' },
      { key: 'area', label: 'Área', type: 'text' },
      { key: 'salario', label: 'Salario', type: 'number' },
      { key: 'centro_costos', label: 'Centro de costos', type: 'text' },
      { key: 'placa', label: 'Placa', type: 'text' },
      { key: 'nombre_propietario', label: 'Propietario', type: 'text' },
      { key: 'novedad_retiro', label: 'Novedad de retiro', type: 'text' },
      { key: 'origen', label: 'Origen', type: 'text' },
      { key: 'key_appsheet', label: 'KEY AppSheet', type: 'text' },
    ],
  },
};

// Construye la config de una tabla de puesto (misma función que Despachos, su propia tabla).
// En las tablas los viajes los programa el administrador: el formulario es muy restringido.
export function configTablaPuesto(label, puesto, opts = {}) {
  // Cuando el que mira es AUDITOR, la tabla de puesto conserva las columnas/campos de control
  // (control interno, horas de control, banderas, quién auditó) para que pueda auditar aquí
  // igual que en Despachos. Para el despachador se ocultan (a él no le aplican).
  const forAudit = !!opts.auditor;
  // No se muestran en el formulario (se ponen solos al despachar o no aplican en una tabla)
  const OCULTOS = new Set(['tipo', 'id', 'sonar_regid', 'despachador_id', 'hora_finalizacion', 'hora_real_despacho', 'hora_llegada']);
  // Se muestran pero NO se pueden modificar (programación del admin o capturado al despachar, ej. ubicación GPS)
  // estado_despacho NO va aquí: el despachador debe poder marcar SI / NO REALIZA EL VIAJE (control)
  const SOLO_LECTURA = new Set(['fecha', 'vehiculo_programado_id', 'hora_programada', 'ruta_programada_id', 'ubicacion']);
  // En las tablas de puesto, "Real" (lo que se despacha) va dentro de "General"
  const REUBICAR = { Real: 'General' };
  let fields = TABLES.despachos.fields
    // Los campos de auditoría/control se ocultan al despachador; el auditor SÍ los ve/edita
    .filter((f) => !OCULTOS.has(f.key) && (forAudit || !f.auditOnly))
    .map((f) => {
      let nf = f;
      if (SOLO_LECTURA.has(f.key)) nf = { ...nf, readOnly: true };
      // como en una tabla el tipo siempre es TABLA, los campos "Programado" se ven siempre (sin showWhen de tipo)
      if (nf.showWhen && nf.showWhen.field === 'tipo') { nf = { ...nf }; delete nf.showWhen; }
      if (REUBICAR[nf.section]) nf = { ...nf, section: REUBICAR[nf.section] };
      return nf;
    });
  // Reagrupa por sección (conservando el orden original dentro de cada una) para que no
  // se repita el título "General" tras haber movido allí los campos de "Real".
  const ORDEN_SECC = ['General', 'Programado en tabla', 'Indicadores', 'Control / Auditoría', 'Notas'];
  const _pres = [];
  fields.forEach((f) => { const s = f.section || ''; if (!_pres.includes(s)) _pres.push(s); });
  const _rank = (s) => { const i = ORDEN_SECC.indexOf(s); return i < 0 ? 100 + _pres.indexOf(s) : i; };
  fields = _pres.slice().sort((a, b) => _rank(a) - _rank(b))
    .flatMap((s) => fields.filter((f) => (f.section || '') === s));
  // Las columnas de control (auditCol) se ocultan al despachador; el auditor sí las ve
  const columns = forAudit ? TABLES.despachos.columns.slice() : TABLES.despachos.columns.filter((c) => !c.auditCol);
  // Filtro de fecha: una sola fecha (no rango). Se quita el filtro "Tipo" (en una tabla
  // de puesto todo es TABLA; el despacho LIBRE solo existe en Despachos).
  const filters = TABLES.despachos.filters
    .filter((f) => f.col !== 'tipo')
    .map((f) => (f.col === 'fecha' && f.type === 'daterange') ? { col: 'fecha', label: 'Fecha', type: 'date' } : f);
  // Orden: por día (más reciente primero) y dentro del día por HORA ascendente
  const defaultOrder = { col: 'fecha', asc: false, then: { col: 'hora', asc: true } };
  // El embed con `auditores` (quién auditó) solo se conserva para el auditor; al despachador se le quita
  const select = forAudit ? TABLES.despachos.select : TABLES.despachos.select.replace(', aud:auditor_id(nombre)', '');
  // Importación propia de la tabla por puesto (inserta en SU tabla, no en despachos)
  const importar = { rpc: 'importar_tabla_puesto', map: IMPORT_MAP_TABLAS, keyField: 'fecha', tablaParam: true, kept: 'duplicados_omitidos', keptLabel: 'Ya existían (omitidos)' };
  // La tabla pertenece a un puesto: el campo "Ruta" se limita a las rutas de ese puesto (puestos.rutas)
  return { ...TABLES.despachos, fields, columns, filters, defaultOrder, select, label, icon: '🛣️', import: importar, noCreate: true, despachador: false, puesto, routeByPuesto: 'ruta_id', sinSonar: !!opts.sinSonar };
}
