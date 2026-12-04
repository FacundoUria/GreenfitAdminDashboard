import { useEffect, useState } from 'react'
import { CheckCircle2, Clock, Plus, Trash2, Undo2, X } from 'lucide-react'
import { supabase } from '../lib/supabaseClient'
import { DIAS_SEMANA_COMPLETA, esHorarioSacado } from '../utils/horarios'
import {
  armarPedidoGuardarDisciplina,
  describirFranja,
  mensajeErrorGuardarDisciplina,
  resumenGuardarDisciplina,
  textoConfirmacionSacar,
  validarDisciplina,
} from '../utils/guardarDisciplina'

function formInicial(disciplina) {
  if (disciplina) {
    return {
      name: disciplina.name ?? '',
      description: disciplina.description ?? '',
      kind: disciplina.kind ?? 'credits',
      default_capacity: disciplina.default_capacity != null ? String(disciplina.default_capacity) : '',
      is_active: disciplina.is_active ?? true,
      show_in_agenda: disciplina.show_in_agenda ?? true,
    }
  }
  return { name: '', description: '', kind: 'credits', default_capacity: '', is_active: true, show_in_agenda: true }
}

// Una franja horaria = una fila de `classes` (la MISMA tabla que ya usa
// "Elegí tu ritmo" en la landing y la pantalla de Clases) -- `id: null`
// marca una franja nueva todavía no guardada. `sacar: true` marca una franja
// que ya existe y que Seba sacó con el tacho: no se borra nada hasta Guardar,
// y al guardar queda sin días (Tanda ES-0), con su historial entero.
function franjaVacia() {
  return { id: null, dias: [], horaInicio: '09:00', horaFin: '10:00' }
}

function DisciplinaModal({ disciplina, onClose, onSaved }) {
  const esEdicion = Boolean(disciplina)
  const [form, setForm] = useState(() => formInicial(disciplina))
  const [franjas, setFranjas] = useState([])
  const [cargandoFranjas, setCargandoFranjas] = useState(esEdicion)
  const [errorCarga, setErrorCarga] = useState(null)
  const [guardando, setGuardando] = useState(false)
  const [error, setError] = useState(null)
  // Lo que devolvió la función en modo "revisar": mientras esté, la ventana
  // pide confirmar antes de sacar horarios.
  const [revision, setRevision] = useState(null)
  // Qué pasó con cada crédito, cuando sacar un horario canceló reservas.
  const [resultado, setResultado] = useState(null)

  // Cualquier cambio después de "revisar" invalida la confirmación.
  const cambiar = (fn) => {
    setRevision(null)
    fn()
  }
  const updateField = (field, value) => cambiar(() => setForm((prev) => ({ ...prev, [field]: value })))

  // Las franjas de una disciplina existente salen de `classes` -- ya no
  // importa el `kind`: una disciplina "por vencimiento" (Aparatos) puede
  // tener horario real de gimnasio (ej. 07 a 13 y 16 a 22) igual que una
  // por créditos, simplemente no se usan para reservar cupo.
  useEffect(() => {
    if (!esEdicion) {
      // eslint-disable-next-line react-hooks/set-state-in-effect
      setCargandoFranjas(false)
      return
    }
    let activo = true
    supabase
      .from('classes')
      .select('id, days_of_week, start_time, end_time')
      .eq('discipline_id', disciplina.id)
      // Solo las semanales: una clase de una sola vez no es una franja de la
      // disciplina. Si se cargara acá, guardar la convertiría en semanal.
      .is('fecha_unica', null)
      .order('start_time')
      .then(({ data, error: fetchError }) => {
        if (!activo) return
        if (fetchError) {
          console.error('No se pudieron cargar los horarios de la disciplina:', fetchError.message)
          // Sin los horarios no se puede guardar: la función pide que cada
          // franja que existe venga para quedarse o para sacarse.
          setErrorCarga('No se pudieron cargar los horarios de esta disciplina. Cerrá la ventana y volvé a abrirla.')
          setCargandoFranjas(false)
          return
        }
        // Un horario ya sacado (sin días, como la "Kick") no se muestra: ya no
        // es parte de la disciplina, solo guarda su historial.
        const filas = (data ?? [])
          .filter((c) => !esHorarioSacado(c))
          .map((c) => ({
            id: c.id,
            dias: [...(c.days_of_week ?? [])].sort((a, b) => a - b),
            horaInicio: (c.start_time ?? '').slice(0, 5),
            horaFin: (c.end_time ?? '').slice(0, 5),
          }))
        setFranjas(filas)
        setCargandoFranjas(false)
      })
    return () => {
      activo = false
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps -- solo debe correr al abrir el modal, no en cada cambio de `disciplina` (es la misma referencia durante toda la vida del modal)
  }, [])

  const agregarFranja = () => cambiar(() => setFranjas((prev) => [...prev, franjaVacia()]))
  // El tacho no borra nada: una franja que ya existe queda marcada (se saca al
  // guardar, con confirmación); una nueva que todavía no se guardó, se quita.
  const sacarFranja = (indice) =>
    cambiar(() =>
      setFranjas((prev) =>
        prev.flatMap((f, i) => (i !== indice ? [f] : f.id ? [{ ...f, sacar: true }] : [])),
      ),
    )
  const deshacerSacar = (indice) =>
    cambiar(() => setFranjas((prev) => prev.map((f, i) => (i === indice ? { ...f, sacar: false } : f))))
  const actualizarFranja = (indice, cambios) =>
    cambiar(() => setFranjas((prev) => prev.map((f, i) => (i === indice ? { ...f, ...cambios } : f))))
  const toggleDiaFranja = (indice, numero) =>
    cambiar(() =>
      setFranjas((prev) =>
        prev.map((f, i) =>
          i === indice
            ? { ...f, dias: f.dias.includes(numero) ? f.dias.filter((d) => d !== numero) : [...f.dias, numero].sort((a, b) => a - b) }
            : f,
        ),
      ),
    )

  const pedido = () => armarPedidoGuardarDisciplina({ disciplinaId: esEdicion ? disciplina.id : null, form, franjas })

  const llamar = async (extra) => {
    const { data, error: rpcError } = await supabase.rpc('admin_guardar_disciplina', { ...pedido(), ...extra })
    if (rpcError) {
      console.error(`ERROR ${esEdicion ? 'ACTUALIZAR' : 'CREAR'} DISCIPLINA SUPABASE:`, {
        message: rpcError.message,
        details: rpcError.details,
        hint: rpcError.hint,
        code: rpcError.code,
      })
    }
    return { data, rpcError }
  }

  const guardar = async (reservasConfirmadas) => {
    setGuardando(true)
    setError(null)
    const { data, rpcError } = await llamar({ p_aplicar: true, p_reservas_confirmadas: reservasConfirmadas })
    setGuardando(false)
    if (rpcError) {
      // Si se anotó alguien más mientras tanto, la función no guarda y pide
      // volver a tocar Guardar: se vuelve a revisar desde cero.
      setRevision(null)
      setError(mensajeErrorGuardarDisciplina(rpcError))
      return
    }
    const resumen = resumenGuardarDisciplina(data, { esEdicion })
    onSaved(resumen.toast)
    if (resumen.detalle) {
      setRevision(null)
      setResultado(resumen.detalle)
      return
    }
    onClose()
  }

  const handleSubmit = async (event) => {
    event.preventDefault()
    if (guardando || cargandoFranjas || errorCarga) return
    const invalido = validarDisciplina(form, franjas)
    if (invalido) {
      setError(invalido)
      return
    }

    // Sin horarios para sacar no hay nada que confirmar: se guarda directo.
    if (pedido().p_sacar.length === 0) {
      await guardar(0)
      return
    }

    // Con horarios para sacar, primero "revisar" (no escribe nada): cuántas
    // reservas se cancelarían, para que Seba confirme sabiendo.
    setGuardando(true)
    setError(null)
    const { data, rpcError } = await llamar({ p_aplicar: false })
    setGuardando(false)
    if (rpcError) {
      setError(mensajeErrorGuardarDisciplina(rpcError))
      return
    }
    setRevision(data)
  }

  if (resultado) {
    return (
      <div className="fixed inset-0 z-50 overflow-y-auto bg-black/60 p-4">
        <div className="mx-auto my-6 w-full max-w-lg rounded-xl bg-greenfit-card p-5 shadow-xl sm:p-6" role="dialog" aria-label="Horario sacado">
          <div className="mb-4 flex items-center gap-2">
            <CheckCircle2 className="h-5 w-5 text-greenfit-primary" />
            <h2 className="text-lg font-semibold text-white">Listo: horario sacado</h2>
          </div>
          <div className="flex flex-col gap-2 text-sm text-gray-300">
            {resultado.lineas.map((linea) => (
              <p key={linea}>{linea}</p>
            ))}
            {resultado.grupos.map((grupo) => (
              <div key={grupo.titulo} className="mt-2">
                <p className="font-medium text-white">{grupo.titulo}:</p>
                <ul className="mt-1 list-disc space-y-1 pl-5">
                  {grupo.items.map((item, i) => (
                    <li key={i}>{item}</li>
                  ))}
                </ul>
              </div>
            ))}
          </div>
          <div className="mt-5 flex justify-end">
            <button
              type="button"
              onClick={onClose}
              className="flex min-h-[44px] items-center justify-center rounded-lg bg-greenfit-primary px-4 py-2 text-sm font-semibold text-greenfit-dark transition-opacity hover:opacity-90"
            >
              Entendido
            </button>
          </div>
        </div>
      </div>
    )
  }

  const confirmacion = revision ? textoConfirmacionSacar(revision) : null

  return (
    <div className="fixed inset-0 z-50 overflow-y-auto bg-black/60 p-4">
      <div className="mx-auto my-6 w-full max-w-lg rounded-xl bg-greenfit-card p-5 shadow-xl sm:p-6">
        <div className="mb-5 flex items-center justify-between">
          <h2 className="text-lg font-semibold text-white">{esEdicion ? 'Editar Disciplina' : 'Nueva Disciplina'}</h2>
          <button
            type="button"
            onClick={onClose}
            aria-label="Cerrar"
            className="flex h-10 w-10 items-center justify-center rounded-lg text-gray-400 transition-colors hover:bg-white/5 hover:text-white"
          >
            <X className="h-5 w-5" />
          </button>
        </div>

        <form onSubmit={handleSubmit} className="grid grid-cols-1 gap-4 sm:grid-cols-2">
          <div className="flex flex-col gap-1.5 sm:col-span-2">
            <label htmlFor="nombreDisciplina" className="text-xs font-medium text-gray-400">
              Nombre
            </label>
            <input
              id="nombreDisciplina"
              type="text"
              required
              placeholder="Ej: Danza"
              value={form.name}
              onChange={(e) => updateField('name', e.target.value)}
              className="rounded-lg border border-white/10 bg-greenfit-dark px-3 py-2.5 text-sm text-white outline-none focus:border-greenfit-primary"
            />
          </div>

          <div className="flex flex-col gap-1.5">
            <label htmlFor="tipoDisciplina" className="text-xs font-medium text-gray-400">
              Tipo {esEdicion && <span className="text-gray-600">(no se puede cambiar)</span>}
            </label>
            <select
              id="tipoDisciplina"
              value={form.kind}
              disabled={esEdicion}
              onChange={(e) => updateField('kind', e.target.value)}
              className="rounded-lg border border-white/10 bg-greenfit-dark px-3 py-2.5 text-sm text-white outline-none focus:border-greenfit-primary disabled:opacity-50"
            >
              <option value="credits">Por créditos (clases)</option>
              <option value="membership">Por vencimiento (membresía)</option>
            </select>
          </div>

          <div className="flex flex-col gap-1.5">
            <label htmlFor="cupoDisciplina" className="text-xs font-medium text-gray-400">
              {form.kind === 'membership' ? 'Días de vigencia (sugerido en Registrar Pago)' : 'Cupo predeterminado'}
            </label>
            <input
              id="cupoDisciplina"
              type="number"
              min="1"
              placeholder={form.kind === 'membership' ? 'Ej: 30' : 'Ej: 20'}
              value={form.default_capacity}
              onChange={(e) => updateField('default_capacity', e.target.value)}
              className="rounded-lg border border-white/10 bg-greenfit-dark px-3 py-2.5 text-sm text-white outline-none focus:border-greenfit-primary"
            />
            {form.kind === 'membership' && (
              <p className="text-xs text-gray-500">
                Opcional -- si lo cargás (ej. 30), "Registrar Pago" va a sugerir la fecha de vencimiento sola al
                tildar esta disciplina. Dejalo vacío si preferís cargar la fecha a mano cada vez.
              </p>
            )}
          </div>

          <div className="flex flex-col gap-1.5 sm:col-span-2">
            <label htmlFor="descripcionDisciplina" className="text-xs font-medium text-gray-400">
              Descripción
            </label>
            <textarea
              id="descripcionDisciplina"
              rows={3}
              placeholder="Opcional"
              value={form.description}
              onChange={(e) => updateField('description', e.target.value)}
              className="rounded-lg border border-white/10 bg-greenfit-dark px-3 py-2.5 text-sm text-white outline-none focus:border-greenfit-primary"
            />
          </div>

          <label className="flex min-h-[44px] cursor-pointer items-center gap-2 sm:col-span-2">
            <input
              type="checkbox"
              checked={form.is_active}
              onChange={(e) => updateField('is_active', e.target.checked)}
              className="h-4 w-4 accent-greenfit-primary"
            />
            <span className="text-sm text-gray-300">
              Activa <span className="text-gray-500">(visible para nuevas reservas y compra de créditos en la app)</span>
            </span>
          </label>

          <label className="flex min-h-[44px] cursor-pointer items-center gap-2 sm:col-span-2">
            <input
              type="checkbox"
              checked={form.show_in_agenda}
              onChange={(e) => updateField('show_in_agenda', e.target.checked)}
              className="h-4 w-4 accent-greenfit-primary"
            />
            <span className="text-sm text-gray-300">
              Mostrar en la Agenda de reservas de la PWA{' '}
              <span className="text-gray-500">(desactivar para pases libres como Aparatos)</span>
            </span>
          </label>

          <div className="flex flex-col gap-2 border-t border-white/5 pt-4 sm:col-span-2">
            <div className="flex items-center gap-2">
              <Clock className="h-4 w-4 text-greenfit-primary" />
              <span className="text-sm font-medium text-white">Horarios</span>
            </div>
            {form.kind === 'membership' && (
              <p className="text-xs text-gray-500">
                Opcional para "Por vencimiento": si es acceso realmente libre, dejá esto vacío -- la landing va a
                mostrar "Pase Libre / Horario de Gimnasio". Si el gimnasio tiene un horario fijo (ej. 07 a 13 y 16 a
                22 hs), cargalo acá y la landing muestra ese rango en su lugar.
              </p>
            )}

            {cargandoFranjas ? (
              <p className="text-xs text-gray-500">Cargando horarios...</p>
            ) : errorCarga ? (
              <p className="text-sm text-red-400">{errorCarga}</p>
            ) : (
              <>
                {franjas.length === 0 && <p className="text-xs text-gray-500">Todavía no hay franjas horarias cargadas.</p>}
                <div className="flex flex-col gap-3">
                  {franjas.map((franja, indice) =>
                    franja.sacar ? (
                      <div
                        key={indice}
                        data-testid={`franja-sacada-${indice}`}
                        className="flex flex-col gap-2 rounded-lg border border-dashed border-red-500/30 bg-red-500/5 p-3"
                      >
                        <div className="flex items-center justify-between gap-2">
                          <span className="text-xs font-medium text-gray-400 line-through">
                            Franja {indice + 1} · {describirFranja(franja)}
                          </span>
                          <button
                            type="button"
                            onClick={() => deshacerSacar(indice)}
                            aria-label={`Deshacer: no sacar la franja ${indice + 1}`}
                            className="flex min-h-[32px] items-center gap-1 rounded-lg px-2 text-xs font-medium text-gray-300 transition-colors hover:bg-white/5 hover:text-white"
                          >
                            <Undo2 className="h-3.5 w-3.5" />
                            Deshacer
                          </button>
                        </div>
                        <p className="text-xs text-red-300">
                          Se saca al guardar (antes te pedimos confirmar). No se borra: su historial queda.
                        </p>
                      </div>
                    ) : (
                      <div key={indice} className="flex flex-col gap-2 rounded-lg border border-white/5 p-3">
                        <div className="flex items-center justify-between">
                          <span className="text-xs font-medium text-gray-400">Franja {indice + 1}</span>
                          <button
                            type="button"
                            onClick={() => sacarFranja(indice)}
                            aria-label={`${franja.id ? 'Sacar' : 'Quitar'} franja ${indice + 1}`}
                            title={franja.id ? 'Sacar este horario (se confirma al guardar)' : 'Quitar esta franja'}
                            className="flex h-8 w-8 items-center justify-center rounded-lg text-gray-400 transition-colors hover:bg-red-500/10 hover:text-red-400"
                          >
                            <Trash2 className="h-3.5 w-3.5" />
                          </button>
                        </div>

                        <div className="flex flex-wrap gap-1.5">
                          {DIAS_SEMANA_COMPLETA.map(({ numero, corta, nombre }) => (
                            <button
                              key={numero}
                              type="button"
                              title={nombre}
                              onClick={() => toggleDiaFranja(indice, numero)}
                              className={`flex h-9 min-w-[36px] items-center justify-center rounded-lg px-2 text-xs font-medium transition-colors ${
                                franja.dias.includes(numero)
                                  ? 'bg-greenfit-primary text-greenfit-dark'
                                  : 'border border-white/10 text-gray-300 hover:bg-white/5 hover:text-white'
                              }`}
                            >
                              {corta}
                            </button>
                          ))}
                        </div>

                        <div className="grid grid-cols-2 gap-2">
                          <div className="flex flex-col gap-1">
                            <label htmlFor={`horaInicio-${indice}`} className="text-xs text-gray-500">
                              Desde
                            </label>
                            <input
                              id={`horaInicio-${indice}`}
                              type="time"
                              value={franja.horaInicio}
                              onChange={(e) => actualizarFranja(indice, { horaInicio: e.target.value })}
                              className="rounded-lg border border-white/10 bg-greenfit-dark px-3 py-2 text-sm text-white outline-none focus:border-greenfit-primary"
                            />
                          </div>
                          <div className="flex flex-col gap-1">
                            <label htmlFor={`horaFin-${indice}`} className="text-xs text-gray-500">
                              Hasta
                            </label>
                            <input
                              id={`horaFin-${indice}`}
                              type="time"
                              value={franja.horaFin}
                              onChange={(e) => actualizarFranja(indice, { horaFin: e.target.value })}
                              className="rounded-lg border border-white/10 bg-greenfit-dark px-3 py-2 text-sm text-white outline-none focus:border-greenfit-primary"
                            />
                          </div>
                        </div>
                      </div>
                    ),
                  )}
                </div>

                <button
                  type="button"
                  onClick={agregarFranja}
                  className="flex min-h-[40px] items-center justify-center gap-1.5 rounded-lg border border-dashed border-white/15 text-xs font-medium text-gray-300 transition-colors hover:border-greenfit-primary/50 hover:text-greenfit-primary"
                >
                  <Plus className="h-3.5 w-3.5" />
                  Agregar franja horaria
                </button>
              </>
            )}
          </div>

          {error && (
            <p role="alert" className="text-sm text-red-400 sm:col-span-2">
              {error}
            </p>
          )}

          {confirmacion ? (
            <div
              role="alertdialog"
              aria-label="Confirmar sacar horario"
              className="flex flex-col gap-3 rounded-lg border border-amber-500/30 bg-amber-500/10 p-4 sm:col-span-2"
            >
              <p className="text-sm font-semibold text-white">{confirmacion.titulo}</p>
              <ul className="list-disc space-y-1 pl-5 text-sm text-white">
                {confirmacion.horarios.map((horario, i) => (
                  <li key={i}>{horario}</li>
                ))}
              </ul>
              {confirmacion.lineas.map((linea) => (
                <p key={linea} className="text-sm text-gray-300">
                  {linea}
                </p>
              ))}
              <div className="flex flex-col-reverse gap-3 sm:flex-row sm:justify-end">
                <button
                  type="button"
                  onClick={() => setRevision(null)}
                  disabled={guardando}
                  className="flex min-h-[44px] items-center justify-center rounded-lg border border-white/10 px-4 py-2 text-sm font-medium text-gray-300 transition-colors hover:bg-white/5 hover:text-white disabled:opacity-60"
                >
                  Volver
                </button>
                <button
                  type="button"
                  onClick={() => guardar(revision.reservas_a_cancelar ?? 0)}
                  disabled={guardando}
                  className="flex min-h-[44px] items-center justify-center rounded-lg bg-red-500 px-4 py-2 text-sm font-semibold text-white transition-opacity hover:opacity-90 disabled:opacity-60"
                >
                  {guardando ? 'Guardando...' : confirmacion.boton}
                </button>
              </div>
            </div>
          ) : (
            <div className="mt-2 flex flex-col-reverse gap-3 sm:col-span-2 sm:flex-row sm:justify-end">
              <button
                type="button"
                onClick={onClose}
                className="flex min-h-[44px] items-center justify-center rounded-lg border border-white/10 px-4 py-2 text-sm font-medium text-gray-300 transition-colors hover:bg-white/5 hover:text-white"
              >
                Cancelar
              </button>
              <button
                type="submit"
                disabled={guardando || cargandoFranjas || Boolean(errorCarga)}
                className="flex min-h-[44px] items-center justify-center rounded-lg bg-greenfit-primary px-4 py-2 text-sm font-semibold text-greenfit-dark transition-opacity hover:opacity-90 disabled:opacity-60"
              >
                {guardando ? 'Guardando...' : 'Guardar'}
              </button>
            </div>
          )}
        </form>
      </div>
    </div>
  )
}

export default DisciplinaModal
