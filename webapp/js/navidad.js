// 🎄 Saludo de Navidad 2026 para todo el equipo (v444).
// Sale UNA vez por persona en cada equipo, del 24 al 31/12/2026: en la app, al entrar (va encima de los avisos, que
// siguen debajo como siempre), y en el menú del conductor (preoperacional.html), al escribir la cédula.
// Va sin nombre a propósito: en el personal y en casi todas las cuentas el nombre empieza por el apellido.
// Desde el 01/01/2027 no hace nada; para quitarlo del todo basta borrar las dos etiquetas <script src="js/navidad.js">.
// Para verlo otra vez (pruebas): agregar ?navidad a la dirección.
(function () {
  'use strict';
  var DESDE = new Date(2026, 11, 24, 0, 0, 0);
  var HASTA = new Date(2027, 0, 1, 0, 0, 0);
  var CLAVE = 'apl-navidad-2026-';

  function forzado() { return /[?&]navidad\b/.test(location.search || ''); }
  function enFechas() { var n = new Date(); return n >= DESDE && n < HASTA; }
  function huella(s) {   // la clave guardada no lleva la cédula ni el correo tal cual
    var h = 5381; s = String(s || 'equipo');
    for (var i = 0; i < s.length; i++) h = ((h << 5) + h + s.charCodeAt(i)) >>> 0;
    return h.toString(36);
  }
  function visto(k) { try { return localStorage.getItem(k) === '1'; } catch (e) { return false; } }
  function marcar(k) { try { localStorage.setItem(k, '1'); } catch (e) { /* modo privado */ } }
  function quieto() { try { return window.matchMedia('(prefers-reduced-motion: reduce)').matches; } catch (e) { return false; } }
  function al(a, b) { return a + Math.random() * (b - a); }

  var CSS = [
    '.nvd-ov{position:fixed;inset:0;z-index:2147483000;display:flex;align-items:center;justify-content:center;padding:12px;',
    'background:radial-gradient(ellipse at 50% 0%,rgba(23,48,92,.86),rgba(4,10,24,.92));overflow:hidden;opacity:0;transition:opacity .35s ease;',
    'font-family:system-ui,-apple-system,"Segoe UI",Roboto,Arial,sans-serif;-webkit-tap-highlight-color:transparent}',
    '.nvd-ov.on{opacity:1}.nvd-ov.fuera{opacity:0}',
    '.nvd-nieve{position:absolute;inset:0;pointer-events:none}',
    '.nvd-cop{position:absolute;top:-12px;border-radius:50%;background:#fff;will-change:transform;animation:nvd-cae linear infinite}',
    '@keyframes nvd-cae{from{transform:translate3d(0,-2vh,0)}to{transform:translate3d(var(--dx,0px),104vh,0)}}',
    '.nvd-card{position:relative;width:100%;max-width:440px;max-height:calc(100vh - 24px);max-height:calc(100dvh - 24px);overflow-y:auto;',
    'border-radius:22px;background:#fffaf0;box-shadow:0 30px 80px rgba(0,0,0,.55),0 0 0 1px rgba(255,214,102,.45),0 0 40px rgba(255,214,102,.18);',
    'transform:translateY(18px) scale(.92);transition:transform .55s cubic-bezier(.2,1.35,.4,1);overscroll-behavior:contain}',
    '.nvd-ov.on .nvd-card{transform:none}.nvd-ov.fuera .nvd-card{transform:scale(.96)}',
    '.nvd-cielo{position:relative;overflow:hidden;padding:30px 16px 0;text-align:center;border-radius:22px 22px 0 0;',
    'background:linear-gradient(180deg,#0a1a36 0%,#10305a 58%,#16446e 100%)}',
    '.nvd-luces{position:absolute;left:0;top:0;width:100%;height:auto;display:block}',
    '.nvd-foco{animation:nvd-brilla 1.6s ease-in-out infinite}',
    '@keyframes nvd-brilla{0%,100%{opacity:1}50%{opacity:.28}}',
    '.nvd-est{position:absolute;width:2px;height:2px;border-radius:50%;background:#fff;animation:nvd-titila 2.4s ease-in-out infinite}',
    '@keyframes nvd-titila{0%,100%{opacity:.25}50%{opacity:1}}',
    '.nvd-cop2{position:absolute;top:-8px;border-radius:50%;background:#fff;animation:nvd-cae2 linear infinite}',
    '@keyframes nvd-cae2{from{transform:translate3d(0,0,0)}to{transform:translate3d(var(--dx,0px),300px,0)}}',
    '.nvd-arbol{position:relative;display:block;margin:6px auto 0;width:126px;height:auto;filter:drop-shadow(0 0 14px rgba(255,214,102,.28))}',
    '.nvd-estrella{transform-box:fill-box;transform-origin:center;animation:nvd-late 2.2s ease-in-out infinite}',
    '@keyframes nvd-late{0%,100%{transform:scale(1)}50%{transform:scale(1.18)}}',
    '.nvd-bola{animation:nvd-titila 1.8s ease-in-out infinite}',
    '.nvd-tit{position:relative;margin:6px 0 0;font:italic 700 42px/1.1 Georgia,"Times New Roman",serif;letter-spacing:.5px;',
    'background:linear-gradient(90deg,#f5c851 0%,#fff4c7 25%,#f5c851 50%,#fff4c7 75%,#f5c851 100%);background-size:200% auto;',
    '-webkit-background-clip:text;background-clip:text;color:transparent;-webkit-text-fill-color:transparent;',
    'filter:drop-shadow(0 2px 8px rgba(0,0,0,.45));animation:nvd-oro 5s linear infinite}',
    '@keyframes nvd-oro{to{background-position:-200% center}}',
    '.nvd-sub{position:relative;margin:6px 0 0;color:#f3e6c4;font-size:12px;font-weight:600;letter-spacing:.2em;text-transform:uppercase}',
    '.nvd-via{position:relative;height:30px;margin:30px -16px 0;background:#cfd3d8;border-top:3px solid #e31e24;border-bottom:3px solid #e31e24}',
    '.nvd-via:before{content:"";position:absolute;left:0;right:0;top:50%;height:2px;margin-top:-1px;',
    'background:repeating-linear-gradient(90deg,#fff 0 16px,transparent 16px 30px);animation:nvd-raya 1.2s linear infinite}',
    '@keyframes nvd-raya{to{background-position:-30px 0}}',
    '.nvd-bus{position:absolute;bottom:9px;left:-96px;width:86px;height:auto;animation:nvd-anda 11s linear infinite}',
    '@keyframes nvd-anda{from{transform:translateX(0)}to{transform:translateX(calc(440px + 200px))}}',
    '.nvd-rueda{transform-box:fill-box;transform-origin:center;animation:nvd-gira .7s linear infinite}',
    '@keyframes nvd-gira{to{transform:rotate(360deg)}}',
    '.nvd-x{position:absolute;top:8px;right:8px;z-index:3;width:34px;height:34px;border:0;border-radius:50%;cursor:pointer;',
    'background:rgba(255,255,255,.16);color:#fff;font-size:22px;line-height:34px;padding:0}',
    '.nvd-x:hover,.nvd-x:focus-visible{background:rgba(255,255,255,.3);outline:none}',
    '.nvd-carta{padding:18px 24px 22px;color:#3a2e2a;font-size:15px;line-height:1.55;text-align:left}',
    '.nvd-hola{margin:0 0 8px;font:italic 700 19px/1.3 Georgia,"Times New Roman",serif;color:#a4161a}',
    '.nvd-carta p{margin:0 0 10px}',
    '.nvd-firma{display:flex;align-items:center;justify-content:space-between;gap:12px;margin:14px 0 16px;padding-top:12px;border-top:1px dashed #e7d7b4}',
    '.nvd-firma span{font:italic 16px/1.3 Georgia,"Times New Roman",serif;color:#6b5a4e}',
    '.nvd-firma img{width:130px;height:auto;display:block}',
    '.nvd-btn{display:block;width:100%;border:0;border-radius:999px;padding:14px 18px;cursor:pointer;color:#fff;font-size:17px;font-weight:700;',
    'background:linear-gradient(180deg,#e63946,#a4161a);box-shadow:inset 0 0 0 2px rgba(255,214,102,.65),0 8px 20px rgba(164,22,26,.35);',
    'transition:transform .15s ease,box-shadow .15s ease}',
    '.nvd-btn:hover{transform:translateY(-1px);box-shadow:inset 0 0 0 2px rgba(255,214,102,.9),0 12px 26px rgba(164,22,26,.42)}',
    '.nvd-btn:focus-visible{outline:3px solid #f5c851;outline-offset:3px}',
    '.nvd-chispa{position:fixed;width:8px;height:8px;border-radius:2px;pointer-events:none;z-index:2147483001;',
    'transition:transform .9s cubic-bezier(.15,.7,.3,1),opacity .9s ease}',
    '@media (max-width:380px){.nvd-tit{font-size:36px}.nvd-carta{padding:16px 18px 18px;font-size:14.5px}.nvd-firma img{width:110px}}',
    '@media (max-height:820px){.nvd-carta{padding-top:14px;padding-bottom:16px}.nvd-firma{margin:10px 0 12px}.nvd-firma img{width:112px}.nvd-via{margin-top:28px}}',
    '@media (max-height:700px){.nvd-cielo{padding-top:26px}.nvd-arbol{width:66px;margin-top:2px}.nvd-tit{font-size:32px;margin-top:2px}.nvd-sub{margin-top:4px}',
    '.nvd-via{margin-top:26px}.nvd-carta{padding:14px 18px 16px;font-size:14px;line-height:1.45}.nvd-hola{font-size:17px;margin-bottom:6px}.nvd-carta p{margin-bottom:8px}',
    '.nvd-firma{margin:8px 0 12px;padding-top:8px}.nvd-firma img{width:96px}.nvd-btn{padding:12px 16px;font-size:16px}}',
    '@media (prefers-reduced-motion:reduce){.nvd-ov *{animation:none!important}.nvd-bus{left:auto;right:18px}.nvd-card{transition:none}}',
  ].join('');

  // Guirnalda de luces de colores colgando de un cable, arriba del cielo
  function luces() {
    var w = 440, cols = ['#ff4d4d', '#ffd166', '#7ae582', '#4cc9f0', '#ff8fd8'];
    var cable = 'M0 7', focos = '', n = 0;
    for (var k = 0; k < 4; k++) {
      var x0 = k * 110, cx = x0 + 55, x1 = x0 + 110;
      cable += ' Q' + cx + ' 30 ' + x1 + ' 7';
      [0.2, 0.5, 0.8].forEach(function (t) {
        var x = (1 - t) * (1 - t) * x0 + 2 * (1 - t) * t * cx + t * t * x1;
        var y = (1 - t) * (1 - t) * 7 + 2 * (1 - t) * t * 30 + t * t * 7;
        var c = cols[n % cols.length];
        focos += '<g class="nvd-foco" style="animation-delay:' + (-(n % 3) * 0.55).toFixed(2) + 's">'
          + '<circle cx="' + x.toFixed(1) + '" cy="' + (y + 9).toFixed(1) + '" r="10" fill="' + c + '" opacity=".22"/>'
          + '<ellipse cx="' + x.toFixed(1) + '" cy="' + (y + 9).toFixed(1) + '" rx="4.2" ry="6" fill="' + c + '"/></g>'
          + '<rect x="' + (x - 2.4).toFixed(1) + '" y="' + (y - 0.5).toFixed(1) + '" width="4.8" height="4" rx="1" fill="#2c3440"/>';
        n++;
      });
    }
    return '<svg class="nvd-luces" viewBox="0 0 ' + w + ' 44" aria-hidden="true" focusable="false">'
      + '<path d="' + cable + '" fill="none" stroke="#c9a227" stroke-width="1.4" opacity=".75"/>' + focos + '</svg>';
  }

  function arbol() {
    var bolas = [[52, 50, '#ff4d4d'], [70, 46, '#ffd166'], [44, 74, '#4cc9f0'], [62, 70, '#ff4d4d'], [80, 77, '#ffd166'],
      [36, 101, '#ffd166'], [55, 96, '#ff8fd8'], [74, 100, '#4cc9f0'], [90, 104, '#ff4d4d'], [60, 33, '#fff']];
    var b = bolas.map(function (p, i) {
      return '<circle class="nvd-bola" style="animation-delay:' + (-i * 0.37).toFixed(2) + 's" cx="' + p[0] + '" cy="' + p[1] + '" r="3.3" fill="' + p[2] + '"/>';
    }).join('');
    return '<svg class="nvd-arbol" viewBox="0 0 120 132" aria-hidden="true" focusable="false">'
      + '<rect x="53" y="110" width="14" height="13" rx="2" fill="#7a4a2a"/>'
      + '<path d="M60 22 L35 58 Q60 65 85 58 Z" fill="#2e9e5b"/>'
      + '<path d="M60 38 L26 84 Q60 92 94 84 Z" fill="#23864c"/>'
      + '<path d="M60 58 L16 112 Q60 121 104 112 Z" fill="#1b6e3e"/>'
      + '<path d="M45 52 Q60 60 76 49" fill="none" stroke="#ffd166" stroke-width="1.6" stroke-dasharray="3 3"/>'
      + '<path d="M36 79 Q60 89 86 75" fill="none" stroke="#ffd166" stroke-width="1.6" stroke-dasharray="3 3"/>'
      + '<path d="M28 106 Q60 117 96 101" fill="none" stroke="#ffd166" stroke-width="1.6" stroke-dasharray="3 3"/>'
      + b
      + '<rect x="14" y="113" width="20" height="15" rx="2" fill="#e63946"/><rect x="22" y="113" width="4" height="15" fill="#ffd166"/>'
      + '<rect x="86" y="116" width="18" height="12" rx="2" fill="#4cc9f0"/><rect x="93" y="116" width="4" height="12" fill="#fff"/>'
      + '<g class="nvd-estrella"><path d="M60 3 L64.2 13.2 L75 13.6 L66.6 20.4 L69.6 31 L60 25 L50.4 31 L53.4 20.4 L45 13.6 L55.8 13.2 Z" fill="#ffd166" stroke="#fff3c4" stroke-width="1"/></g>'
      + '</svg>';
  }

  // El bus de la empresa (blanco y rojo, como el logo) con su gorro de Navidad
  function bus() {
    var rueda = function (cx) {
      return '<g class="nvd-rueda"><circle cx="' + cx + '" cy="36" r="6.5" fill="#1f2328"/><circle cx="' + cx + '" cy="36" r="2.6" fill="#aeb4bb"/>'
        + '<path d="M' + (cx - 5) + ' 36 H' + (cx + 5) + ' M' + cx + ' 31 V41" stroke="#6b7178" stroke-width="1.2"/></g>';
    };
    return '<svg class="nvd-bus" viewBox="0 0 86 44" aria-hidden="true" focusable="false">'
      + '<rect x="2" y="10" width="80" height="26" rx="5" fill="#ffffff" stroke="#9aa1a8" stroke-width="1"/>'
      + '<rect x="2" y="27" width="80" height="5" fill="#e31e24"/>'
      + '<rect x="7" y="14" width="10" height="9" rx="1.5" fill="#2b4a6f"/><rect x="20" y="14" width="10" height="9" rx="1.5" fill="#2b4a6f"/>'
      + '<rect x="33" y="14" width="10" height="9" rx="1.5" fill="#2b4a6f"/><rect x="46" y="14" width="10" height="9" rx="1.5" fill="#2b4a6f"/>'
      + '<rect x="60" y="14" width="8" height="18" rx="1.5" fill="#3d5f86"/>'
      + '<path d="M71 14 H80 Q82 14 82 17 V24 H71 Z" fill="#2b4a6f"/>'
      + '<circle cx="80" cy="30" r="2" fill="#ffe08a"/>'
      + rueda(18) + rueda(64)
      + '<path d="M66 10 Q71 -1 81 4 L78 10 Z" fill="#e31e24"/><rect x="64" y="8.5" width="16" height="3.2" rx="1.6" fill="#fff"/>'
      + '<circle cx="82" cy="4.5" r="2.6" fill="#fff"/>'
      + '</svg>';
  }

  function nieve(cont, n, alto) {
    for (var i = 0; i < n; i++) {
      var c = document.createElement('span');
      var s = al(2, alto ? 4.5 : 6.5);
      c.className = alto ? 'nvd-cop2' : 'nvd-cop';
      c.style.left = al(0, 100).toFixed(1) + '%';
      c.style.width = c.style.height = s.toFixed(1) + 'px';
      c.style.opacity = al(0.45, 0.95).toFixed(2);
      c.style.setProperty('--dx', al(-40, 40).toFixed(0) + 'px');
      var d = alto ? al(5, 10) : al(7, 15);
      c.style.animationDuration = d.toFixed(1) + 's';
      c.style.animationDelay = (-al(0, d)).toFixed(1) + 's';
      if (s > 4.5) c.style.filter = 'blur(.6px)';
      cont.appendChild(c);
    }
  }
  function estrellas(cont, n) {
    for (var i = 0; i < n; i++) {
      var e = document.createElement('span');
      e.className = 'nvd-est';
      e.style.left = al(3, 97).toFixed(1) + '%';
      e.style.top = al(22, 150).toFixed(0) + 'px';
      e.style.animationDelay = (-al(0, 2.4)).toFixed(1) + 's';
      cont.appendChild(e);
    }
  }

  // Una campanita corta al tocar el botón (es un toque, así que el navegador sí la deja sonar)
  function campanas() {
    try {
      var AC = window.AudioContext || window.webkitAudioContext; if (!AC) return;
      var ac = new AC(), t0 = ac.currentTime + 0.02;
      var notas = [[659.3, 0], [659.3, 0.16], [659.3, 0.32], [659.3, 0.62], [659.3, 0.78], [659.3, 0.94],
        [659.3, 1.24], [784, 1.4], [523.3, 1.56], [587.3, 1.72], [659.3, 1.88]];
      notas.forEach(function (nt) {
        [1, 2.01].forEach(function (arm, j) {
          var o = ac.createOscillator(), g = ac.createGain();
          o.type = 'sine'; o.frequency.value = nt[0] * arm;
          var t = t0 + nt[1], v = j ? 0.018 : 0.06;
          g.gain.setValueAtTime(0.0001, t); g.gain.exponentialRampToValueAtTime(v, t + 0.012);
          g.gain.exponentialRampToValueAtTime(0.0001, t + 0.55);
          o.connect(g); g.connect(ac.destination); o.start(t); o.stop(t + 0.6);
        });
      });
      setTimeout(function () { try { ac.close(); } catch (e) { /* nada */ } }, 3200);
    } catch (e) { /* sin sonido */ }
  }

  function chispas(desde) {
    if (quieto()) return;
    var r = desde.getBoundingClientRect(), cx = r.left + r.width / 2, cy = r.top + r.height / 2;
    var cols = ['#ffd166', '#e63946', '#2e9e5b', '#ffffff', '#4cc9f0'];
    for (var i = 0; i < 30; i++) {
      var p = document.createElement('span');
      p.className = 'nvd-chispa';
      p.style.left = cx + 'px'; p.style.top = cy + 'px';
      p.style.background = cols[i % cols.length];
      document.body.appendChild(p);
      (function (p) {
        var a = al(0, Math.PI * 2), d = al(60, 190);
        requestAnimationFrame(function () {
          requestAnimationFrame(function () {
            p.style.transform = 'translate(' + (Math.cos(a) * d).toFixed(0) + 'px,' + (Math.sin(a) * d - 40).toFixed(0) + 'px) rotate(' + al(-200, 200).toFixed(0) + 'deg)';
            p.style.opacity = '0';
          });
        });
        setTimeout(function () { p.remove(); }, 1000);
      })(p);
    }
  }

  var abierto = false;

  function mostrar(o) {
    if (abierto) return;
    abierto = true;
    if (!document.getElementById('nvd-css')) {
      var st = document.createElement('style'); st.id = 'nvd-css'; st.textContent = CSS;
      document.head.appendChild(st);
    }
    var p1 = o.afiliado
      ? 'Gracias por confiar en nosotros y por ser parte de esta familia. Este año tus vehículos llevaron a miles de personas a su destino: así conectamos propósitos.'
      : 'Este año, en las rutas, en los puestos de despacho, en el taller, en la portería y en las oficinas, tu trabajo hizo que miles de personas llegaran cada día a su destino. Gracias por tu esfuerzo, tu paciencia y tu compromiso: así conectamos propósitos.';
    var ov = document.createElement('div');
    ov.className = 'nvd-ov';
    ov.setAttribute('role', 'dialog'); ov.setAttribute('aria-modal', 'true');
    ov.setAttribute('aria-labelledby', 'nvd-tit'); ov.setAttribute('aria-describedby', 'nvd-txt');
    ov.innerHTML = '<div class="nvd-nieve" aria-hidden="true"></div>'
      + '<div class="nvd-card">'
      + '<div class="nvd-cielo">' + luces()
      + '<div class="nvd-nieve" aria-hidden="true" data-nvd-cielo></div>'
      + '<button type="button" class="nvd-x" aria-label="Cerrar el saludo" title="Cerrar">×</button>'
      + arbol()
      + '<h2 class="nvd-tit" id="nvd-tit">¡Feliz Navidad!</h2>'
      + '<p class="nvd-sub">y un próspero Año Nuevo 2027</p>'
      + '<div class="nvd-via" aria-hidden="true">' + bus() + '</div>'
      + '</div>'
      + '<div class="nvd-carta" id="nvd-txt">'
      + '<p class="nvd-hola">Querida familia APL:</p>'
      + '<p>' + p1 + '</p>'
      + '<p>Que esta Navidad llegue a tu casa con paz, salud y alegría, y que el 2027 nos encuentre unidos, cuidándonos en cada viaje y con muchos logros por celebrar.</p>'
      + '<div class="nvd-firma"><span>Con cariño,</span><img src="icons/logo.png" alt="Autobuses El Poblado Laureles S.A."></div>'
      + '<button type="button" class="nvd-btn">🎄 ¡Feliz Navidad!</button>'
      + '</div></div>';
    if (!quieto()) {
      nieve(ov.firstChild, window.innerWidth < 600 ? 26 : 44, false);
      var cielo = ov.querySelector('[data-nvd-cielo]');
      estrellas(cielo, 12);
      nieve(cielo, 16, true);
    }
    var antes = document.activeElement;
    document.body.appendChild(ov);
    var btn = ov.querySelector('.nvd-btn');
    requestAnimationFrame(function () { requestAnimationFrame(function () { ov.classList.add('on'); }); });
    setTimeout(function () { try { btn.focus({ preventScroll: true }); } catch (e) { /* nada */ } }, 60);

    var cerrado = false;
    function cerrar(fiesta) {
      if (cerrado) return; cerrado = true;
      marcar(o.k);
      window.removeEventListener('keydown', tecla, true);
      if (fiesta) { campanas(); chispas(btn); }
      setTimeout(function () {
        ov.classList.add('fuera');
        setTimeout(function () {
          ov.remove(); abierto = false;
          try { if (antes && antes.focus && document.contains(antes)) antes.focus({ preventScroll: true }); } catch (e) { /* nada */ }
        }, 380);
      }, fiesta ? 650 : 0);
    }
    function tecla(e) {
      if (e.key === 'Escape') { e.preventDefault(); e.stopImmediatePropagation(); cerrar(false); return; }
      if (e.key === 'Tab') {   // el foco no se va a la app de atrás mientras el saludo está encima
        var x = ov.querySelector('.nvd-x');
        if (e.shiftKey && document.activeElement === x) { e.preventDefault(); btn.focus(); }
        else if (!e.shiftKey && document.activeElement === btn) { e.preventDefault(); x.focus(); }
        else if (!ov.contains(document.activeElement)) { e.preventDefault(); btn.focus(); }
      }
    }
    window.addEventListener('keydown', tecla, true);
    btn.addEventListener('click', function () { cerrar(true); });
    ov.querySelector('.nvd-x').addEventListener('click', function () { cerrar(false); });
  }

  // o.clave: quién es (id de la cuenta o la cédula); o.afiliado: el dueño del vehículo lleva otro primer párrafo
  window.aplNavidad = function (o) {
    try {
      o = o || {};
      var f = forzado();
      if (!f && !enFechas()) return;
      var k = CLAVE + huella(o.clave);
      if (!f && visto(k)) return;
      var ir = function () { setTimeout(function () { try { mostrar({ k: k, afiliado: !!o.afiliado }); } catch (e) { /* nunca tumba la página */ } }, 450); };
      if (document.body) ir(); else document.addEventListener('DOMContentLoaded', ir);
    } catch (e) { /* nunca tumba la página */ }
  };
})();
