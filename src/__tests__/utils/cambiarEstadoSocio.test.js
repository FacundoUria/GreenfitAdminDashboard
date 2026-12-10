import { describe, it, expect, vi, beforeEach } from 'vitest'

vi.mock('../../lib/supabaseClient', () => ({
  supabase: { from: vi.fn(), rpc: vi.fn() },
}))

import { supabase } from '../../lib/supabaseClient'
import {
  cambiarEstadoSocio,
  errorCambioEstado,
  errorRevisarBaja,
  reservasQueNoEmpezaron,
  resumenCambioEstado,
  revisarBaja,
  textoConfirmarCambioEstado,
} from '../../utils/cambiarEstadoSocio'

const SOCIO = { id: 7, nombre: 'Ana', apellido: 'Prueba', dni: '30111444', activo: true }

// 10/12/2026 18:00 en Argentina (21:00 UTC).
const AHORA = new Date('2026-12-10T21:00:00.000Z')

function cadena(resultados) {
  const llamadas = []
  supabase.from.mockImplementation((tabla) => {
    const filtros = []
    const chain = {
      select: vi.fn(() => chain),
      eq: vi.fn((col, val) => {
        filtros.push(`${col}=${val}`)
        return chain
      }),
      gte: vi.fn((col, val) => {
        filtros.push(`${col}>=${val}`)
        return chain
      }),
      maybeSingle: vi.fn(() => Promise.resolve(resultados[tabla])),
      then: (resolve, reject) => Promise.resolve(resultados[tabla]).then(resolve, reject),
    }
    llamadas.push({ tabla, filtros })
    return chain
  })
  return llamadas
}

describe('reservasQueNoEmpezaron (Tanda ES-1)', () => {
  it('cuenta solo las clases que todavía no empezaron, en hora de Argentina', () => {
    const reservas = [
      { id: 1, booking_date: '2026-12-10', classes: { start_time: '17:00:00' } }, // empezó a las 17 (ya pasó)
      { id: 2, booking_date: '2026-12-10', classes: { start_time: '18:00:00' } }, // empieza justo ahora: ya no cuenta
      { id: 3, booking_date: '2026-12-10', classes: { start_time: '19:00:00' } },
      { id: 4, booking_date: '2026-12-11', classes: [{ start_time: '08:00:00' }] }, // embed como lista
      { id: 5, booking_date: '2026-12-12', classes: null }, // sin clase: no se cuenta
    ]
    expect(reservasQueNoEmpezaron(reservas, AHORA).map((r) => r.id)).toEqual([3, 4])
  })

  it('a las 22:00 de Argentina (ya es mañana en UTC) una clase de hoy a las 23:00 todavía cuenta', () => {
    const tarde = new Date('2026-12-11T01:00:00.000Z') // 10/12 22:00 Argentina
    const reservas = [{ id: 1, booking_date: '2026-12-10', classes: { start_time: '23:00:00' } }]
    expect(reservasQueNoEmpezaron(reservas, tarde)).toHaveLength(1)
  })

  it('sin reservas devuelve lista vacía', () => {
    expect(reservasQueNoEmpezaron(null, AHORA)).toEqual([])
  })
})

describe('revisarBaja (Tanda ES-1)', () => {
  beforeEach(() => vi.clearAllMocks())

  it('busca la cuenta por DNI y cuenta las reservas desde hoy (Argentina) que no empezaron', async () => {
    const llamadas = cadena({
      profiles: { data: { id: 'user-1' }, error: null },
      bookings: {
        data: [
          { id: 1, booking_date: '2026-12-10', classes: { start_time: '08:00:00' } },
          { id: 2, booking_date: '2026-12-10', classes: { start_time: '20:00:00' } },
          { id: 3, booking_date: '2026-12-15', classes: { start_time: '09:00:00' } },
        ],
        error: null,
      },
    })

    expect(await revisarBaja(SOCIO, AHORA)).toEqual({ tieneCuenta: true, reservas: 2 })
    expect(llamadas).toEqual([
      { tabla: 'profiles', filtros: ['dni=30111444'] },
      { tabla: 'bookings', filtros: ['user_id=user-1', 'booking_date>=2026-12-10'] },
    ])
  })

  it('sin cuenta (o sin DNI) no lee reservas', async () => {
    const llamadas = cadena({ profiles: { data: null, error: null } })
    expect(await revisarBaja(SOCIO, AHORA)).toEqual({ tieneCuenta: false, reservas: 0 })
    expect(llamadas.map((l) => l.tabla)).toEqual(['profiles'])

    supabase.from.mockClear()
    expect(await revisarBaja({ ...SOCIO, dni: null }, AHORA)).toEqual({ tieneCuenta: false, reservas: 0 })
    expect(supabase.from).not.toHaveBeenCalled()
  })

  it('si falla la búsqueda de la cuenta o la lectura de reservas, LANZA (no es "0 reservas")', async () => {
    cadena({ profiles: { data: null, error: { message: 'timeout' } } })
    await expect(revisarBaja(SOCIO, AHORA)).rejects.toThrow('timeout')

    cadena({ profiles: { data: { id: 'user-1' }, error: null }, bookings: { data: null, error: { message: 'permiso' } } })
    await expect(revisarBaja(SOCIO, AHORA)).rejects.toThrow('permiso')
  })
})

describe('textoConfirmarCambioEstado (Tanda ES-1)', () => {
  it('baja con reservas: dice cuántas se cancelan, que se devuelve el crédito y que no le llega aviso', () => {
    const texto = textoConfirmarCambioEstado(SOCIO, { activo: false, revision: { tieneCuenta: true, reservas: 2 } })
    expect(texto).toContain('¿Confirmás dar de baja a Ana Prueba?')
    expect(texto).toContain('Se van a cancelar 2 reservas de clases que todavía no empezaron')
    expect(texto).toContain('se devuelven los créditos')
    expect(texto).toContain('Al socio no le llega ningún aviso.')
    expect(texto).toContain('Sus créditos se conservan.')
  })

  it('baja con 1 reserva: en singular', () => {
    const texto = textoConfirmarCambioEstado(SOCIO, { activo: false, revision: { tieneCuenta: true, reservas: 1 } })
    expect(texto).toContain('Se va a cancelar 1 reserva de una clase que todavía no empezó y se devuelve el crédito')
  })

  it('baja sin reservas y baja sin cuenta', () => {
    expect(textoConfirmarCambioEstado(SOCIO, { activo: false, revision: { tieneCuenta: true, reservas: 0 } })).toContain(
      'No tiene reservas de clases que todavía no empezaron.',
    )
    expect(textoConfirmarCambioEstado(SOCIO, { activo: false, revision: { tieneCuenta: false, reservas: 0 } })).toBe(
      '¿Confirmás dar de baja a Ana Prueba?\nNo tiene cuenta en la app: solo cambia la ficha.',
    )
  })

  it('reactivar: avisa que las reservas canceladas no vuelven', () => {
    const texto = textoConfirmarCambioEstado(SOCIO, { activo: true })
    expect(texto).toContain('¿Confirmás reactivar a Ana Prueba?')
    expect(texto).toContain('Las reservas que se cancelaron en la baja no vuelven.')
  })
})

describe('errorCambioEstado: traductor de errores (Tanda ES-1)', () => {
  it('un RAISE de la función (P0001) se muestra tal cual', () => {
    const error = { code: 'P0001', message: 'Ese socio ya no existe. Actualizá la página.' }
    expect(errorCambioEstado(error, { activo: false })).toEqual({
      titulo: 'No se dio de baja',
      mensaje: 'Ese socio ya no existe. Actualizá la página.',
    })
    expect(errorCambioEstado(error, { activo: true }).titulo).toBe('No se reactivó')
  })

  it('un choque con otro cambio (deadlock, serialización, lock): no se cambió nada, volver a intentar', () => {
    for (const code of ['40P01', '40001', '55P03']) {
      expect(errorCambioEstado({ code, message: 'deadlock detected' }, { activo: false }).mensaje).toBe(
        'Otro cambio se cruzó con este en el mismo momento. No se cambió nada: volvé a intentar.',
      )
    }
  })

  it('la función no existe en la base (PGRST202): avisar a Facundo', () => {
    expect(errorCambioEstado({ code: 'PGRST202', message: 'Could not find the function' }, { activo: true }).mensaje).toBe(
      'Falta una actualización de la base para reactivar socios. No se cambió nada. Avisale a Facundo.',
    )
  })

  it('sin código (falla de red): no se sabe si se aplicó', () => {
    const r = errorCambioEstado({ code: '', message: 'TypeError: Failed to fetch' }, { activo: false })
    expect(r.titulo).toBe('No se pudo confirmar el cambio')
    expect(r.mensaje).toContain('no se sabe si se pudo dar de baja al socio')
    expect(errorCambioEstado(new Error('boom'), { activo: false }).titulo).toBe('No se pudo confirmar el cambio')
  })

  it('cualquier otro error técnico: texto fijo, nunca el mensaje en inglés ni "revisá la consola"', () => {
    const r = errorCambioEstado({ code: '42501', message: 'permission denied for function' }, { activo: false })
    expect(r.mensaje).toBe('No se pudo dar de baja al socio. No se cambió nada. Volvé a intentar y, si sigue, avisale a Facundo.')
    expect(r.mensaje).not.toMatch(/consola|permission/i)
  })

  it('errorRevisarBaja: no se llamó a la función, no se cambió nada', () => {
    expect(errorRevisarBaja(SOCIO)).toEqual({
      titulo: 'No se dio de baja',
      mensaje: 'No se pudieron revisar las reservas de Ana Prueba antes de darlo de baja. Revisá la conexión y volvé a intentar. No se cambió nada.',
    })
  })
})

describe('cambiarEstadoSocio (Tanda ES-1)', () => {
  beforeEach(() => vi.clearAllMocks())

  it('llama a admin_cambiar_estado_socio y devuelve su respuesta', async () => {
    supabase.rpc.mockResolvedValue({ data: { activo: false }, error: null })
    expect(await cambiarEstadoSocio(7, false)).toEqual({ activo: false })
    expect(supabase.rpc).toHaveBeenCalledWith('admin_cambiar_estado_socio', { p_socio_id: 7, p_activo: false })
  })

  it('relanza el error tal cual (con su código) para el traductor', async () => {
    const error = { code: 'P0001', message: 'Esta acción requiere permisos de administrador.' }
    supabase.rpc.mockResolvedValue({ data: null, error })
    await expect(cambiarEstadoSocio(7, true)).rejects.toBe(error)
  })
})

describe('resumenCambioEstado (Tanda ES-1)', () => {
  const BAJA = { activo: false, tenia_cuenta: true, ficha_cambio: true, cuenta_cambio: true, no_devueltos: [], detalle: [] }

  it('baja con reservas canceladas: aviso "Se cancelaron 2 reservas; se devolvieron 2 créditos."', () => {
    const r = resumenCambioEstado({ ...BAJA, reservas_canceladas: 2, creditos_devueltos: 2 })
    expect(r).toEqual({ aviso: { titulo: 'Socio dado de baja', mensaje: 'Se cancelaron 2 reservas; se devolvieron 2 créditos.', lista: null } })
  })

  it('en singular, con Aparatos y con lo que no se devolvió', () => {
    const r = resumenCambioEstado({
      ...BAJA,
      reservas_canceladas: 3,
      creditos_devueltos: 1,
      detalle: [{ reintegrado: true }, { reintegrado: false, motivo: 'aparatos_sin_creditos' }, { reintegrado: false }],
      no_devueltos: ['CrossFit 12/12 19:00: el crédito ya estaba vencido'],
    })
    expect(r.aviso.mensaje).toBe('Se cancelaron 3 reservas; se devolvió 1 crédito. 1 era de Aparatos, que no usa créditos.')
    expect(r.aviso.lista).toEqual({ titulo: 'No se devolvió (1 reserva):', items: ['CrossFit 12/12 19:00: el crédito ya estaba vencido'] })

    expect(resumenCambioEstado({ ...BAJA, reservas_canceladas: 1, creditos_devueltos: 0 }).aviso.mensaje).toBe(
      'Se canceló 1 reserva; se devolvieron 0 créditos.',
    )
  })

  it('baja sin reservas, sin cuenta o que no cambió nada: toast', () => {
    expect(resumenCambioEstado({ ...BAJA, reservas_canceladas: 0, creditos_devueltos: 0 })).toEqual({
      toast: 'Socio dado de baja. No tenía reservas de clases que todavía no empezaron.',
    })
    expect(resumenCambioEstado({ ...BAJA, tenia_cuenta: false, cuenta_cambio: false, reservas_canceladas: 0 })).toEqual({
      toast: 'Socio dado de baja (no tiene cuenta en la app: solo cambió la ficha).',
    })
    expect(resumenCambioEstado({ ...BAJA, ficha_cambio: false, cuenta_cambio: false, reservas_canceladas: 0 })).toEqual({
      toast: 'Ya estaba dado de baja: no se cambió nada.',
    })
  })

  it('reactivar: toast, con o sin cuenta, o "ya estaba activo"', () => {
    const REACT = { activo: true, tenia_cuenta: true, ficha_cambio: true, cuenta_cambio: true, reservas_canceladas: 0 }
    expect(resumenCambioEstado(REACT)).toEqual({ toast: 'Socio reactivado' })
    expect(resumenCambioEstado({ ...REACT, tenia_cuenta: false, cuenta_cambio: false })).toEqual({
      toast: 'Socio reactivado (no tiene cuenta en la app: solo cambió la ficha).',
    })
    expect(resumenCambioEstado({ ...REACT, ficha_cambio: false, cuenta_cambio: false })).toEqual({
      toast: 'Ya estaba activo: no se cambió nada.',
    })
  })
})
