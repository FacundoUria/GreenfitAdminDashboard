import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest'
import { render, screen, waitFor, fireEvent } from '@testing-library/react'

vi.mock('../../utils/fichaSocioPwa', () => ({
  resolverUserIdPorDni: vi.fn(),
  fetchCreditosPorDisciplina: vi.fn(),
  fetchMembresiasVigentesPorDni: vi.fn(),
}))

vi.mock('../../utils/creditosPwa', () => ({
  fijarCreditosDisciplina: vi.fn(),
  ajustarCreditoDisciplina: vi.fn(),
  agregarAparatosSocio: vi.fn(),
  editarFechaVencimientoSocio: vi.fn(),
}))

import { resolverUserIdPorDni, fetchCreditosPorDisciplina, fetchMembresiasVigentesPorDni } from '../../utils/fichaSocioPwa'
import {
  fijarCreditosDisciplina,
  ajustarCreditoDisciplina,
  agregarAparatosSocio,
  editarFechaVencimientoSocio,
} from '../../utils/creditosPwa'
import CreditosEditablesSocio from '../../components/CreditosEditablesSocio'

// Tanda PSC (parte 1) -- el editor de Créditos le avisa al modal qué quedó sin
// confirmar, Enter hace la acción de SU fila (nunca manda el form de Editar
// Socio) y un número tipeado sin su «Guardar» no se borra al guardar otra fila.

const DNI = '44537978'
const DISCIPLINAS = [
  { id: 'd-crossfit', name: 'CrossFit', kind: 'credits' },
  { id: 'd-boxeo', name: 'Boxeo', kind: 'credits' },
  { id: 'd-aparatos', name: 'Aparatos', kind: 'membership' },
]
const SOCIO = { id: 's1', dni: DNI, nombre: 'Leo', apellido: 'Ortiz', plan: ['Aparatos'], aparatosVigenteReal: false }

const lote = (disciplineId, disciplineName, remainingCredits, expiresAt = '2026-11-05T12:00:00.000Z') => ({
  disciplineId,
  disciplineName,
  remainingCredits,
  lotes: [{ id: `l-${disciplineId}`, remainingCredits, expiresAt }],
})

function mockearCarga({ entradas = [], aparatos = null } = {}) {
  resolverUserIdPorDni.mockResolvedValue('user-1')
  fetchCreditosPorDisciplina.mockResolvedValue(new Map([[DNI, entradas]]))
  const disciplinasPorDni = new Map()
  if (aparatos) disciplinasPorDni.set(DNI, [{ disciplineId: 'd-aparatos', disciplineName: 'Aparatos', expiresAt: aparatos }])
  fetchMembresiasVigentesPorDni.mockResolvedValue({ vigentePorDni: new Map([[DNI, Boolean(aparatos)]]), disciplinasPorDni })
}

const ultimoAviso = (onPendientesChange) => onPendientesChange.mock.calls.at(-1)?.[0]

describe('CreditosEditablesSocio -- Tanda PSC: lo que quedó sin confirmar', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    vi.spyOn(window, 'alert').mockImplementation(() => {})
    fijarCreditosDisciplina.mockResolvedValue(undefined)
    ajustarCreditoDisciplina.mockResolvedValue(undefined)
    agregarAparatosSocio.mockResolvedValue(undefined)
    editarFechaVencimientoSocio.mockResolvedValue(1)
    // "Hoy" fijo (25/10/2026, 12:00 en Argentina): el editor de fecha acepta de hoy a hoy + 1 año.
    vi.useFakeTimers({ toFake: ['Date'] })
    vi.setSystemTime(new Date('2026-10-25T15:00:00Z'))
  })

  afterEach(() => {
    vi.useRealTimers()
    vi.restoreAllMocks()
  })

  it('caso Leo: la fila «Agregar» con CrossFit y 10 se avisa; al cancelarla, la lista vuelve a quedar vacía', async () => {
    mockearCarga()
    const onPendientesChange = vi.fn()
    render(<CreditosEditablesSocio socio={SOCIO} disciplinasActivas={DISCIPLINAS} onPendientesChange={onPendientesChange} />)

    fireEvent.click(await screen.findByRole('button', { name: /Agregar disciplina/ }))
    expect(ultimoAviso(onPendientesChange)).toEqual([]) // abierta y vacía: nada que perder
    fireEvent.change(screen.getByLabelText('Disciplina a agregar'), { target: { value: 'd-crossfit' } })
    fireEvent.change(screen.getByLabelText('Créditos a agregar'), { target: { value: '10' } })

    await waitFor(() =>
      expect(ultimoAviso(onPendientesChange)).toEqual([
        { clave: 'agregar', texto: 'CrossFit: 10 créditos sin agregar. Tocá «Agregar» o «Cancelar» en esa fila.' },
      ]),
    )

    fireEvent.click(screen.getByRole('button', { name: 'Cancelar' }))
    await waitFor(() => expect(ultimoAviso(onPendientesChange)).toEqual([]))
    expect(fijarCreditosDisciplina).not.toHaveBeenCalled()
  })

  it('no avisa de nuevo si la lista no cambió (no hay vueltas de más con el modal)', async () => {
    mockearCarga({ entradas: [lote('d-crossfit', 'CrossFit', 10)] })
    const onPendientesChange = vi.fn()
    const { rerender } = render(
      <CreditosEditablesSocio socio={SOCIO} disciplinasActivas={DISCIPLINAS} onPendientesChange={onPendientesChange} />,
    )
    await screen.findByText('CrossFit')
    const llamadas = onPendientesChange.mock.calls.length
    rerender(<CreditosEditablesSocio socio={SOCIO} disciplinasActivas={DISCIPLINAS} onPendientesChange={onPendientesChange} />)
    expect(onPendientesChange.mock.calls.length).toBe(llamadas)
  })

  it('Enter en «Créditos a agregar» hace «Agregar» y no manda el form de afuera', async () => {
    mockearCarga()
    const onSubmit = vi.fn((e) => e.preventDefault())
    const onPendientesChange = vi.fn()
    render(
      <form onSubmit={onSubmit}>
        <CreditosEditablesSocio socio={SOCIO} disciplinasActivas={DISCIPLINAS} onPendientesChange={onPendientesChange} />
      </form>,
    )

    fireEvent.click(await screen.findByRole('button', { name: /Agregar disciplina/ }))
    fireEvent.change(screen.getByLabelText('Disciplina a agregar'), { target: { value: 'd-crossfit' } })
    const cantidad = screen.getByLabelText('Créditos a agregar')
    fireEvent.change(cantidad, { target: { value: '10' } })

    // fireEvent devuelve false si el evento quedó con preventDefault.
    expect(fireEvent.keyDown(cantidad, { key: 'Enter' })).toBe(false)
    await waitFor(() => expect(fijarCreditosDisciplina).toHaveBeenCalledWith('user-1', 'd-crossfit', 10))
    expect(onSubmit).not.toHaveBeenCalled()
    await waitFor(() => expect(ultimoAviso(onPendientesChange)).toEqual([]))
  })

  it('otra tecla en «Créditos a agregar» no hace nada', async () => {
    mockearCarga()
    render(<CreditosEditablesSocio socio={SOCIO} disciplinasActivas={DISCIPLINAS} />)
    fireEvent.click(await screen.findByRole('button', { name: /Agregar disciplina/ }))
    const cantidad = screen.getByLabelText('Créditos a agregar')
    expect(fireEvent.keyDown(cantidad, { key: 'a' })).toBe(true)
    expect(fijarCreditosDisciplina).not.toHaveBeenCalled()
  })

  it('Enter en el número de una fila hace SU «Guardar» (con la confirmación de siempre)', async () => {
    mockearCarga({ entradas: [lote('d-crossfit', 'CrossFit', 10)] })
    render(<CreditosEditablesSocio socio={SOCIO} disciplinasActivas={DISCIPLINAS} />)

    const input = await screen.findByLabelText('Créditos de CrossFit')
    fireEvent.change(input, { target: { value: '8' } })
    expect(fireEvent.keyDown(input, { key: 'Enter' })).toBe(false)

    expect(window.confirm).toHaveBeenCalledWith('¿Confirmás modificar los créditos de CrossFit a 8?')
    await waitFor(() => expect(fijarCreditosDisciplina).toHaveBeenCalledWith('user-1', 'd-crossfit', 8))
  })

  it('Enter en la fecha nueva hace «Guardar fecha»', async () => {
    mockearCarga({ entradas: [lote('d-crossfit', 'CrossFit', 10)] })
    render(<CreditosEditablesSocio socio={SOCIO} disciplinasActivas={DISCIPLINAS} />)

    await screen.findByText('CrossFit')
    fireEvent.click(screen.getByRole('button', { name: 'Editar vencimiento del plan' }))
    const input = screen.getByLabelText('Nueva fecha de vencimiento del plan')
    fireEvent.change(input, { target: { value: '2027-01-02' } })
    expect(fireEvent.keyDown(input, { key: 'Enter' })).toBe(false)

    await waitFor(() => expect(editarFechaVencimientoSocio).toHaveBeenCalledWith('user-1', '2027-01-02'))
  })

  it('número y fecha sin confirmar se avisan; al volver atrás, ya no', async () => {
    mockearCarga({ entradas: [lote('d-crossfit', 'CrossFit', 10), lote('d-boxeo', 'Boxeo', 6)] })
    const onPendientesChange = vi.fn()
    render(<CreditosEditablesSocio socio={SOCIO} disciplinasActivas={DISCIPLINAS} onPendientesChange={onPendientesChange} />)

    fireEvent.change(await screen.findByLabelText('Créditos de Boxeo'), { target: { value: '8' } })
    fireEvent.click(screen.getByRole('button', { name: 'Editar vencimiento del plan' }))
    fireEvent.change(screen.getByLabelText('Nueva fecha de vencimiento del plan'), { target: { value: '2027-01-15' } })

    await waitFor(() =>
      expect(ultimoAviso(onPendientesChange).map((p) => p.texto)).toEqual([
        'Vencimiento del plan: elegiste 15/01/2027 sin «Guardar fecha». Tocá «Guardar fecha» o «Cancelar».',
        'Boxeo: pusiste 8 (tiene 6) sin tocar su «Guardar». Tocá «Guardar» o volvé a 6.',
      ]),
    )

    fireEvent.change(screen.getByLabelText('Créditos de Boxeo'), { target: { value: '6' } })
    fireEvent.click(screen.getByRole('button', { name: 'Cancelar' }))
    await waitFor(() => expect(ultimoAviso(onPendientesChange)).toEqual([]))
  })

  it('un número tipeado en otra fila sin su «Guardar» NO se borra al ajustar otra (antes se pisaba sin aviso)', async () => {
    mockearCarga({ entradas: [lote('d-crossfit', 'CrossFit', 10), lote('d-boxeo', 'Boxeo', 6)] })
    const onPendientesChange = vi.fn()
    render(<CreditosEditablesSocio socio={SOCIO} disciplinasActivas={DISCIPLINAS} onPendientesChange={onPendientesChange} />)

    fireEvent.change(await screen.findByLabelText('Créditos de Boxeo'), { target: { value: '8' } })
    // +1 en CrossFit: guarda y vuelve a leer todo.
    mockearCarga({ entradas: [lote('d-crossfit', 'CrossFit', 11), lote('d-boxeo', 'Boxeo', 6)] })
    fireEvent.click(screen.getByTitle('Sumar 1 crédito a CrossFit'))

    await waitFor(() => expect(screen.getByLabelText('Créditos de CrossFit').value).toBe('11'))
    expect(screen.getByLabelText('Créditos de Boxeo').value).toBe('8')
    expect(ultimoAviso(onPendientesChange).map((p) => p.clave)).toEqual(['fila:d-boxeo'])
  })

  it('al guardar una fila, su número vuelve a ser el saldo real y deja de avisarse', async () => {
    mockearCarga({ entradas: [lote('d-boxeo', 'Boxeo', 6)] })
    const onPendientesChange = vi.fn()
    render(<CreditosEditablesSocio socio={SOCIO} disciplinasActivas={DISCIPLINAS} onPendientesChange={onPendientesChange} />)

    fireEvent.change(await screen.findByLabelText('Créditos de Boxeo'), { target: { value: '8' } })
    mockearCarga({ entradas: [lote('d-boxeo', 'Boxeo', 8)] })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await waitFor(() => expect(fijarCreditosDisciplina).toHaveBeenCalledWith('user-1', 'd-boxeo', 8))
    await waitFor(() => expect(ultimoAviso(onPendientesChange)).toEqual([]))
    expect(screen.getByLabelText('Créditos de Boxeo').value).toBe('8')
  })

  it('marcarPendientes pone en rojo solo la fila que quedó a medias', async () => {
    mockearCarga({ entradas: [lote('d-boxeo', 'Boxeo', 6)] })
    render(<CreditosEditablesSocio socio={SOCIO} disciplinasActivas={DISCIPLINAS} marcarPendientes />)

    fireEvent.click(await screen.findByRole('button', { name: /Agregar disciplina/ }))
    fireEvent.change(screen.getByLabelText('Disciplina a agregar'), { target: { value: 'd-crossfit' } })
    fireEvent.change(screen.getByLabelText('Créditos a agregar'), { target: { value: '10' } })

    expect(screen.getByTestId('fila-agregar-disciplina').className).toContain('border-red-500/70')
    const filaBoxeo = screen.getByLabelText('Créditos de Boxeo').parentElement
    expect(filaBoxeo.className).not.toContain('border-red-500/70')
  })

  it('«Agregar Aparatos» vuelve a leer: aparece «Vencimiento del plan» con el lápiz en el mismo modal', async () => {
    mockearCarga()
    render(<CreditosEditablesSocio socio={SOCIO} disciplinasActivas={DISCIPLINAS} />)

    const boton = await screen.findByRole('button', { name: /Agregar Aparatos/ })
    expect(screen.queryByText('Vencimiento del plan:')).toBeNull()
    mockearCarga({ aparatos: '2026-11-24T12:00:00.000Z' })
    fireEvent.click(boton)

    await waitFor(() => expect(agregarAparatosSocio).toHaveBeenCalledWith('user-1'))
    expect(await screen.findByText('Vencimiento del plan:')).toBeTruthy()
    expect(screen.getByRole('button', { name: 'Editar vencimiento del plan' })).toBeTruthy()
    expect(screen.queryByRole('button', { name: /Agregar Aparatos/ })).toBeNull()
  })

  it('con la sección en error no se avisa nada (si no, el modal no se podría cerrar)', async () => {
    resolverUserIdPorDni.mockResolvedValue('user-1')
    fetchCreditosPorDisciplina.mockRejectedValue(new Error('se cortó la conexión'))
    fetchMembresiasVigentesPorDni.mockResolvedValue({ vigentePorDni: new Map(), disciplinasPorDni: new Map() })
    const onPendientesChange = vi.fn()
    render(<CreditosEditablesSocio socio={SOCIO} disciplinasActivas={DISCIPLINAS} onPendientesChange={onPendientesChange} />)

    await screen.findByText('se cortó la conexión')
    expect(ultimoAviso(onPendientesChange)).toEqual([])
  })
})
