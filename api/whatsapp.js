// /api/whatsapp — webhook de WhatsApp Cloud API.
//   GET:  verificación que hace Meta al configurar el webhook.
//   POST: mensajes entrantes. Cuando el paciente toca "Sí, confirmo" o "No puedo ir" se actualiza el turno.
import { DIRECCION, LINK_CONTACTO, entorno, enviarTexto, faltantes, firmaValida, json, rpc } from '../servidor/whatsapp.js';

export function GET(request) {
  const cfg = entorno();
  const q = new URL(request.url).searchParams;
  if (cfg.verifyToken && q.get('hub.mode') === 'subscribe' && q.get('hub.verify_token') === cfg.verifyToken) {
    return new Response(q.get('hub.challenge') ?? '', { status: 200 });
  }
  return new Response('Token de verificación incorrecto', { status: 403 });
}

const RESPUESTAS = { CONFIRMAR: 'confirmar', CANCELAR: 'cancelar' };

/** Saca de un mensaje entrante el botón tocado: { accion, turnoId } o null si no es un botón de recordatorio. */
function botonDe(mensaje) {
  const payload = mensaje.type === 'button' ? mensaje.button?.payload
    : mensaje.type === 'interactive' ? mensaje.interactive?.button_reply?.id
    : null;
  const m = /^(CONFIRMAR|CANCELAR):([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$/i.exec(payload ?? '');
  return m ? { accion: RESPUESTAS[m[1].toUpperCase()], turnoId: m[2].toLowerCase() } : null;
}

export async function POST(request) {
  const cfg = entorno();
  const faltan = faltantes(cfg, ['supabaseUrl', 'supabaseClave', 'token', 'numeroId', 'appSecret']);
  if (faltan.length) return json({ error: `Faltan variables de entorno: ${faltan.join(', ')}` }, 503);

  const crudo = await request.text();
  if (!firmaValida(crudo, request.headers.get('x-hub-signature-256'), cfg.appSecret)) return json({ error: 'Firma inválida' }, 401);

  let datos;
  try { datos = JSON.parse(crudo); } catch { return json({ error: 'JSON inválido' }, 400); }

  const link = `${new URL(request.url).origin}/reservar`;
  const textos = {
    confirmado: `¡Gracias! Tu turno quedó confirmado. Te esperamos en ${DIRECCION}.\nPor cualquier consulta escribinos acá: ${LINK_CONTACTO}`,
    cancelado: `Listo, cancelamos tu turno. Cuando quieras reservar otro: ${link}\nPor cualquier consulta escribinos acá: ${LINK_CONTACTO}`,
    ocupado: `Ese horario ya lo tomó otro paciente. Podés reservar otro acá: ${link}`,
    ya_paso: `Ese turno ya pasó. Para reservar uno nuevo: ${link}`,
    no_encontrado: `Ese turno ya no está en la agenda. Para reservar uno nuevo: ${link}`,
  };

  let procesados = 0;
  let derivados = 0;
  for (const entrada of datos.entry ?? []) {
    for (const cambio of entrada.changes ?? []) {
      // Con varios números en la misma cuenta, solo se atienden los mensajes del número del consultorio.
      if (cambio.value?.metadata?.phone_number_id && cambio.value.metadata.phone_number_id !== cfg.numeroId) continue;
      for (const mensaje of cambio.value?.messages ?? []) {
        const boton = botonDe(mensaje);
        try {
          if (!boton) {
            // Texto libre, audios, etc.: este número no lo lee nadie, así que se deriva al WhatsApp del consultorio.
            // Como cada mensaje que sale se paga, se responde como mucho una vez por día a cada paciente.
            if (mensaje.from && (await rpc(cfg, 'puede_autoresponder', { p_telefono: mensaje.from }))) {
              await enviarTexto(cfg, mensaje.from, `Este número solo envía recordatorios de turnos y no recibe mensajes.\nPara consultas escribile al consultorio acá: ${LINK_CONTACTO}`);
              derivados++;
            }
            continue;
          }
          const resultado = await rpc(cfg, 'responder_turno', { p_turno: boton.turnoId, p_respuesta: boton.accion, p_telefono: mensaje.from });
          procesados++;
          if (textos[resultado]) await enviarTexto(cfg, mensaje.from, textos[resultado]);
        } catch (e) {
          console.error('No se pudo procesar la respuesta de WhatsApp', e);
        }
      }
    }
  }
  // Siempre 200: si se devuelve error, Meta reintenta el mismo aviso varias veces.
  return json({ ok: true, procesados, derivados });
}
