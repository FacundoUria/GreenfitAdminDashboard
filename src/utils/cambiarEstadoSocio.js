import { supabase } from '../lib/supabaseClient'
import { ahoraEnArgentina } from './ahoraArgentina'
import { buscarCuentaPwaPorDni } from './fichaSocioPwa'

// Tanda ES-1 -- dar de baja y reactivar a un socio desde Socios.jsx.
//
// Antes eran dos pasos sueltos desde el navegador (socios.activo y después
// profiles.active, con la cuenta buscada por DNI o por EMAIL): si fallaba el
// segundo, Seba veía "revisá la consola" y quedaba a medias. Y book_class no
// miraba la baja: un socio dado de baja con la app abierta seguía reservando.
//
// Ahora es una sola función de la base, admin_cambiar_estado_socio
// (supabase_migration_tanda_es1_baja.sql):
// - cambia la ficha y la cuenta de la app juntas; la cuenta se busca SOLO por DNI;
// - la baja cancela las reservas de clases que todavía no empezaron, con
//   devolución del crédito como "Quitar de la clase" y sin aviso al socio;
//   los créditos se conservan;
// - reactivar deja ficha y cuenta activas; las reservas canceladas no vuelven;
// - book_class rechaza a una cuenta inactiva.

const ZONA_ARGENTINA = '-03:00' // UTC-3 fijo, sin horario de verano (mismo criterio que el resto del panel).

const cantidad = (n, uno, varios) => `${n} ${n === 1 ? uno : varios}`
const nombreDe = (socio) => `${socio?.nombre ?? ''} ${socio?.apellido ?? ''}`.trim() || 'este socio'

// Mismo criterio que la función: la reserva cuenta si su clase todavía no
// empezó (fecha de la reserva + hora de inicio de la clase, hora de Argentina).
export function reservasQueNoEmpezaron(reservas, ahora = new Date()) {
  return (reservas ?? []).filter((reserva) => {
    const clase = Array.isArray(reserva?.classes) ? reserva.classes[0] : reserva?.classes
    if (!reserva?.booking_date || !clase?.start_time) return false
    const inicio = new Date(`${reserva.booking_date}T${clase.start_time}${ZONA_ARGENTINA}`)
    return !Number.isNaN(inicio.getTime()) && inicio.getTime() > ahora.getTime()
  })
}

// Antes de confirmar una baja: ¿tiene cuenta en la app y cuántas reservas se
// van a cancelar? Solo lectura (la función no tiene modo "revisar"): busca la
// cuenta por DNI, como la función, y lee sus reservas desde hoy. Un error se
// LANZA (no se confunde con "no tiene reservas"): sin ese número no se da de baja.
export async function revisarBaja(socio, ahora = new Date()) {
  const userId = await buscarCuentaPwaPorDni(socio?.dni ?? null)
  if (!userId) return { tieneCuenta: false, reservas: 0 }

  const { data, error } = await supabase
    .from('bookings')
    .select('id, booking_date, classes(start_time)')
    .eq('user_id', userId)
    .gte('booking_date', ahoraEnArgentina(ahora).fecha)
  if (error) throw new Error(error.message || 'error desconocido al leer las reservas')
  return { tieneCuenta: true, reservas: reservasQueNoEmpezaron(data, ahora).length }
}

export function textoConfirmarCambioEstado(socio, { activo, revision = null }) {
  const nombre = nombreDe(socio)
  if (activo) {
    return `¿Confirmás reactivar a ${nombre}?\nSi tiene cuenta en la app, vuelve a poder entrar y reservar. Las reservas que se cancelaron en la baja no vuelven.`
  }
  const pregunta = `¿Confirmás dar de baja a ${nombre}?`
  if (!revision?.tieneCuenta) return `${pregunta}\nNo tiene cuenta en la app: solo cambia la ficha.`

  const lineas = [pregunta, 'No va a poder entrar a la app ni reservar. Sus créditos se conservan.']
  if (revision.reservas === 0) {
    lineas.push('No tiene reservas de clases que todavía no empezaron.')
  } else if (revision.reservas === 1) {
    lineas.push('Se va a cancelar 1 reserva de una clase que todavía no empezó y se devuelve el crédito, igual que al quitarlo de la clase. Al socio no le llega ningún aviso.')
  } else {
    lineas.push(
      `Se van a cancelar ${revision.reservas} reservas de clases que todavía no empezaron y se devuelven los créditos, igual que al quitarlo de la clase. Al socio no le llega ningún aviso.`,
    )
  }
  return lineas.join('\n')
}

// La lectura previa a la baja falló: no se llamó a la función.
export function errorRevisarBaja(socio) {
  return {
    titulo: 'No se dio de baja',
    mensaje: `No se pudieron revisar las reservas de ${nombreDe(socio)} antes de darlo de baja. Revisá la conexión y volvé a intentar. No se cambió nada.`,
  }
}

// Traductor de errores de admin_cambiar_estado_socio. Los RAISE de la función
// (código P0001) ya están escritos para Seba y se muestran tal cual. El resto
// es técnico: texto fijo en castellano (el detalle va a console.error, nunca
// "revisá la consola"). Todo pasa en una sola transacción, así que si la base
// contestó con error no se cambió nada. Sin respuesta (falla de red) no se
// sabe: puede haberse aplicado.
export function errorCambioEstado(error, { activo }) {
  const accion = activo ? 'reactivar' : 'dar de baja'
  const titulo = activo ? 'No se reactivó' : 'No se dio de baja'
  if (error?.code === 'P0001' && error?.message) return { titulo, mensaje: error.message }
  if (['40P01', '40001', '55P03'].includes(error?.code)) {
    return { titulo, mensaje: 'Otro cambio se cruzó con este en el mismo momento. No se cambió nada: volvé a intentar.' }
  }
  if (error?.code === 'PGRST202') {
    return { titulo, mensaje: `Falta una actualización de la base para ${accion} socios. No se cambió nada. Avisale a Facundo.` }
  }
  if (!error?.code) {
    return {
      titulo: 'No se pudo confirmar el cambio',
      mensaje: `Falló la conexión y no se sabe si se pudo ${accion} al socio. Actualizá la página para ver cómo quedó y, si hace falta, volvé a intentar.`,
    }
  }
  return { titulo, mensaje: `No se pudo ${accion} al socio. No se cambió nada. Volvé a intentar y, si sigue, avisale a Facundo.` }
}

export async function cambiarEstadoSocio(socioId, activo) {
  const { data, error } = await supabase.rpc('admin_cambiar_estado_socio', { p_socio_id: socioId, p_activo: activo })
  if (error) throw error
  return data
}

// Resumen después del cambio, con lo que devolvió la función (no con el
// conteo previo: entre la confirmación y la baja el socio pudo reservar o
// cancelar). Sin reservas canceladas: `toast`. Con reservas canceladas:
// `aviso` (queda en pantalla hasta "Entendido"), con lo que NO se devolvió.
export function resumenCambioEstado(resultado) {
  const activo = resultado?.activo === true
  const nadaCambio = resultado?.ficha_cambio === false && resultado?.cuenta_cambio === false
  const sinCuenta = resultado?.tenia_cuenta === false

  if (activo) {
    if (nadaCambio) return { toast: 'Ya estaba activo: no se cambió nada.' }
    return { toast: sinCuenta ? 'Socio reactivado (no tiene cuenta en la app: solo cambió la ficha).' : 'Socio reactivado' }
  }

  if (nadaCambio) return { toast: 'Ya estaba dado de baja: no se cambió nada.' }
  if (sinCuenta) return { toast: 'Socio dado de baja (no tiene cuenta en la app: solo cambió la ficha).' }

  const canceladas = resultado?.reservas_canceladas ?? 0
  if (canceladas === 0) return { toast: 'Socio dado de baja. No tenía reservas de clases que todavía no empezaron.' }

  const devueltos = resultado?.creditos_devueltos ?? 0
  const reservas = canceladas === 1 ? 'Se canceló 1 reserva' : `Se cancelaron ${canceladas} reservas`
  const creditos = devueltos === 1 ? 'se devolvió 1 crédito' : `se devolvieron ${devueltos} créditos`
  // Aparatos no usa créditos: no es "devuelto" ni "no devuelto".
  const aparatos = (resultado?.detalle ?? []).filter((d) => d?.motivo === 'aparatos_sin_creditos').length
  const mensaje = `${reservas}; ${creditos}.${
    aparatos > 0 ? ` ${aparatos === 1 ? '1 era' : `${aparatos} eran`} de Aparatos, que no usa créditos.` : ''
  }`
  const noDevueltos = (resultado?.no_devueltos ?? []).filter(Boolean)

  return {
    aviso: {
      titulo: 'Socio dado de baja',
      mensaje,
      lista: noDevueltos.length > 0 ? { titulo: `No se devolvió (${cantidad(noDevueltos.length, 'reserva', 'reservas')}):`, items: noDevueltos } : null,
    },
  }
}
