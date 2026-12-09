import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest'
import { render, screen, fireEvent, waitFor } from '@testing-library/react'

vi.mock('../../lib/supabaseClient', () => ({
  supabase: { from: vi.fn(), rpc: vi.fn(), functions: { invoke: vi.fn() } },
}))

// Créditos falso: lo único que importa acá es qué le avisa al modal
// (onPendientesChange) y si el modal le pide marcar las filas en rojo. El
// componente real se prueba en CreditosEditablesSocioPsc.test.jsx.
vi.mock('../../components/CreditosEditablesSocio', () => ({
  default: function CreditosFalso({ onPendientesChange, marcarPendientes }) {
    return (
      <div data-testid="creditos-falso" data-marcar={String(marcarPendientes)}>
        <button
          type="button"
          onClick={() =>
            onPendientesChange([
              { clave: 'agregar', texto: 'CrossFit: 10 créditos sin agregar. Tocá «Agregar» o «Cancelar» en esa fila.' },
            ])
          }
        >
          simular fila a medias
        </button>
        <button type="button" onClick={() => onPendientesChange([])}>
          simular confirmado
        </button>
      </div>
    )
  },
}))
vi.mock('../../components/FichaSocioHistorial', () => ({ default: () => null }))

import { supabase } from '../../lib/supabaseClient'
import NuevoSocioModal from '../../components/NuevoSocioModal'

const DISCIPLINAS = [
  { id: 'd-crossfit', name: 'CrossFit', kind: 'credits' },
  { id: 'd-kickstrike', name: 'Kickstrike', kind: 'credits' },
  { id: 'd-aparatos', name: 'Aparatos', kind: 'membership' },
]

// Caso Leo Ortiz (video de Seba): pagó Aparatos sin cuenta; en la app no tiene nada activo.
const LEO = {
  id: 901,
  nombre: 'Leo',
  apellido: 'Ortiz',
  dni: '30111333',
  email: 'leo@test.com',
  telefono: '2610000000',
  plan: ['Aparatos'],
  fechaVencimiento: '2027-01-02',
  aparatosVigenteReal: false,
  creditosPwaPorDisciplina: [],
}

const FILA_AVISO_LEO = {
  socioId: 901,
  nombre: 'Leo',
  apellido: 'Ortiz',
  dni: '30111333',
  plan: ['Aparatos'],
  creditosFicha: 0,
  fechaVencimientoFicha: '2027-01-02',
  ultimoPago: '2026-12-02',
}

const TEXTO_LEO = 'CrossFit: 10 créditos sin agregar. Tocá «Agregar» o «Cancelar» en esa fila.'

let cambiosEnviados
function mockearBase({ errorUpdate = null } = {}) {
  cambiosEnviados = null
  supabase.rpc.mockResolvedValue({ data: null, error: null })
  supabase.from.mockImplementation((tabla) => {
    if (tabla === 'socios') {
      return {
        update: (cambios) => {
          cambiosEnviados = cambios
          return {
            eq: () => ({
              select: () => Promise.resolve(errorUpdate ? { data: null, error: errorUpdate } : { data: [{ id: 901 }], error: null }),
            }),
          }
        },
      }
    }
    if (tabla === 'profiles') {
      return { select: () => ({ eq: () => ({ maybeSingle: () => Promise.resolve({ data: { id: 'user-1' }, error: null }) }) }) }
    }
    throw new Error(`tabla no mockeada: ${tabla}`)
  })
}

function renderModal(props = {}) {
  const onClose = vi.fn()
  const onSaved = vi.fn()
  const utils = render(
    <NuevoSocioModal socio={LEO} disciplinasActivas={DISCIPLINAS} onClose={onClose} onSaved={onSaved} {...props} />,
  )
  return { ...utils, onClose, onSaved }
}

describe('NuevoSocioModal -- Tanda PSC (parte 1): no se cierra con algo sin confirmar en Créditos', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    mockearBase()
  })
  afterEach(() => vi.restoreAllMocks())

  it('caso Leo: «Guardar» con la fila a medias no escribe nada, avisa en rojo y marca la fila; al confirmarla, guarda y cierra', async () => {
    const { onClose, onSaved } = renderModal()
    expect(screen.getByTestId('creditos-falso').dataset.marcar).toBe('false')

    fireEvent.click(screen.getByText('simular fila a medias'))
    fireEvent.change(screen.getByLabelText('Teléfono'), { target: { value: '2619999999' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    const aviso = screen.getByTestId('creditos-sin-confirmar')
    expect(aviso.textContent).toContain('No se guardó nada. En Créditos quedó algo sin confirmar:')
    expect(aviso.textContent).toContain(TEXTO_LEO)
    expect(screen.getByTestId('creditos-falso').dataset.marcar).toBe('true')
    expect(supabase.from).not.toHaveBeenCalled()
    expect(supabase.rpc).not.toHaveBeenCalled()
    expect(onClose).not.toHaveBeenCalled()

    // Seba toca «Agregar» en la fila: el aviso se va solo y Guardar ya guarda.
    fireEvent.click(screen.getByText('simular confirmado'))
    expect(screen.queryByTestId('creditos-sin-confirmar')).toBeNull()
    expect(screen.getByTestId('creditos-falso').dataset.marcar).toBe('false')
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))
    await waitFor(() => expect(onClose).toHaveBeenCalled())
    expect(onSaved).toHaveBeenCalled()
    expect(cambiosEnviados).toMatchObject({ telefono: '2619999999' })
  })

  it('«Cancelar» y la X tampoco cierran: "No se cerró."', () => {
    const { onClose } = renderModal()
    fireEvent.click(screen.getByText('simular fila a medias'))

    fireEvent.click(screen.getByRole('button', { name: 'Cancelar' }))
    expect(onClose).not.toHaveBeenCalled()
    expect(screen.getByTestId('creditos-sin-confirmar').textContent).toContain('No se cerró. En Créditos quedó algo sin confirmar:')

    fireEvent.click(screen.getByRole('button', { name: 'Cerrar' }))
    expect(onClose).not.toHaveBeenCalled()
  })

  it('sin nada pendiente, «Cancelar» y la X cierran como siempre', () => {
    const { onClose } = renderModal()
    fireEvent.click(screen.getByRole('button', { name: 'Cancelar' }))
    fireEvent.click(screen.getByRole('button', { name: 'Cerrar' }))
    expect(onClose).toHaveBeenCalledTimes(2)
    expect(screen.queryByTestId('creditos-sin-confirmar')).toBeNull()
  })

  it('el aviso en rojo no aparece mientras se tipea: solo después de intentar cerrar', () => {
    renderModal()
    fireEvent.click(screen.getByText('simular fila a medias'))
    expect(screen.queryByTestId('creditos-sin-confirmar')).toBeNull()
    expect(screen.getByTestId('creditos-falso').dataset.marcar).toBe('false')
  })

  it('«Editar este socio» (DNI repetido) tampoco se va a la otra ficha', async () => {
    mockearBase({ errorUpdate: { message: 'duplicate key value violates unique constraint "socios_dni_key"' } })
    const onEditarSocioExistente = vi.fn()
    const otro = { id: 5, nombre: 'Otro', apellido: 'Socio', dni: '30111222' }
    renderModal({
      // Sin DNI: cambiarlo no pasa por la cuenta de la app (Tanda CD).
      socio: { ...LEO, dni: null },
      onBuscarSocioPorDni: () => otro,
      onEditarSocioExistente,
    })

    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '30111222' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))
    const boton = await screen.findByRole('button', { name: 'Editar este socio' })

    fireEvent.click(screen.getByText('simular fila a medias'))
    fireEvent.click(boton)
    expect(onEditarSocioExistente).not.toHaveBeenCalled()
    expect(screen.getByTestId('creditos-sin-confirmar')).toBeTruthy()

    fireEvent.click(screen.getByText('simular confirmado'))
    fireEvent.click(boton)
    expect(onEditarSocioExistente).toHaveBeenCalledWith(otro)
  })
})

describe('NuevoSocioModal -- Tanda PSC (parte 2): «Guardar» en edición no escribe `plan` salvo que se destilde algo', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    mockearBase()
  })
  afterEach(() => vi.restoreAllMocks())

  it('caso Enrique: pagó sin cuenta (nada activo en la app) y «Guardar» sin tocar nada -- `plan` no viaja (antes quedaba [])', async () => {
    const { onClose } = renderModal()
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))
    await waitFor(() => expect(onClose).toHaveBeenCalled())
    expect(cambiosEnviados).not.toBeNull()
    expect('plan' in cambiosEnviados).toBe(false)
  })

  it('destildar una disciplina activa -- `plan` sí viaja: lo activo menos lo destildado', async () => {
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    const socio = {
      ...LEO,
      plan: ['Boxeo'],
      creditosPwaPorDisciplina: [
        { disciplineId: 'd-crossfit', disciplineName: 'CrossFit', remainingCredits: 12 },
        { disciplineId: 'd-kickstrike', disciplineName: 'Kickstrike', remainingCredits: 4 },
      ],
    }
    const { onClose } = renderModal({ socio })

    fireEvent.click(screen.getByRole('checkbox', { name: 'CrossFit' }))
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await waitFor(() => expect(onClose).toHaveBeenCalled())
    expect(supabase.rpc).toHaveBeenCalledWith('admin_quitar_disciplina_socio', { p_user_id: 'user-1', p_discipline_id: 'd-crossfit' })
    expect(cambiosEnviados.plan).toEqual(['Kickstrike'])
  })
})

describe('NuevoSocioModal -- Tanda PSC (parte 4): "Lo que pagó según la ficha"', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    mockearBase()
  })

  const recuadro = () => screen.queryByTestId('pago-segun-ficha')

  it('caso Leo: figura en el aviso -- dice qué pagó y hasta cuándo, y cómo dejar esa fecha', () => {
    renderModal({ pendienteDeCargar: FILA_AVISO_LEO })
    expect(screen.getByText('Lo que pagó según la ficha: Aparatos · hasta el 02/01/2027')).toBeTruthy()
    expect(
      screen.getByText('Cargá eso abajo, en Créditos. Si queda con otra fecha, cambiala a 02/01/2027 con el lápiz de «Vencimiento del plan».'),
    ).toBeTruthy()
    expect(screen.queryByText(/Listo: ya no figura/)).toBeNull()
  })

  it('con créditos en la ficha los suma al texto', () => {
    renderModal({ pendienteDeCargar: { ...FILA_AVISO_LEO, plan: ['CrossFit'], creditosFicha: 10 } })
    expect(screen.getByText('Lo que pagó según la ficha: CrossFit · 10 créditos · hasta el 02/01/2027')).toBeTruthy()
  })

  it('caso Enrique: sin plan en la ficha -- pide preguntarle al socio', () => {
    renderModal({
      pendienteDeCargar: { ...FILA_AVISO_LEO, nombre: 'Enrique', apellido: 'Vazquez', plan: [], fechaVencimientoFicha: '2027-01-07' },
    })
    expect(screen.getByText('La ficha no dice qué pagó (sin plan) · hasta el 07/01/2027.')).toBeTruthy()
    expect(screen.getByText('Preguntale al socio qué pagó antes de cargar.')).toBeTruthy()
    expect(screen.queryByText(/Lo que pagó según la ficha/)).toBeNull()
  })

  it('D5: al dejar de figurar sigue el recuadro (para llevar la fecha) y aparece la línea verde', () => {
    const { rerender, onClose, onSaved } = renderModal({ pendienteDeCargar: FILA_AVISO_LEO })
    const props = { socio: LEO, disciplinasActivas: DISCIPLINAS, onClose, onSaved }

    // Mientras se vuelve a calcular la lista (o si dio error): no se sabe, no se dice "Listo".
    rerender(<NuevoSocioModal {...props} pendienteDeCargar={undefined} />)
    expect(recuadro()).toBeTruthy()
    expect(screen.queryByText(/Listo: ya no figura/)).toBeNull()

    rerender(<NuevoSocioModal {...props} pendienteDeCargar={null} />)
    expect(screen.getByText('Lo que pagó según la ficha: Aparatos · hasta el 02/01/2027')).toBeTruthy()
    expect(screen.getByRole('status').textContent).toBe('Listo: ya no figura en «Pagos sin cargar en la app».')
  })

  it('si no figura al abrir, no hay recuadro', () => {
    renderModal({ pendienteDeCargar: null })
    expect(recuadro()).toBeNull()
  })

  it('si la lista estaba cargando al abrir y llega con el socio, aparece', () => {
    const { rerender, onClose, onSaved } = renderModal({ pendienteDeCargar: undefined })
    expect(recuadro()).toBeNull()
    rerender(
      <NuevoSocioModal socio={LEO} disciplinasActivas={DISCIPLINAS} onClose={onClose} onSaved={onSaved} pendienteDeCargar={FILA_AVISO_LEO} />,
    )
    expect(recuadro()).toBeTruthy()
  })

  it('en el alta (Nuevo Socio) nunca hay recuadro', () => {
    render(<NuevoSocioModal onClose={vi.fn()} onSaved={vi.fn()} pendienteDeCargar={FILA_AVISO_LEO} />)
    expect(recuadro()).toBeNull()
  })
})
