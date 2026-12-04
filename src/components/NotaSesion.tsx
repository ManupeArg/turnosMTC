import { useEffect, useState } from 'react';

/** Cuadro de texto para las notas de una sesión, con su botón de guardar. */
export function NotaSesion({ id, valor, onGuardar }: { id: string; valor: string | null | undefined; onGuardar: (notas: string | null) => Promise<unknown> | void }) {
  const [texto, setTexto] = useState(valor ?? '');
  const [guardando, setGuardando] = useState(false);
  useEffect(() => setTexto(valor ?? ''), [valor]);
  const cambio = texto.trim() !== (valor ?? '').trim();

  const guardar = async () => {
    setGuardando(true);
    await onGuardar(texto.trim() || null);
    setGuardando(false);
  };

  return (
    <div className="campo nota-sesion">
      <label className="etiqueta" htmlFor={id}>Notas de la sesión</label>
      <textarea id={id} rows={3} maxLength={4000} value={texto} placeholder="Qué se trabajó, cómo respondió, indicaciones…" onChange={(e) => setTexto(e.target.value)} />
      <div className="chips">
        <button type="button" className="btn btn-borde" disabled={!cambio || guardando} onClick={guardar}>{guardando ? 'Guardando…' : cambio ? 'Guardar nota' : 'Nota guardada'}</button>
      </div>
    </div>
  );
}
