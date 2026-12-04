import { formatearFranjaHoraria } from './horarios'

// Tanda ES-0 -- "Editar Disciplina" guarda todo con UNA llamada a
// admin_guardar_disciplina (supabase_migration_tanda_es0_franjas.sql): la
// disciplina y sus franjas en un solo paso. Una franja que Seba saca con el
// tacho NO se borra: queda sin días y su historial sigue entero. Antes de
// sacarla, la función cancela las reservas de clases que todavía no
// empezaron y devuelve el crédito (como "Cancelar la clase del día"), sin
// aviso al socio. Acá solo se arma el pedido y los textos para Seba.

// franjas: [{ id | null, dias: [0..6], horaInicio: 'HH:MM', horaFin: 'HH:MM', sacar?: true }]
export function armarPedidoGuardarDisciplina({ disciplinaId = null, form, franjas }) {
  const datos = {
    name: form.name.trim(),
    description: form.description.trim() || null,
    // La función valida que sea un entero mayor a 0 (lo acepta como texto).
    default_capacity: String(form.default_capacity ?? '').trim() || null,
    is_active: Boolean(form.is_active),
    show_in_agenda: Boolean(form.show_in_agenda),
  }
  // El tipo se elige solo al crear, como siempre.
  if (!disciplinaId) datos.kind = form.kind
  return {
    p_discipline_id: disciplinaId,
    p_datos: datos,
    p_franjas: franjas
      .filter((f) => !f.sacar)
      .map((f) => ({ id: f.id ?? null, dias: f.dias, hora_inicio: f.horaInicio, hora_fin: f.horaFin })),
    // Una franja nueva que se quita antes de guardar no existe en la base: no se manda.
    p_sacar: franjas.filter((f) => f.sacar && f.id).map((f) => f.id),
  }
}

// Las mismas reglas que valida la función, para avisar antes de llamarla.
// Las franjas marcadas para sacar no se validan: se van.
export function validarDisciplina(form, franjas) {
  if (!form.name.trim()) return 'El nombre es obligatorio.'
  for (const franja of franjas.filter((f) => !f.sacar)) {
    if (franja.dias.length === 0) return 'Cada franja horaria necesita al menos un día seleccionado.'
    if (!franja.horaInicio || !franja.horaFin) return 'Completá la hora de inicio y fin de cada franja horaria.'
  }
  return null
}

const cantidad = (n, uno, varios) => `${n} ${n === 1 ? uno : varios}`

// "Lun, Mié, Vie — 18:00 a 19:00 hs", igual que la tarjeta de Disciplinas.
export function describirFranja({ dias, horaInicio, horaFin }) {
  return formatearFranjaHoraria({ dias: new Set(dias ?? []), start: horaInicio, end: horaFin })
}

// Texto de la confirmación, con lo que devolvió la función en modo "revisar"
// (p_aplicar = false): { franjas_a_sacar, reservas_a_cancelar, reservas_de_ayer }.
export function textoConfirmacionSacar(revision) {
  const franjas = revision?.franjas_a_sacar ?? []
  const reservas = revision?.reservas_a_cancelar ?? 0
  const ayer = revision?.reservas_de_ayer ?? 0
  const una = franjas.length === 1

  const lineas = [
    `${una ? 'Deja' : 'Dejan'} de aparecer en Clases y en la app para reservar. Las reservas y asistencias que ya pasaron quedan en el historial.`,
  ]
  if (reservas === 0) {
    lineas.push('No hay reservas de clases que todavía no empezaron.')
  } else if (reservas === 1) {
    lineas.push(
      'Hay 1 reserva de una clase que todavía no empezó: se cancela y se devuelve el crédito, igual que al cancelar una clase del día. Al socio no le llega ningún aviso.',
    )
  } else {
    lineas.push(
      `Hay ${reservas} reservas de clases que todavía no empezaron: se cancelan y se devuelve el crédito, igual que al cancelar una clase del día. A los socios no les llega ningún aviso.`,
    )
  }
  if (ayer > 0) {
    lineas.push(
      `Ayer ${una ? 'tuvo' : 'tuvieron'} ${cantidad(ayer, 'reserva', 'reservas')}: después de sacar${una ? 'lo' : 'los'}, ${una ? 'ese horario ya no aparece' : 'esos horarios ya no aparecen'} en "Ayer" de Clases. Si te falta marcar la asistencia, hacelo antes.`,
    )
  }

  return {
    titulo: una ? 'Vas a sacar este horario:' : `Vas a sacar estos ${franjas.length} horarios:`,
    horarios: franjas.map((f) => describirFranja({ dias: f.dias, horaInicio: f.hora_inicio, horaFin: f.hora_fin })),
    lineas,
    boton: reservas === 0 ? 'Sacar y guardar' : `Sacar y cancelar ${cantidad(reservas, 'reserva', 'reservas')}`,
  }
}

// Después de guardar (p_aplicar = true). `toast` va siempre; `detalle` solo si
// se cancelaron reservas: ahí la ventana muestra qué pasó con cada crédito
// hasta que Seba toca "Entendido" (mismo criterio que "Cancelar la clase del día").
export function resumenGuardarDisciplina(resultado, { esEdicion }) {
  const base = esEdicion ? 'Disciplina actualizada' : 'Disciplina creada'
  const sacadas = resultado?.franjas_sacadas ?? 0
  const canceladas = resultado?.reservas_canceladas ?? 0
  if (sacadas === 0) return { toast: base, detalle: null }

  const horarios = sacadas === 1 ? 'Se sacó 1 horario' : `Se sacaron ${sacadas} horarios`
  const reservas = canceladas > 0 ? ` y se ${canceladas === 1 ? 'canceló' : 'cancelaron'} ${cantidad(canceladas, 'reserva', 'reservas')}` : ''
  const toast = `${base}. ${horarios}${reservas}.`
  if (canceladas === 0) return { toast, detalle: null }

  const detalle = resultado?.detalle ?? []
  // Aparatos no usa créditos: no es "devuelto" ni "no devuelto", va aparte.
  const aparatos = detalle.filter((d) => d?.motivo === 'aparatos_sin_creditos')
  const devueltos = detalle.filter((d) => d?.reintegrado)
  const sinDevolver = detalle.filter((d) => !d?.reintegrado && d?.motivo !== 'aparatos_sin_creditos')
  const conCreditos = canceladas - aparatos.length

  const lineas = [`${horarios}${reservas}. El historial queda.`]
  if (conCreditos > 0) lineas.push(`Crédito devuelto a ${devueltos.length} de ${conCreditos}.`)
  const grupos = []
  if (devueltos.length > 0) grupos.push({ titulo: `Devueltos (${devueltos.length})`, items: devueltos.map((d) => d.mensaje_admin) })
  if (sinDevolver.length > 0) grupos.push({ titulo: `NO devueltos (${sinDevolver.length})`, items: sinDevolver.map((d) => d.mensaje_admin) })
  if (aparatos.length > 0) grupos.push({ titulo: `Aparatos, no usa créditos (${aparatos.length})`, items: aparatos.map((d) => d.mensaje_admin) })

  return { toast, detalle: { lineas, grupos } }
}

// Los mensajes de la función (RAISE, código P0001) ya están escritos para
// Seba. Cualquier otro error es técnico: se loguea y se muestra un texto fijo.
export function mensajeErrorGuardarDisciplina(error) {
  if (error?.code === 'P0001' && error?.message) return error.message
  return 'No se pudo guardar la disciplina. Revisá la conexión y volvé a intentar.'
}
