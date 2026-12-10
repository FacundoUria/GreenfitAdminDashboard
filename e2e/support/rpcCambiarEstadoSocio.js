// Simulación server-side de admin_cambiar_estado_socio (Tanda ES-1,
// supabase_migration_tanda_es1_baja.sql). Mismo criterio que el resto de
// e2e/support: no reimplementa el SQL entero, solo las mismas reglas y textos,
// para que `tables` quede como lo dejaría la base real:
//   - ficha (socios.activo) y cuenta de la app (profiles.active) juntas; la
//     cuenta se busca SOLO por DNI; si el DNI es de una cuenta que no es de
//     socio, no cambia nada;
//   - la baja cancela las reservas de clases que todavía no empezaron (hora de
//     Argentina) por el mismo camino que "Quitar de la clase"
//     (_cancelar_reserva_por_gimnasio, 'quitar'), sin notificación, y solo si
//     la baja cambió algo;
//   - los créditos se conservan; reactivar no devuelve las reservas.
// `llamadas` guarda cada pedido, para que el test vea que se llamó (o no).
import { mockCancelacionGimnasio } from './rpcCancelacionGimnasio.js'

class ErrorDeLaFuncion extends Error {}
const fallar = (mensaje) => {
  throw new ErrorDeLaFuncion(mensaje)
}

// Mendoza no tiene horario de verano: siempre UTC-3.
const inicioDeLaClase = (fecha, hora) => new Date(`${fecha}T${(hora ?? '').slice(0, 8)}-03:00`)

export function mockAdminCambiarEstadoSocio(tables, { ahora = () => new Date() } = {}) {
  const llamadas = []
  const { cancelarReserva } = mockCancelacionGimnasio(tables, { ahora })

  function cambiar({ p_socio_id: socioId, p_activo: activo }) {
    if (socioId == null || typeof activo !== 'boolean') fallar('Los datos no llegaron bien. Actualizá la página y volvé a intentar.')

    const ficha = (tables.socios ?? []).find((s) => String(s.id) === String(socioId))
    if (!ficha) fallar('Ese socio ya no existe. Actualizá la página.')

    const cuenta = ficha.dni ? (tables.profiles ?? []).find((p) => p.dni === ficha.dni) ?? null : null
    if (cuenta && cuenta.role !== 'socio') {
      fallar('El DNI de esta ficha es el de una cuenta que no es de socio, así que no se cambió nada. Revisá el DNI de la ficha.')
    }

    const fichaCambio = ficha.activo !== activo
    const cuentaCambio = Boolean(cuenta) && cuenta.active !== activo
    if (cuentaCambio) cuenta.active = activo

    const detalle = []
    if (!activo && cuenta && (fichaCambio || cuentaCambio)) {
      const claseDe = (b) => (tables.classes ?? []).find((c) => c.id === b.class_id)
      const futuras = (tables.bookings ?? [])
        .filter((b) => b.user_id === cuenta.id)
        .filter((b) => claseDe(b) && inicioDeLaClase(b.booking_date, claseDe(b).start_time) > ahora())
        .sort(
          (a, b) =>
            a.booking_date.localeCompare(b.booking_date) || (claseDe(a).start_time ?? '').localeCompare(claseDe(b).start_time ?? ''),
        )
      for (const b of futuras) {
        detalle.push(cancelarReserva(b.user_id, b.class_id, b.booking_date, 'quitar'))
      }
    }

    if (fichaCambio) ficha.activo = activo

    return {
      activo,
      socio_id: ficha.id,
      tenia_cuenta: Boolean(cuenta),
      ficha_cambio: fichaCambio,
      cuenta_cambio: cuentaCambio,
      reservas_canceladas: detalle.length,
      creditos_devueltos: detalle.filter((d) => d.reintegrado).length,
      no_devueltos: detalle.filter((d) => !d.reintegrado && d.motivo !== 'aparatos_sin_creditos').map((d) => d.mensaje_admin),
      detalle,
    }
  }

  return {
    llamadas,
    admin_cambiar_estado_socio: (request) => {
      const body = request.postDataJSON()
      llamadas.push(body)
      try {
        return cambiar(body)
      } catch (err) {
        // Los RAISE de la función llegan como P0001 (PostgREST), con el texto para Seba.
        if (err instanceof ErrorDeLaFuncion) return { __e2eError: { status: 400, body: { code: 'P0001', message: err.message } } }
        throw err
      }
    },
  }
}
