import { describe, it, expect, vi, beforeEach } from 'vitest'
import { render, screen, fireEvent, waitFor } from '@testing-library/react'

vi.mock('../../lib/supabaseClient', () => ({
  supabase: { from: vi.fn(), rpc: vi.fn() },
}))

import { supabase } from '../../lib/supabaseClient'
import DisciplinaModal from '../../components/DisciplinaModal'

const mockedFrom = supabase.from
const mockedRpc = supabase.rpc

function makeChain(result) {
  const chain = {}
  const self = () => chain
  ;['select', 'eq', 'is', 'order', 'update', 'insert'].forEach((metodo) => {
    chain[metodo] = vi.fn(self)
  })
  chain.then = (resolve, reject) => Promise.resolve(result).then(resolve, reject)
  return chain
}

// Switch "Mostrar en la Agenda de reservas de la PWA" (checklist punto 2) --
// desactivarlo es para pases libres como Aparatos, que no tienen turnos
// reales que reservar.
describe('DisciplinaModal -- switch de visibilidad en la Agenda (show_in_agenda)', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    mockedFrom.mockImplementation((tabla) => {
      if (tabla === 'classes') return makeChain({ data: [], error: null })
      throw new Error(`tabla inesperada: ${tabla}`)
    })
  })

  it('nueva disciplina: el checkbox arranca tildado (visible en la Agenda por defecto)', () => {
    render(<DisciplinaModal onClose={vi.fn()} onSaved={vi.fn()} />)
    expect(screen.getByRole('checkbox', { name: /Mostrar en la Agenda de reservas de la PWA/ }).checked).toBe(true)
  })

  it('editar una disciplina con show_in_agenda=false: el checkbox arranca destildado', () => {
    const disciplina = { id: 'disc-1', name: 'Aparatos', kind: 'membership', is_active: true, show_in_agenda: false }
    render(<DisciplinaModal disciplina={disciplina} onClose={vi.fn()} onSaved={vi.fn()} />)
    expect(screen.getByRole('checkbox', { name: /Mostrar en la Agenda de reservas de la PWA/ }).checked).toBe(false)
  })

  it('destildar el switch y guardar manda show_in_agenda:false a admin_guardar_disciplina (un solo paso)', async () => {
    const disciplina = { id: 'disc-1', name: 'Aparatos', kind: 'membership', is_active: true, show_in_agenda: true }
    mockedRpc.mockResolvedValue({ data: { aplicado: true, franjas_sacadas: 0 }, error: null })
    const onSaved = vi.fn()
    const onClose = vi.fn()

    render(<DisciplinaModal disciplina={disciplina} onClose={onClose} onSaved={onSaved} />)
    await waitFor(() => expect(screen.getByRole('button', { name: 'Guardar' })).not.toBeDisabled())
    fireEvent.click(screen.getByRole('checkbox', { name: /Mostrar en la Agenda de reservas de la PWA/ }))
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await waitFor(() => expect(onClose).toHaveBeenCalled())
    expect(mockedRpc).toHaveBeenCalledTimes(1)
    expect(mockedRpc).toHaveBeenCalledWith(
      'admin_guardar_disciplina',
      expect.objectContaining({
        p_discipline_id: 'disc-1',
        p_aplicar: true,
        p_reservas_confirmadas: 0,
        p_datos: expect.objectContaining({ show_in_agenda: false }),
      }),
    )
    // El tipo no se manda al editar (solo se elige al crear).
    expect(mockedRpc.mock.calls[0][1].p_datos).not.toHaveProperty('kind')
    expect(onSaved).toHaveBeenCalledWith('Disciplina actualizada')
  })
})

// Tanda ES-0 -- el tacho ya no borra la clase: la marca, y al guardar se
// confirma con lo que devuelve la función en modo "revisar".
describe('DisciplinaModal -- sacar un horario sin perder historial (Tanda ES-0)', () => {
  const DISCIPLINA = { id: 'disc-1', name: 'CrossFit', kind: 'credits', is_active: true, show_in_agenda: true }
  const CLASES = [
    { id: 'c1', days_of_week: [1, 3], start_time: '18:00:00', end_time: '19:00:00' },
    // Ya sacado antes (como la "Kick"): no es una franja de la disciplina.
    { id: 'c-vieja', days_of_week: [], start_time: '07:00:00', end_time: '08:00:00' },
  ]
  const REVISION = {
    aplicado: false,
    discipline_id: 'disc-1',
    franjas_a_sacar: [{ id: 'c1', dias: [1, 3], hora_inicio: '18:00', hora_fin: '19:00' }],
    reservas_a_cancelar: 2,
    reservas_de_ayer: 1,
  }

  let onSaved
  let onClose

  beforeEach(() => {
    vi.clearAllMocks()
    onSaved = vi.fn()
    onClose = vi.fn()
    mockedFrom.mockImplementation((tabla) => {
      if (tabla === 'classes') return makeChain({ data: CLASES, error: null })
      throw new Error(`tabla inesperada: ${tabla}`)
    })
  })

  async function abrir() {
    render(<DisciplinaModal disciplina={DISCIPLINA} onClose={onClose} onSaved={onSaved} />)
    await screen.findByText('Franja 1')
  }

  it('no muestra los horarios ya sacados (sin días)', async () => {
    await abrir()
    expect(screen.getByLabelText('Desde')).toHaveValue('18:00')
    expect(screen.queryByText('Franja 2')).toBeNull()
  })

  it('el tacho solo marca: no toca la base y se puede deshacer', async () => {
    await abrir()
    fireEvent.click(screen.getByRole('button', { name: 'Sacar franja 1' }))

    expect(screen.getByText(/Se saca al guardar/)).toBeInTheDocument()
    expect(screen.getByText(/Franja 1 · Lun, Mié — 18:00 a 19:00 hs/)).toBeInTheDocument()
    expect(mockedRpc).not.toHaveBeenCalled()
    expect(mockedFrom).toHaveBeenCalledTimes(1) // solo la carga de horarios

    fireEvent.click(screen.getByRole('button', { name: 'Deshacer: no sacar la franja 1' }))
    expect(screen.queryByText(/Se saca al guardar/)).toBeNull()
    expect(screen.getByLabelText('Desde')).toHaveValue('18:00')
  })

  it('una franja nueva todavía sin guardar se quita directo', async () => {
    await abrir()
    fireEvent.click(screen.getByText('Agregar franja horaria'))
    expect(screen.getByText('Franja 2')).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Quitar franja 2' }))
    expect(screen.queryByText('Franja 2')).toBeNull()
    expect(screen.queryByText(/Se saca al guardar/)).toBeNull()
  })

  it('guardar con un horario sacado: primero revisa, pide confirmar y guarda con las reservas confirmadas', async () => {
    mockedRpc.mockResolvedValueOnce({ data: REVISION, error: null }).mockResolvedValueOnce({
      data: {
        aplicado: true,
        franjas_sacadas: 1,
        reservas_canceladas: 2,
        detalle: [
          { reintegrado: true, motivo: 'reintegrado', mensaje_admin: 'Ana Pérez: crédito devuelto (vence el 26/12/2026).' },
          { reintegrado: false, motivo: 'pago_anulado', mensaje_admin: 'Juan Gómez: NO se devolvió el crédito, era de un pago anulado.' },
        ],
      },
      error: null,
    })
    await abrir()
    fireEvent.click(screen.getByRole('button', { name: 'Sacar franja 1' }))
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    // 1) Revisar: no escribe nada.
    await screen.findByText('Vas a sacar este horario:')
    expect(mockedRpc).toHaveBeenNthCalledWith(
      1,
      'admin_guardar_disciplina',
      expect.objectContaining({ p_discipline_id: 'disc-1', p_franjas: [], p_sacar: ['c1'], p_aplicar: false }),
    )
    expect(screen.getByText('Lun, Mié — 18:00 a 19:00 hs')).toBeInTheDocument()
    expect(screen.getByText(/Hay 2 reservas de clases que todavía no empezaron/)).toBeInTheDocument()
    expect(screen.getByText(/A los socios no les llega ningún aviso/)).toBeInTheDocument()
    expect(screen.getByText(/Ayer tuvo 1 reserva/)).toBeInTheDocument()
    expect(onSaved).not.toHaveBeenCalled()

    // 2) Confirmar: guarda diciendo cuántas reservas vio Seba.
    fireEvent.click(screen.getByRole('button', { name: 'Sacar y cancelar 2 reservas' }))
    await screen.findByText('Listo: horario sacado')
    expect(mockedRpc).toHaveBeenNthCalledWith(
      2,
      'admin_guardar_disciplina',
      expect.objectContaining({ p_sacar: ['c1'], p_aplicar: true, p_reservas_confirmadas: 2 }),
    )
    expect(onSaved).toHaveBeenCalledWith('Disciplina actualizada. Se sacó 1 horario y se cancelaron 2 reservas.')
    expect(screen.getByText('Crédito devuelto a 1 de 2.')).toBeInTheDocument()
    expect(screen.getByText('Ana Pérez: crédito devuelto (vence el 26/12/2026).')).toBeInTheDocument()
    expect(screen.getByText('Juan Gómez: NO se devolvió el crédito, era de un pago anulado.')).toBeInTheDocument()

    // La ventana queda hasta "Entendido".
    expect(onClose).not.toHaveBeenCalled()
    fireEvent.click(screen.getByRole('button', { name: 'Entendido' }))
    expect(onClose).toHaveBeenCalled()
  })

  it('sin reservas para cancelar: confirma y cierra con el toast', async () => {
    mockedRpc
      .mockResolvedValueOnce({ data: { ...REVISION, reservas_a_cancelar: 0, reservas_de_ayer: 0 }, error: null })
      .mockResolvedValueOnce({ data: { aplicado: true, franjas_sacadas: 1, reservas_canceladas: 0, detalle: [] }, error: null })
    await abrir()
    fireEvent.click(screen.getByRole('button', { name: 'Sacar franja 1' }))
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))
    await screen.findByText('No hay reservas de clases que todavía no empezaron.')

    fireEvent.click(screen.getByRole('button', { name: 'Sacar y guardar' }))
    await waitFor(() => expect(onClose).toHaveBeenCalled())
    expect(mockedRpc.mock.calls[1][1]).toMatchObject({ p_aplicar: true, p_reservas_confirmadas: 0 })
    expect(onSaved).toHaveBeenCalledWith('Disciplina actualizada. Se sacó 1 horario.')
  })

  it('"Volver" cierra la confirmación sin guardar; tocar algo también la anula', async () => {
    mockedRpc.mockResolvedValue({ data: REVISION, error: null })
    await abrir()
    fireEvent.click(screen.getByRole('button', { name: 'Sacar franja 1' }))
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))
    await screen.findByText('Vas a sacar este horario:')

    fireEvent.click(screen.getByRole('button', { name: 'Volver' }))
    expect(screen.queryByText('Vas a sacar este horario:')).toBeNull()
    expect(mockedRpc).toHaveBeenCalledTimes(1)

    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))
    await screen.findByText('Vas a sacar este horario:')
    fireEvent.change(screen.getByLabelText('Nombre'), { target: { value: 'CrossFit 2' } })
    expect(screen.queryByText('Vas a sacar este horario:')).toBeNull()
    expect(onSaved).not.toHaveBeenCalled()
  })

  it('si se anotó alguien más mientras tanto: muestra el mensaje y vuelve a pedir Guardar', async () => {
    mockedRpc.mockResolvedValueOnce({ data: REVISION, error: null }).mockResolvedValueOnce({
      data: null,
      error: {
        code: 'P0001',
        message: 'Mientras guardabas se anotó alguien más en los horarios que sacás. Volvé a tocar Guardar para ver cuántas reservas se cancelan.',
      },
    })
    await abrir()
    fireEvent.click(screen.getByRole('button', { name: 'Sacar franja 1' }))
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))
    fireEvent.click(await screen.findByRole('button', { name: 'Sacar y cancelar 2 reservas' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('Mientras guardabas se anotó alguien más')
    expect(screen.queryByText('Vas a sacar este horario:')).toBeNull()
    expect(screen.getByRole('button', { name: 'Guardar' })).toBeInTheDocument()
    expect(onSaved).not.toHaveBeenCalled()
    expect(onClose).not.toHaveBeenCalled()
  })

  it('una regla de la base (P0001) se muestra tal cual dentro de la ventana', async () => {
    mockedRpc.mockResolvedValue({
      data: null,
      error: {
        code: 'P0001',
        message:
          'Hay reservas de hoy en adelante en los días que le sacás a una franja: 09/12 a las 18:00 (1 reserva). Cancelá primero la clase en esas fechas desde Clases (devuelve el crédito y avisa a los socios) y después sacá el día.',
      },
    })
    await abrir()
    fireEvent.click(screen.getByRole('button', { name: 'Mi' })) // le saca el miércoles a la franja
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('Hay reservas de hoy en adelante en los días que le sacás a una franja')
    expect(mockedRpc.mock.calls[0][1]).toMatchObject({
      p_franjas: [{ id: 'c1', dias: [1], hora_inicio: '18:00', hora_fin: '19:00' }],
      p_sacar: [],
      p_aplicar: true,
    })
    expect(onClose).not.toHaveBeenCalled()
  })

  it('un error técnico no se muestra: texto en castellano', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {})
    mockedRpc.mockResolvedValue({ data: null, error: { code: 'PGRST301', message: 'JWT expired' } })
    await abrir()
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('No se pudo guardar la disciplina. Revisá la conexión y volvé a intentar.')
    expect(screen.queryByText(/JWT expired/)).toBeNull()
  })

  it('si no se pudieron cargar los horarios, avisa y no deja guardar', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {})
    mockedFrom.mockImplementation(() => makeChain({ data: null, error: { message: 'timeout' } }))
    render(<DisciplinaModal disciplina={DISCIPLINA} onClose={onClose} onSaved={onSaved} />)

    await screen.findByText('No se pudieron cargar los horarios de esta disciplina. Cerrá la ventana y volvé a abrirla.')
    expect(screen.getByRole('button', { name: 'Guardar' })).toBeDisabled()
  })
})
