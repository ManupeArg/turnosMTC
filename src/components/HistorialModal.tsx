// Historial de un paciente: cuántas sesiones tuvo, en qué fechas, y las notas de cada una.
import { useEffect, useState } from 'react';
import * as api from '../lib/datos';
import { fechaConAnio, horaLinda, yaPaso } from '../lib/fechas';
import { ESTADOS, type Paciente, type Turno } from '../types';
import { Modal } from './Modal';
import { NotaSesion } from './NotaSesion';

interface Props {
  paciente: Paciente;
  /** Se llama después de guardar una nota, para que la agenda también la tenga. */
  onCambio: () => void;
  onAgendar: () => void;
  onCerrar: () => void;
}

export function HistorialModal({ paciente, onCambio, onAgendar, onCerrar }: Props) {
  const [turnos, setTurnos] = useState<Turno[] | null>(null);
  const [error, setError] = useState('');

  const cargar = async () => {
    try {
      setTurnos(await api.historialPaciente(paciente.id));
      setError('');
    } catch (e) {
      setError(e instanceof Error ? e.message : 'No se pudo cargar el historial.');
      setTurnos([]);
    }
  };
  useEffect(() => { cargar(); }, [paciente.id]); // eslint-disable-line react-hooks/exhaustive-deps

  const guardarNota = async (id: string, notas: string | null) => {
    try {
      await api.actualizarTurno(id, { notas });
      await cargar();
      onCambio();
    } catch (e) {
      setError(e instanceof Error ? e.message : 'No se pudo guardar la nota.');
    }
  };

  const lista = turnos ?? [];
  // Una sesión cuenta como realizada si el turno ya pasó y el paciente no avisó que no venía.
  const realizadas = lista.filter((t) => t.estado !== 'no_viene' && yaPaso(t.fecha, t.hora));
  const proximos = lista.filter((t) => t.estado !== 'no_viene' && !yaPaso(t.fecha, t.hora)).reverse();
  const canceladas = lista.filter((t) => t.estado === 'no_viene');
  const primera = realizadas[realizadas.length - 1];
  const plural = (n: number, uno: string, varios: string) => (n === 1 ? `1 ${uno}` : `${n} ${varios}`);

  return (
    <Modal titulo={`Historial de ${paciente.nombre} ${paciente.apellido}`} subtitulo={paciente.whatsapp} onCerrar={onCerrar}>
      {turnos === null ? (
        <p className="suave">Cargando historial…</p>
      ) : (
        <>
          <div className="resumen resumen-historial">
            <div className="resumen-item resumen-neutro"><span className="resumen-numero">{realizadas.length}</span><span>{realizadas.length === 1 ? 'sesión realizada' : 'sesiones realizadas'}</span></div>
            <div className="resumen-item resumen-neutro"><span className="resumen-numero">{proximos.length}</span><span>{proximos.length === 1 ? 'turno próximo' : 'turnos próximos'}</span></div>
            <div className="resumen-item resumen-neutro"><span className="resumen-numero">{canceladas.length}</span><span>{canceladas.length === 1 ? 'cancelación' : 'cancelaciones'}</span></div>
          </div>
          {primera && <p className="suave chico">Primera sesión: {fechaConAnio(primera.fecha)}.</p>}
          {error && <p className="error" role="alert">{error}</p>}

          {proximos.length > 0 && (
            <section className="historial-seccion">
              <h3>Próximos turnos</h3>
              {proximos.map((t) => (
                <div key={t.id} className="historial-fila">
                  <strong>{fechaConAnio(t.fecha)} · {horaLinda(t.hora)}</strong>
                  <span className={`pastilla ${ESTADOS[t.estado].clase}`}>{ESTADOS[t.estado].marca} {ESTADOS[t.estado].nombre}</span>
                </div>
              ))}
            </section>
          )}

          <section className="historial-seccion">
            <h3>Sesiones realizadas ({realizadas.length})</h3>
            {realizadas.length === 0 && <p className="suave">Todavía no tuvo sesiones.</p>}
            {realizadas.map((t, i) => (
              <div key={t.id} className="historial-sesion">
                <div className="historial-fila">
                  <strong>Sesión {realizadas.length - i} · {fechaConAnio(t.fecha)} · {horaLinda(t.hora)}</strong>
                  <span className="suave chico">{t.duracion} min{t.primera_vez ? ' · primera vez' : ''}</span>
                </div>
                <NotaSesion id={`nota-${t.id}`} valor={t.notas} onGuardar={(n) => guardarNota(t.id, n)} />
              </div>
            ))}
          </section>

          {canceladas.length > 0 && (
            <section className="historial-seccion">
              <h3>Avisó que no venía ({plural(canceladas.length, 'vez', 'veces')})</h3>
              {canceladas.map((t) => (
                <div key={t.id} className="historial-fila">
                  <span>{fechaConAnio(t.fecha)} · {horaLinda(t.hora)}</span>
                </div>
              ))}
            </section>
          )}
        </>
      )}
      <div className="modal-pie">
        <button type="button" className="btn btn-borde" onClick={onCerrar}>Cerrar</button>
        <button type="button" className="btn btn-primario" onClick={onAgendar}>Agendar turno</button>
      </div>
    </Modal>
  );
}
