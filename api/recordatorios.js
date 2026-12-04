// POST /api/recordatorios — lo llama la tarea programada de Supabase cada 5 minutos.
// Pide a la base los recordatorios que toca mandar ahora y los envía por WhatsApp.
import { entorno, enviarRecordatorio, faltantes, json, normalizarTelefono, rpc } from '../servidor/whatsapp.js';

async function atender(request) {
  const cfg = entorno();
  if (!cfg.cronSecret || request.headers.get('authorization') !== `Bearer ${cfg.cronSecret}`) return json({ error: 'No autorizado' }, 401);

  // Si falta configuración no se toca nada: los recordatorios quedan pendientes para la próxima vuelta.
  const faltan = faltantes(cfg, ['supabaseUrl', 'supabaseClave', 'token', 'numeroId']);
  if (faltan.length) return json({ error: `Faltan variables de entorno: ${faltan.join(', ')}` }, 503);

  const pendientes = await rpc(cfg, 'tomar_avisos_pendientes');
  const resultado = { enviados: 0, errores: 0, detalle: [] };

  for (const a of pendientes ?? []) {
    try {
      const telefono = normalizarTelefono(a.whatsapp);
      if (!telefono) throw new Error(`El WhatsApp "${a.whatsapp}" no tiene un formato válido`);
      const wamid = await enviarRecordatorio(cfg, { telefono, nombre: a.nombre, fecha: a.fecha, hora: a.hora, turnoId: a.turno_id });
      await rpc(cfg, 'registrar_aviso', { p_aviso: a.aviso_id, p_ok: true, p_wamid: wamid });
      resultado.enviados++;
    } catch (e) {
      const motivo = e instanceof Error ? e.message : String(e);
      resultado.errores++;
      resultado.detalle.push({ turno: a.turno_id, tipo: a.tipo, motivo });
      await rpc(cfg, 'registrar_aviso', { p_aviso: a.aviso_id, p_ok: false, p_detalle: motivo }).catch(() => {});
    }
  }
  return json(resultado);
}

const conErrores = (fn) => async (request) => {
  try {
    return await fn(request);
  } catch (e) {
    return json({ error: e instanceof Error ? e.message : String(e) }, 500);
  }
};

export const POST = conErrores(atender);
export const GET = conErrores(atender);
