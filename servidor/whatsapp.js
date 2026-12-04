// Código del servidor (funciones de Vercel) para WhatsApp Cloud API de Meta.
// No se incluye en la página: usa claves que nunca deben llegar al navegador.
import { createHmac, timingSafeEqual } from 'node:crypto';

// Mantener igual que MARCA en src/config.ts.
export const CONSULTORIO = 'Centro Quiropráctico Santiago';
export const DIRECCION = 'Catamarca 312, Sgo. del Estero';
/** WhatsApp donde Dante atiende consultas (no es el número que envía los recordatorios). Igual que MARCA.whatsapp. */
export const CONTACTO = '5493855181934';
export const LINK_CONTACTO = `https://wa.me/${CONTACTO}`;

const DIAS = ['domingo', 'lunes', 'martes', 'miércoles', 'jueves', 'viernes', 'sábado'];

export function entorno() {
  const e = process.env;
  return {
    supabaseUrl: e.SUPABASE_URL || e.VITE_SUPABASE_URL || '',
    supabaseClave: e.SUPABASE_SERVICE_ROLE_KEY || '',
    token: e.WHATSAPP_TOKEN || '',
    numeroId: e.WHATSAPP_PHONE_NUMBER_ID || '',
    appSecret: e.WHATSAPP_APP_SECRET || '',
    verifyToken: e.WHATSAPP_VERIFY_TOKEN || '',
    plantilla: e.WHATSAPP_PLANTILLA || 'recordatorio_turno',
    idioma: e.WHATSAPP_IDIOMA || 'es_AR',
    version: e.WHATSAPP_API_VERSION || 'v25.0',
    cronSecret: e.CRON_SECRET || '',
  };
}

/** Nombres de las variables de entorno que faltan para poder enviar. */
export function faltantes(cfg, claves) {
  const nombres = {
    supabaseUrl: 'SUPABASE_URL', supabaseClave: 'SUPABASE_SERVICE_ROLE_KEY', token: 'WHATSAPP_TOKEN',
    numeroId: 'WHATSAPP_PHONE_NUMBER_ID', appSecret: 'WHATSAPP_APP_SECRET', verifyToken: 'WHATSAPP_VERIFY_TOKEN', cronSecret: 'CRON_SECRET',
  };
  return claves.filter((c) => !cfg[c]).map((c) => nombres[c]);
}

export const json = (cuerpo, status = 200) => new Response(JSON.stringify(cuerpo), { status, headers: { 'Content-Type': 'application/json' } });

/**
 * Pasa un teléfono argentino escrito de cualquier forma al formato que pide WhatsApp: 549 + área + número.
 * "385 555-0101", "+54 9 385 555-0101", "0385 15 555-0101" -> "5493855550101".
 * Los números de otros países (con su código) se dejan como están. Devuelve null si no se puede interpretar.
 */
export function normalizarTelefono(crudo) {
  let d = String(crudo ?? '').replace(/\D/g, '');
  if (d.startsWith('00')) d = d.slice(2);
  let nacional;
  if (d.startsWith('54')) {
    nacional = d.slice(2);
    if (nacional.startsWith('9')) nacional = nacional.slice(1);
  } else {
    nacional = d;
  }
  if (nacional.startsWith('0')) nacional = nacional.slice(1);
  // Formato local con "15" después del código de área (2 a 4 dígitos): se quita.
  if (nacional.length === 12) {
    for (const i of [2, 3, 4]) {
      if (nacional.slice(i, i + 2) === '15') { nacional = nacional.slice(0, i) + nacional.slice(i + 2); break; }
    }
  }
  if (nacional.length === 10) return '549' + nacional;
  if (!d.startsWith('54') && d.length >= 11 && d.length <= 15) return d; // otro país
  return null;
}

/** "2026-11-20" -> "viernes 20/11" */
export function textoFecha(iso) {
  const [a, m, d] = iso.split('-').map(Number);
  return `${DIAS[new Date(Date.UTC(a, m - 1, d)).getUTCDay()]} ${d}/${String(m).padStart(2, '0')}`;
}

/** "09:30" -> "9:30" */
export const textoHora = (hora) => hora.replace(/^0/, '');

/** Llama a una función de la base con la clave del servidor. */
export async function rpc(cfg, funcion, argumentos = {}) {
  const r = await fetch(`${cfg.supabaseUrl}/rest/v1/rpc/${funcion}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', apikey: cfg.supabaseClave, Authorization: `Bearer ${cfg.supabaseClave}` },
    body: JSON.stringify(argumentos),
  });
  const texto = await r.text();
  if (!r.ok) throw new Error(`Supabase ${funcion}: ${r.status} ${texto.slice(0, 300)}`);
  return texto ? JSON.parse(texto) : null;
}

async function enviar(cfg, cuerpo) {
  const r = await fetch(`https://graph.facebook.com/${cfg.version}/${cfg.numeroId}/messages`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${cfg.token}` },
    body: JSON.stringify({ messaging_product: 'whatsapp', ...cuerpo }),
  });
  const datos = await r.json().catch(() => ({}));
  if (!r.ok) {
    const e = datos.error ?? {};
    throw new Error(`WhatsApp ${r.status}: ${e.message ?? 'error'}${e.code ? ` (código ${e.code})` : ''}${e.error_data?.details ? ` · ${e.error_data.details}` : ''}`);
  }
  return datos.messages?.[0]?.id ?? null;
}

/**
 * Envía la plantilla de recordatorio. La plantilla tiene 3 variables en el cuerpo (nombre, día, hora)
 * y 2 botones de respuesta rápida; cada botón lleva el id del turno para saber cuál se respondió.
 */
export function enviarRecordatorio(cfg, { telefono, nombre, fecha, hora, turnoId }) {
  return enviar(cfg, {
    to: telefono,
    type: 'template',
    template: {
      name: cfg.plantilla,
      language: { code: cfg.idioma },
      components: [
        { type: 'body', parameters: [{ type: 'text', text: nombre }, { type: 'text', text: textoFecha(fecha) }, { type: 'text', text: textoHora(hora) }] },
        { type: 'button', sub_type: 'quick_reply', index: '0', parameters: [{ type: 'payload', payload: `CONFIRMAR:${turnoId}` }] },
        { type: 'button', sub_type: 'quick_reply', index: '1', parameters: [{ type: 'payload', payload: `CANCELAR:${turnoId}` }] },
      ],
    },
  });
}

/** Mensaje de texto común. Solo se puede dentro de las 24 hs posteriores a un mensaje del paciente. */
export const enviarTexto = (cfg, telefono, texto) => enviar(cfg, { to: telefono, type: 'text', text: { body: texto } });

/** Comprueba que el aviso venga realmente de Meta (cabecera X-Hub-Signature-256). */
export function firmaValida(cuerpoCrudo, cabecera, appSecret) {
  if (!cabecera || !appSecret) return false;
  const esperada = 'sha256=' + createHmac('sha256', appSecret).update(cuerpoCrudo, 'utf8').digest('hex');
  const a = Buffer.from(esperada), b = Buffer.from(cabecera);
  return a.length === b.length && timingSafeEqual(a, b);
}
