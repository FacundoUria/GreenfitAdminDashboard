import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest'

vi.mock('../../lib/supabaseClient', () => ({
  supabase: { functions: { invoke: vi.fn() } },
}))

import { supabase } from '../../lib/supabaseClient'
import {
  cambiarDniConCuenta,
  textoConfirmarCambioDni,
  textoDniCambiado,
  TEXTO_DNI_OCUPADO,
  TEXTO_CAMBIO_DNI_SIN_RESPUESTA,
} from '../../utils/cambioDni'

// Como el FunctionsHttpError de supabase-js: `context` es la Response.
function errorHttp(status, cuerpo) {
  return {
    name: 'FunctionsHttpError',
    message: 'Edge Function returned a non-2xx status code',
    context: {
      status,
      json: () => (cuerpo instanceof Error ? Promise.reject(cuerpo) : Promise.resolve(cuerpo)),
    },
  }
}

describe('Tanda CD -- cambiarDniConCuenta (panel -> admin-cambiar-dni)', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    vi.spyOn(console, 'error').mockImplementation(() => {})
  })
  afterEach(() => vi.restoreAllMocks())

  it('textos tal cual los pidió Facundo', () => {
    expect(textoConfirmarCambioDni('Florencia Carrascosa')).toBe(
      'Vas a cambiar el usuario de la app de Florencia Carrascosa. Va a entrar con el DNI nuevo.',
    )
    expect(TEXTO_DNI_OCUPADO).toBe('Ese DNI ya tiene una cuenta. Avisale a Facundo.')
  })

  it('manda socioId, dniNuevo y reiniciarClave a admin-cambiar-dni y devuelve ok', async () => {
    supabase.functions.invoke.mockResolvedValue({ data: { ok: true, dniNuevo: '30111222', claveReiniciada: true }, error: null })
    const r = await cambiarDniConCuenta({ socioId: 473, dniNuevo: '30111222', reiniciarClave: true })
    expect(supabase.functions.invoke).toHaveBeenCalledWith('admin-cambiar-dni', {
      body: { socioId: 473, dniNuevo: '30111222', reiniciarClave: true },
    })
    expect(r).toEqual({ ok: true, dniNuevo: '30111222', claveReiniciada: true, aviso: null })
  })

  it('ok sin dniNuevo en la respuesta -> dniNuevo null (el modal usa el que mandó)', async () => {
    supabase.functions.invoke.mockResolvedValue({ data: { ok: true, claveReiniciada: true }, error: null })
    const r = await cambiarDniConCuenta({ socioId: 473, dniNuevo: '30111222', reiniciarClave: true })
    expect(r).toEqual({ ok: true, dniNuevo: null, claveReiniciada: true, aviso: null })
  })

  it('casilla destildada -> reiniciarClave false', async () => {
    supabase.functions.invoke.mockResolvedValue({ data: { ok: true, claveReiniciada: false }, error: null })
    await cambiarDniConCuenta({ socioId: 473, dniNuevo: '30111222', reiniciarClave: false })
    expect(supabase.functions.invoke.mock.calls[0][1].body.reiniciarClave).toBe(false)
  })

  it('ok pero sin poder reiniciar la clave -> devuelve el aviso', async () => {
    supabase.functions.invoke.mockResolvedValue({
      data: { ok: true, dniNuevo: '30111222', claveReiniciada: false, aviso: 'El DNI se cambió, pero no se pudo reiniciar la clave.' },
      error: null,
    })
    const r = await cambiarDniConCuenta({ socioId: 473, dniNuevo: '30111222', reiniciarClave: true })
    expect(r).toEqual({
      ok: true,
      dniNuevo: '30111222',
      claveReiniciada: false,
      aviso: 'El DNI se cambió, pero no se pudo reiniciar la clave.',
    })
  })

  it('409 DNI ocupado -> el mensaje de la función tal cual', async () => {
    supabase.functions.invoke.mockResolvedValue({
      data: null,
      error: errorHttp(409, { ok: false, error: TEXTO_DNI_OCUPADO, motivo: 'dni_en_otra_ficha', estado: 'sin_cambios' }),
    })
    const r = await cambiarDniConCuenta({ socioId: 473, dniNuevo: '30111222', reiniciarClave: true })
    expect(r).toEqual({ ok: false, error: TEXTO_DNI_OCUPADO, estado: 'sin_cambios' })
  })

  it('403 de requireAdmin ({ error }) -> el mensaje tal cual', async () => {
    supabase.functions.invoke.mockResolvedValue({
      data: null,
      error: errorHttp(403, { error: 'Esta acción requiere permisos de administrador.' }),
    })
    const r = await cambiarDniConCuenta({ socioId: 473, dniNuevo: '30111222', reiniciarClave: true })
    expect(r).toEqual({ ok: false, error: 'Esta acción requiere permisos de administrador.', estado: null })
  })

  it('error HTTP sin cuerpo legible -> "no se pudo confirmar", estado desconocido', async () => {
    supabase.functions.invoke.mockResolvedValue({ data: null, error: errorHttp(502, new Error('no es JSON')) })
    const r = await cambiarDniConCuenta({ socioId: 473, dniNuevo: '30111222', reiniciarClave: true })
    expect(r).toEqual({ ok: false, error: TEXTO_CAMBIO_DNI_SIN_RESPUESTA, estado: 'desconocido' })
  })

  it('sin conexión (FunctionsFetchError, sin context) -> "no se pudo confirmar"', async () => {
    supabase.functions.invoke.mockResolvedValue({ data: null, error: { name: 'FunctionsFetchError', message: 'Failed to fetch' } })
    const r = await cambiarDniConCuenta({ socioId: 473, dniNuevo: '30111222', reiniciarClave: true })
    expect(r).toEqual({ ok: false, error: TEXTO_CAMBIO_DNI_SIN_RESPUESTA, estado: 'desconocido' })
  })

  it('invoke lanza -> "no se pudo confirmar" (nunca lanza para afuera)', async () => {
    supabase.functions.invoke.mockRejectedValue(new Error('boom'))
    const r = await cambiarDniConCuenta({ socioId: 473, dniNuevo: '30111222', reiniciarClave: true })
    expect(r).toEqual({ ok: false, error: TEXTO_CAMBIO_DNI_SIN_RESPUESTA, estado: 'desconocido' })
  })

  it('2xx sin ok -> no se da por hecho', async () => {
    supabase.functions.invoke.mockResolvedValue({ data: { algo: 1 }, error: null })
    const r = await cambiarDniConCuenta({ socioId: 473, dniNuevo: '30111222', reiniciarClave: true })
    expect(r.ok).toBe(false)
    expect(r.estado).toBe('desconocido')
  })

  it('confirmación adentro del modal, tal cual la pidió Facundo, según la clave', () => {
    expect(textoDniCambiado({ dniViejo: '30111221', dniNuevo: '30111222', claveReiniciada: true })).toBe(
      '✓ DNI cambiado de 30111221 a 30111222. Avisale al socio: entra con DNI 30111222 y clave 30111222.',
    )
    expect(textoDniCambiado({ dniViejo: '30111221', dniNuevo: '30111222', claveReiniciada: false })).toBe(
      '✓ DNI cambiado. Avisale al socio: ahora entra con DNI 30111222 y su misma clave de siempre.',
    )
  })
})
