import { describe, it, expect } from 'vitest'
import {
  armarPedidoGuardarDisciplina,
  mensajeErrorGuardarDisciplina,
  resumenGuardarDisciplina,
  textoConfirmacionSacar,
  validarDisciplina,
} from '../../utils/guardarDisciplina'

const FORM = { name: ' CrossFit ', description: '  ', kind: 'credits', default_capacity: ' 20 ', is_active: true, show_in_agenda: false }

describe('armarPedidoGuardarDisciplina (Tanda ES-0)', () => {
  it('editar: manda los datos sin kind, las franjas que quedan y los ids que se sacan', () => {
    const franjas = [
      { id: 'c1', dias: [1, 3], horaInicio: '18:00', horaFin: '19:00' },
      { id: 'c2', dias: [2], horaInicio: '20:00', horaFin: '21:00', sacar: true },
      { id: null, dias: [6], horaInicio: '10:00', horaFin: '11:00' },
    ]
    expect(armarPedidoGuardarDisciplina({ disciplinaId: 'disc-1', form: FORM, franjas })).toEqual({
      p_discipline_id: 'disc-1',
      p_datos: { name: 'CrossFit', description: null, default_capacity: '20', is_active: true, show_in_agenda: false },
      p_franjas: [
        { id: 'c1', dias: [1, 3], hora_inicio: '18:00', hora_fin: '19:00' },
        { id: null, dias: [6], hora_inicio: '10:00', hora_fin: '11:00' },
      ],
      p_sacar: ['c2'],
    })
  })

  it('crear: manda el tipo; cupo vacío va como null', () => {
    const pedido = armarPedidoGuardarDisciplina({ form: { ...FORM, kind: 'membership', default_capacity: '' }, franjas: [] })
    expect(pedido.p_discipline_id).toBeNull()
    expect(pedido.p_datos).toMatchObject({ kind: 'membership', default_capacity: null })
    expect(pedido.p_franjas).toEqual([])
    expect(pedido.p_sacar).toEqual([])
  })

  it('una franja nueva marcada para sacar no se manda (no existe en la base)', () => {
    const pedido = armarPedidoGuardarDisciplina({
      disciplinaId: 'disc-1',
      form: FORM,
      franjas: [{ id: null, dias: [1], horaInicio: '09:00', horaFin: '10:00', sacar: true }],
    })
    expect(pedido.p_franjas).toEqual([])
    expect(pedido.p_sacar).toEqual([])
  })
})

describe('validarDisciplina', () => {
  it('mismos mensajes que el formulario de siempre', () => {
    expect(validarDisciplina({ ...FORM, name: '  ' }, [])).toBe('El nombre es obligatorio.')
    expect(validarDisciplina(FORM, [{ id: null, dias: [], horaInicio: '09:00', horaFin: '10:00' }])).toBe(
      'Cada franja horaria necesita al menos un día seleccionado.',
    )
    expect(validarDisciplina(FORM, [{ id: null, dias: [1], horaInicio: '', horaFin: '10:00' }])).toBe(
      'Completá la hora de inicio y fin de cada franja horaria.',
    )
    expect(validarDisciplina(FORM, [{ id: null, dias: [1], horaInicio: '09:00', horaFin: '10:00' }])).toBeNull()
  })

  it('una franja marcada para sacar no se valida (se va igual)', () => {
    expect(validarDisciplina(FORM, [{ id: 'c1', dias: [], horaInicio: '', horaFin: '', sacar: true }])).toBeNull()
  })
})

describe('textoConfirmacionSacar', () => {
  const franja = { id: 'c1', dias: [1, 3, 5], hora_inicio: '18:00', hora_fin: '19:00' }

  it('un horario con reservas: cuántas se cancelan, que se devuelve el crédito y que no hay aviso', () => {
    const texto = textoConfirmacionSacar({ franjas_a_sacar: [franja], reservas_a_cancelar: 3, reservas_de_ayer: 0 })
    expect(texto.titulo).toBe('Vas a sacar este horario:')
    expect(texto.horarios).toEqual(['Lun, Mié, Vie — 18:00 a 19:00 hs'])
    expect(texto.lineas[0]).toContain('quedan en el historial')
    expect(texto.lineas[1]).toBe(
      'Hay 3 reservas de clases que todavía no empezaron: se cancelan y se devuelve el crédito, igual que al cancelar una clase del día. A los socios no les llega ningún aviso.',
    )
    expect(texto.lineas).toHaveLength(2)
    expect(texto.boton).toBe('Sacar y cancelar 3 reservas')
  })

  it('una sola reserva, en singular', () => {
    const texto = textoConfirmacionSacar({ franjas_a_sacar: [franja], reservas_a_cancelar: 1, reservas_de_ayer: 0 })
    expect(texto.lineas[1]).toContain('Hay 1 reserva de una clase que todavía no empezó: se cancela')
    expect(texto.lineas[1]).toContain('Al socio no le llega ningún aviso.')
    expect(texto.boton).toBe('Sacar y cancelar 1 reserva')
  })

  it('sin reservas futuras y con reservas de ayer: avisa lo de "Ayer" en Clases', () => {
    const texto = textoConfirmacionSacar({
      franjas_a_sacar: [franja, { ...franja, id: 'c2', dias: [6], hora_inicio: '10:00', hora_fin: '11:00' }],
      reservas_a_cancelar: 0,
      reservas_de_ayer: 2,
    })
    expect(texto.titulo).toBe('Vas a sacar estos 2 horarios:')
    expect(texto.horarios).toEqual(['Lun, Mié, Vie — 18:00 a 19:00 hs', 'Sáb — 10:00 a 11:00 hs'])
    expect(texto.lineas[1]).toBe('No hay reservas de clases que todavía no empezaron.')
    expect(texto.lineas[2]).toBe(
      'Ayer tuvieron 2 reservas: después de sacarlos, esos horarios ya no aparecen en "Ayer" de Clases. Si te falta marcar la asistencia, hacelo antes.',
    )
    expect(texto.boton).toBe('Sacar y guardar')
  })
})

describe('resumenGuardarDisciplina', () => {
  it('sin horarios sacados: el toast de siempre, sin detalle', () => {
    expect(resumenGuardarDisciplina({ franjas_sacadas: 0 }, { esEdicion: true })).toEqual({ toast: 'Disciplina actualizada', detalle: null })
    expect(resumenGuardarDisciplina({ franjas_sacadas: 0 }, { esEdicion: false })).toEqual({ toast: 'Disciplina creada', detalle: null })
  })

  it('horario sacado sin reservas: solo el toast', () => {
    expect(resumenGuardarDisciplina({ franjas_sacadas: 2, reservas_canceladas: 0 }, { esEdicion: true })).toEqual({
      toast: 'Disciplina actualizada. Se sacaron 2 horarios.',
      detalle: null,
    })
  })

  it('con reservas canceladas: qué pasó con cada crédito (devueltos, NO devueltos y Aparatos aparte)', () => {
    const resumen = resumenGuardarDisciplina(
      {
        franjas_sacadas: 1,
        reservas_canceladas: 3,
        detalle: [
          { reintegrado: true, motivo: 'reintegrado', mensaje_admin: 'Ana: crédito devuelto (vence el 26/12/2026).' },
          { reintegrado: false, motivo: 'pago_anulado', mensaje_admin: 'Juan: NO se devolvió el crédito, era de un pago anulado.' },
          { reintegrado: false, motivo: 'aparatos_sin_creditos', mensaje_admin: 'Eva: Aparatos no usa créditos.' },
        ],
      },
      { esEdicion: true },
    )
    expect(resumen.toast).toBe('Disciplina actualizada. Se sacó 1 horario y se cancelaron 3 reservas.')
    expect(resumen.detalle.lineas).toEqual(['Se sacó 1 horario y se cancelaron 3 reservas. El historial queda.', 'Crédito devuelto a 1 de 2.'])
    expect(resumen.detalle.grupos).toEqual([
      { titulo: 'Devueltos (1)', items: ['Ana: crédito devuelto (vence el 26/12/2026).'] },
      { titulo: 'NO devueltos (1)', items: ['Juan: NO se devolvió el crédito, era de un pago anulado.'] },
      { titulo: 'Aparatos, no usa créditos (1)', items: ['Eva: Aparatos no usa créditos.'] },
    ])
  })

  it('una sola reserva cancelada, en singular', () => {
    const resumen = resumenGuardarDisciplina(
      { franjas_sacadas: 1, reservas_canceladas: 1, detalle: [{ reintegrado: true, mensaje_admin: 'Ana: crédito devuelto.' }] },
      { esEdicion: true },
    )
    expect(resumen.toast).toBe('Disciplina actualizada. Se sacó 1 horario y se canceló 1 reserva.')
  })
})

describe('mensajeErrorGuardarDisciplina', () => {
  it('los mensajes de la función (P0001) se muestran tal cual', () => {
    expect(mensajeErrorGuardarDisciplina({ code: 'P0001', message: 'Ya existe una disciplina con ese nombre.' })).toBe(
      'Ya existe una disciplina con ese nombre.',
    )
  })

  it('un error técnico no se muestra: texto fijo en castellano', () => {
    const fijo = 'No se pudo guardar la disciplina. Revisá la conexión y volvé a intentar.'
    expect(mensajeErrorGuardarDisciplina({ code: 'PGRST301', message: 'JWT expired' })).toBe(fijo)
    expect(mensajeErrorGuardarDisciplina({ message: 'TypeError: Failed to fetch' })).toBe(fijo)
    expect(mensajeErrorGuardarDisciplina(null)).toBe(fijo)
  })
})
