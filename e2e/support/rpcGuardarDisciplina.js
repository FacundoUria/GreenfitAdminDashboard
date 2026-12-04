// Simulación server-side de admin_guardar_disciplina (Tanda ES-0,
// supabase_migration_tanda_es0_franjas.sql). Mismo criterio que el resto de
// e2e/support: no reimplementa el SQL entero, solo las mismas reglas y textos,
// para que `tables` quede como lo dejaría la base real:
//   - guarda la disciplina y todas sus franjas en un solo paso (si algo falla,
//     no cambia nada);
//   - una franja sacada NO se borra: queda con days_of_week = [] (historial
//     entero); antes se cancelan sus reservas que todavía no empezaron, por el
//     mismo camino que "Cancelar la clase del día" (devuelve el crédito), sin
//     notificación;
//   - p_aplicar = false no escribe nada y devuelve cuántas reservas se cancelarían;
//   - cada franja que existe tiene que venir para quedarse o para sacarse.
// `ahora`: Node y el browser son procesos separados -- con el reloj del browser
// congelado, el test pasa acá la misma hora.
import { mockCancelacionGimnasio } from './rpcCancelacionGimnasio.js'

const ZONA = 'America/Argentina/Mendoza'
const MOTIVO = 'El gimnasio sacó este horario'
const C_MAL = 'Los datos no llegaron bien. Cerrá la ventana y volvé a abrirla.'
const C_CAMBIARON = 'Los horarios de esta disciplina cambiaron mientras la editabas. Cerrá la ventana y volvé a abrirla.'
const HORA = /^([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9])?$/

function diaArgentina(fecha) {
  return new Intl.DateTimeFormat('en-CA', { timeZone: ZONA, year: 'numeric', month: '2-digit', day: '2-digit' }).format(fecha)
}
function diaAnterior(iso) {
  const d = new Date(`${iso}T12:00:00Z`)
  d.setUTCDate(d.getUTCDate() - 1)
  return d.toISOString().slice(0, 10)
}
const diaSemana = (iso) => new Date(`${iso}T12:00:00Z`).getUTCDay()
const hhmm = (t) => (t ?? '').slice(0, 5)
const ddmm = (iso) => `${iso.slice(8, 10)}/${iso.slice(5, 7)}`
// Mendoza no tiene horario de verano: siempre UTC-3.
const empezo = (fecha, hora, ahora) => new Date(`${fecha}T${hhmm(hora)}:00-03:00`) <= ahora()
const dias = (c) => c.days_of_week ?? []

class ErrorDeLaFuncion extends Error {}
const fallar = (mensaje) => {
  throw new ErrorDeLaFuncion(mensaje)
}

export function mockGuardarDisciplina(tables, { ahora = () => new Date() } = {}) {
  const { cancelarReserva } = mockCancelacionGimnasio(tables, { ahora })
  const llamadas = []

  function guardar(body) {
    const datos = body.p_datos
    const aplicar = Boolean(body.p_aplicar)
    let discId = body.p_discipline_id ?? null
    const disciplinas = tables.disciplines ?? (tables.disciplines = [])
    const clases = tables.classes ?? (tables.classes = [])
    const reservas = tables.bookings ?? (tables.bookings = [])

    // 1) La disciplina.
    if (!datos || typeof datos !== 'object' || Array.isArray(datos)) fallar(C_MAL)
    const nombre = String(datos.name ?? '').trim()
    if (!nombre) fallar('El nombre es obligatorio.')
    const descripcion = String(datos.description ?? '').trim() || null
    const cupoTxt = datos.default_capacity == null ? '' : String(datos.default_capacity).trim()
    let cupo = null
    if (cupoTxt) {
      if (!/^[0-9]{1,6}$/.test(cupoTxt) || Number(cupoTxt) < 1) {
        fallar('El cupo (o los días de vigencia) tiene que ser un número entero mayor a 0.')
      }
      cupo = Number(cupoTxt)
    }
    if (typeof datos.is_active !== 'boolean' || typeof datos.show_in_agenda !== 'boolean') fallar(C_MAL)
    let kind = null
    if (!discId) {
      kind = datos.kind
      if (!['credits', 'membership'].includes(kind)) fallar('Elegí el tipo de disciplina (por créditos o por vencimiento).')
    } else if (!disciplinas.some((d) => d.id === discId)) {
      fallar('Esa disciplina ya no existe. Cerrá la ventana y actualizá la página.')
    }

    // 2) Las franjas que quedan.
    if (!Array.isArray(body.p_franjas)) fallar(C_MAL)
    const franjas = []
    const quedan = []
    for (const f of body.p_franjas) {
      if (!f || typeof f !== 'object' || !Array.isArray(f.dias) || f.dias.some((d) => typeof d !== 'number' || !/^[0-6]$/.test(String(d)))) {
        fallar(C_MAL)
      }
      const diasF = [...new Set(f.dias)].sort((a, b) => a - b)
      if (diasF.length === 0) fallar('Cada franja horaria necesita al menos un día seleccionado.')
      const inicio = String(f.hora_inicio ?? '').trim()
      const fin = String(f.hora_fin ?? '').trim()
      if (!inicio || !fin) fallar('Completá la hora de inicio y fin de cada franja horaria.')
      if (!HORA.test(inicio) || !HORA.test(fin)) fallar('Revisá las horas de las franjas: alguna no es una hora válida.')
      const id = f.id ?? null
      if (id !== null) {
        if (typeof id !== 'string') fallar(C_MAL)
        if (quedan.includes(id)) fallar(C_CAMBIARON)
        quedan.push(id)
      }
      franjas.push({ id, dias: diasF, inicio: hhmm(inicio), fin: hhmm(fin) })
    }
    const sacar = [...new Set((body.p_sacar ?? []).filter(Boolean))]

    // 3) Cada franja que existe: o queda o se saca.
    const activas = discId
      ? clases.filter((c) => c.discipline_id === discId && c.fecha_unica == null && dias(c).length > 0).map((c) => c.id)
      : []
    if (
      quedan.some((x) => !activas.includes(x)) ||
      sacar.some((x) => !activas.includes(x) || quedan.includes(x)) ||
      activas.some((x) => !quedan.includes(x) && !sacar.includes(x))
    ) {
      fallar(C_CAMBIARON)
    }
    const clase = (id) => clases.find((c) => c.id === id)

    // 4) Reglas de siempre, con mensaje claro.
    const hoy = diaArgentina(ahora())
    const sinDia = new Map()
    for (const f of franjas.filter((x) => x.id)) {
      const c = clase(f.id)
      for (const b of reservas.filter((r) => r.class_id === c.id && r.booking_date >= hoy)) {
        const d = diaSemana(b.booking_date)
        if (dias(c).includes(d) && !f.dias.includes(d)) {
          const clave = `${b.booking_date}|${hhmm(c.start_time)}`
          sinDia.set(clave, (sinDia.get(clave) ?? 0) + 1)
        }
      }
    }
    if (sinDia.size > 0) {
      const texto = [...sinDia.entries()]
        .sort(([a], [b]) => a.localeCompare(b))
        .map(([clave, n]) => {
          const [fecha, hora] = clave.split('|')
          return `${ddmm(fecha)} a las ${hora} (${n} ${n === 1 ? 'reserva' : 'reservas'})`
        })
        .join(', ')
      fallar(
        `Hay reservas de hoy en adelante en los días que le sacás a una franja: ${texto}. Cancelá primero la clase en esas fechas desde Clases (devuelve el crédito y avisa a los socios) y después sacá el día.`,
      )
    }
    const empezadas = [
      ...new Set(
        sacar
          .map(clase)
          .filter((c) =>
            reservas.some(
              (b) => b.class_id === c.id && b.booking_date === hoy && dias(c).includes(diaSemana(hoy)) && empezo(hoy, c.start_time, ahora),
            ),
          )
          .map((c) => hhmm(c.start_time)),
      ),
    ].sort()
    if (empezadas.length > 0) {
      fallar(
        `La clase de hoy de las ${empezadas.join(', ')} ya empezó y tiene reservas: ese horario se puede sacar a partir de mañana (así hoy podés marcar la asistencia).`,
      )
    }

    const aCancelar = reservas
      .filter((b) => sacar.includes(b.class_id) && !empezo(b.booking_date, clase(b.class_id).start_time, ahora))
      .sort(
        (a, b) =>
          a.booking_date.localeCompare(b.booking_date) ||
          hhmm(clase(a.class_id).start_time).localeCompare(hhmm(clase(b.class_id).start_time)) ||
          String(a.id).localeCompare(String(b.id)),
      )
    const deAyer = reservas.filter((b) => sacar.includes(b.class_id) && b.booking_date === diaAnterior(hoy)).length

    // 5) Solo revisar.
    if (!aplicar) {
      return {
        aplicado: false,
        discipline_id: discId,
        franjas_a_sacar: sacar
          .map(clase)
          .sort((a, b) => hhmm(a.start_time).localeCompare(hhmm(b.start_time)) || String(a.id).localeCompare(String(b.id)))
          .map((c) => ({ id: c.id, dias: dias(c), hora_inicio: hhmm(c.start_time), hora_fin: hhmm(c.end_time) })),
        reservas_a_cancelar: aCancelar.length,
        reservas_de_ayer: deAyer,
      }
    }

    // 6) Guardar.
    if (aCancelar.length > Math.max(body.p_reservas_confirmadas ?? 0, 0)) {
      fallar('Mientras guardabas se anotó alguien más en los horarios que sacás. Volvé a tocar Guardar para ver cuántas reservas se cancelan.')
    }
    if (disciplinas.some((d) => d.name === nombre && d.id !== discId)) fallar('Ya existe una disciplina con ese nombre.')
    const valores = { name: nombre, description: descripcion, default_capacity: cupo, is_active: datos.is_active, show_in_agenda: datos.show_in_agenda }
    if (!discId) {
      discId = `e2e-disciplines-${disciplinas.length + 1}`
      disciplinas.push({ id: discId, kind, ...valores })
    } else {
      Object.assign(
        disciplinas.find((d) => d.id === discId),
        valores,
      )
    }

    const detalle = []
    for (const b of aCancelar) {
      try {
        detalle.push(cancelarReserva(b.user_id, b.class_id, b.booking_date, 'clase_cancelada'))
        tables.booking_cancellations[tables.booking_cancellations.length - 1].reason = MOTIVO
      } catch (err) {
        if (err.message === 'Ese socio no tenía una reserva en esta clase') continue
        throw err
      }
    }

    for (const id of sacar) clase(id).days_of_week = []

    let cambiadas = 0
    for (const f of franjas.filter((x) => x.id)) {
      const c = clase(f.id)
      const actuales = [...new Set(dias(c))].sort((a, b) => a - b)
      if (actuales.join(',') !== f.dias.join(',') || hhmm(c.start_time) !== f.inicio || hhmm(c.end_time) !== f.fin) {
        Object.assign(c, { days_of_week: f.dias, start_time: `${f.inicio}:00`, end_time: `${f.fin}:00` })
        cambiadas += 1
      }
    }

    const nuevas = franjas.filter((x) => !x.id)
    for (const f of nuevas) {
      clases.push({
        id: `e2e-classes-${clases.length + 1}`,
        title: nombre,
        discipline_id: discId,
        instructor: null,
        capacity: cupo ?? 20,
        days_of_week: f.dias,
        start_time: `${f.inicio}:00`,
        end_time: `${f.fin}:00`,
        fecha_unica: null,
      })
    }

    return {
      aplicado: true,
      discipline_id: discId,
      franjas_nuevas: nuevas.length,
      franjas_cambiadas: cambiadas,
      franjas_sacadas: sacar.length,
      reservas_canceladas: detalle.length,
      creditos_devueltos: detalle.filter((d) => d.reintegrado).length,
      no_devueltos: detalle.filter((d) => !d.reintegrado && d.motivo !== 'aparatos_sin_creditos').map((d) => d.mensaje_admin),
      detalle,
    }
  }

  return {
    llamadas,
    admin_guardar_disciplina: (request) => {
      const body = request.postDataJSON()
      llamadas.push(body)
      try {
        return guardar(body)
      } catch (err) {
        // Los RAISE de la función llegan como P0001 (PostgREST), con el texto para Seba.
        if (err instanceof ErrorDeLaFuncion) return { __e2eError: { status: 400, body: { code: 'P0001', message: err.message } } }
        throw err
      }
    },
  }
}
