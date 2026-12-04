import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest'
import { render, screen, fireEvent, waitFor } from '@testing-library/react'

vi.mock('../../lib/supabaseClient', () => ({
  supabase: { from: vi.fn(), rpc: vi.fn(), functions: { invoke: vi.fn() } },
}))

import { supabase } from '../../lib/supabaseClient'
import NuevoSocioModal from '../../components/NuevoSocioModal'

// BUG CRÍTICO (2026-08-07): el formulario de "Nuevo Socio" arrancaba con
// 'Pase Libre' YA TILDADO (PLANES_DISPONIBLES[0]) -- si el staff cargaba un
// socio de Kickstrike/CrossFit sin destildarlo a mano, el socio quedaba con
// un plan extra que nunca pidió ('Pase Libre'), que además termina
// sincronizando un balance de Aparatos en la PWA (ver el comentario de
// formInicial() en NuevoSocioModal.jsx). Ninguna disciplina debe empezar
// pre-seleccionada -- el staff elige cada actividad real a mano. Esto es
// SOLO de alta -- en edición los checkboxes ya no son libremente
// tildables, ver el describe de más abajo.
describe('NuevoSocioModal -- ningún plan arranca pre-tildado en el ALTA (fix del bug de disciplinas fantasma)', () => {
  it('alta nueva: todos los checkboxes de Planes/Actividades arrancan sin marcar', () => {
    render(<NuevoSocioModal onClose={vi.fn()} onSaved={vi.fn()} />)
    const checkboxes = screen.getAllByRole('checkbox')
    expect(checkboxes.length).toBeGreaterThan(0)
    expect(checkboxes.every((cb) => !cb.checked)).toBe(true)
  })
})

// FIX (checkboxes "reflejan la realidad", caso real Valentina Ramon): los
// checkboxes de Planes/Actividades en Editar Socio dejaron de leer
// socio.plan (un campo editado a mano, desincronizado de la realidad --
// Valentina figuraba con CrossFit activo sin tenerlo tildado). Ahora se
// calculan en vivo: tildado = tiene un lote de créditos activo, o es
// Aparatos con fecha_vencimiento en el futuro. Una disciplina sin nada
// activo se muestra destildada Y DESHABILITADA (tildarla acá no acredita
// nada); la única acción posible es destildar una activa, que la saca del
// socio (con confirmación) vía admin_quitar_disciplina_socio.
describe('NuevoSocioModal -- edición: los checkboxes reflejan lo que el socio tiene activo HOY (fix Valentina Ramon)', () => {
  const DISCIPLINAS_ACTIVAS = [
    { id: 'd-crossfit', name: 'CrossFit', kind: 'credits' },
    { id: 'd-boxeo', name: 'Boxeo', kind: 'credits' },
    { id: 'd-kickstrike', name: 'Kickstrike', kind: 'credits' },
    { id: 'd-aparatos', name: 'Aparatos', kind: 'membership' },
  ]

  // Caso real del ticket: CrossFit y Kickstrike activos, Aparatos no --
  // plan (texto legacy) queda deliberadamente desalineado, para probar que
  // ya no se lee para nada.
  const SOCIO_CROSSFIT_KICKSTRIKE = {
    id: 's-edicion-1',
    nombre: 'Facundo',
    apellido: 'Uria',
    dni: '44537978',
    email: 'facu@test.com',
    telefono: '',
    plan: ['Boxeo'],
    fechaVencimiento: null,
    creditosPwaPorDisciplina: [
      { disciplineId: 'd-crossfit', disciplineName: 'CrossFit', remainingCredits: 12 },
      { disciplineId: 'd-kickstrike', disciplineName: 'Kickstrike', remainingCredits: 12 },
    ],
  }

  beforeEach(() => {
    vi.clearAllMocks()
    supabase.from.mockReset()
  })

  it('CrossFit+Kickstrike activos, Aparatos no -- los checkboxes muestran exactamente eso, Aparatos deshabilitado', () => {
    render(
      <NuevoSocioModal socio={SOCIO_CROSSFIT_KICKSTRIKE} disciplinasActivas={DISCIPLINAS_ACTIVAS} onClose={vi.fn()} onSaved={vi.fn()} />,
    )

    const crossfit = screen.getByRole('checkbox', { name: 'CrossFit' })
    const kickstrike = screen.getByRole('checkbox', { name: 'Kickstrike' })
    const boxeo = screen.getByRole('checkbox', { name: 'Boxeo' })
    const aparatos = screen.getByRole('checkbox', { name: 'Aparatos' })

    expect(crossfit.checked).toBe(true)
    expect(crossfit.disabled).toBe(false)
    expect(kickstrike.checked).toBe(true)
    expect(kickstrike.disabled).toBe(false)
    // Boxeo está en socio.plan (texto legacy) pero SIN ningún crédito
    // activo real -- tiene que aparecer destildado y deshabilitado.
    expect(boxeo.checked).toBe(false)
    expect(boxeo.disabled).toBe(true)
    expect(aparatos.checked).toBe(false)
    expect(aparatos.disabled).toBe(true)
  })

  it('intentar tildar Boxeo (sin créditos activos) -- el checkbox está deshabilitado, clickearlo no lo tilda', () => {
    render(
      <NuevoSocioModal socio={SOCIO_CROSSFIT_KICKSTRIKE} disciplinasActivas={DISCIPLINAS_ACTIVAS} onClose={vi.fn()} onSaved={vi.fn()} />,
    )
    const boxeo = screen.getByRole('checkbox', { name: 'Boxeo' })
    expect(boxeo.disabled).toBe(true)
    fireEvent.click(boxeo)
    expect(boxeo.checked).toBe(false)
  })

  it('destildar CrossFit y confirmar -- llama a admin_quitar_disciplina_socio con su discipline_id, Kickstrike no se toca', async () => {
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    supabase.from.mockImplementation((tabla) => {
      if (tabla === 'profiles') {
        return { select: () => ({ eq: () => ({ maybeSingle: () => Promise.resolve({ data: { id: 'user-1' }, error: null }) }) }) }
      }
      if (tabla === 'socios') {
        return {
          update: () => ({
            eq: () => ({ select: () => Promise.resolve({ data: [{ id: SOCIO_CROSSFIT_KICKSTRIKE.id }], error: null }) }),
          }),
        }
      }
      throw new Error(`tabla inesperada: ${tabla}`)
    })
    supabase.rpc.mockResolvedValue({ data: null, error: null })

    render(
      <NuevoSocioModal socio={SOCIO_CROSSFIT_KICKSTRIKE} disciplinasActivas={DISCIPLINAS_ACTIVAS} onClose={vi.fn()} onSaved={vi.fn()} />,
    )

    fireEvent.click(screen.getByRole('checkbox', { name: 'CrossFit' }))
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(window.confirm).toHaveBeenCalledWith(expect.stringContaining('CrossFit'))
    expect(window.confirm).toHaveBeenCalledWith(expect.stringContaining('Perderá sus 12 créditos activos de CrossFit.'))

    await waitFor(() =>
      expect(supabase.rpc).toHaveBeenCalledWith('admin_quitar_disciplina_socio', {
        p_user_id: 'user-1',
        p_discipline_id: 'd-crossfit',
      }),
    )
    expect(supabase.rpc).not.toHaveBeenCalledWith(
      'admin_quitar_disciplina_socio',
      expect.objectContaining({ p_discipline_id: 'd-kickstrike' }),
    )
    // Sigue con el resto del guardado -- el UPDATE de socios se llega a disparar.
    await waitFor(() => expect(supabase.from).toHaveBeenCalledWith('socios'))
  })

  it('destildar CrossFit y CANCELAR la confirmación -- no cambia nada, el checkbox vuelve a tildado', () => {
    vi.spyOn(window, 'confirm').mockReturnValue(false)

    render(
      <NuevoSocioModal socio={SOCIO_CROSSFIT_KICKSTRIKE} disciplinasActivas={DISCIPLINAS_ACTIVAS} onClose={vi.fn()} onSaved={vi.fn()} />,
    )

    fireEvent.click(screen.getByRole('checkbox', { name: 'CrossFit' }))
    expect(screen.getByRole('checkbox', { name: 'CrossFit' }).checked).toBe(false)

    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(window.confirm).toHaveBeenCalled()
    expect(supabase.rpc).not.toHaveBeenCalled()
    // CreditosEditablesSocio.jsx consulta 'profiles' solo (sin credenciales)
    // apenas monta, independiente de este flujo -- lo que importa acá es
    // que el guardado real ('socios') nunca se dispara.
    expect(supabase.from).not.toHaveBeenCalledWith('socios')
    // Vuelve a mostrarse tildado -- se deshizo el destilde local.
    expect(screen.getByRole('checkbox', { name: 'CrossFit' }).checked).toBe(true)
  })

  // Caso límite real del ticket: Aparatos es lo ÚNICO activo -- destildarlo
  // deja al socio sin ninguna disciplina, y eso tiene que poder guardarse
  // igual (no es alta, "quedarse sin nada" es un resultado válido de sacar
  // la última disciplina).
  const SOCIO_SOLO_APARATOS = {
    id: 's-edicion-2',
    nombre: 'Marina',
    apellido: 'Gómez',
    dni: '30555444',
    email: 'marina@test.com',
    telefono: '',
    plan: [],
    aparatosVigenteReal: true,
    creditosPwaPorDisciplina: [],
  }

  it('destildar Aparatos (lo único activo) y confirmar -- llama a admin_quitar_disciplina_socio con su discipline_id, se apaga', async () => {
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    supabase.from.mockImplementation((tabla) => {
      if (tabla === 'profiles') {
        return { select: () => ({ eq: () => ({ maybeSingle: () => Promise.resolve({ data: { id: 'user-2' }, error: null }) }) }) }
      }
      if (tabla === 'socios') {
        return {
          update: () => ({
            eq: () => ({ select: () => Promise.resolve({ data: [{ id: SOCIO_SOLO_APARATOS.id }], error: null }) }),
          }),
        }
      }
      throw new Error(`tabla inesperada: ${tabla}`)
    })
    supabase.rpc.mockResolvedValue({ data: null, error: null })

    render(
      <NuevoSocioModal socio={SOCIO_SOLO_APARATOS} disciplinasActivas={DISCIPLINAS_ACTIVAS} onClose={vi.fn()} onSaved={vi.fn()} />,
    )

    fireEvent.click(screen.getByRole('checkbox', { name: 'Aparatos' }))
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(window.confirm).toHaveBeenCalledWith(expect.stringContaining('Perderá el acceso a Aparatos.'))
    await waitFor(() =>
      expect(supabase.rpc).toHaveBeenCalledWith('admin_quitar_disciplina_socio', {
        p_user_id: 'user-2',
        p_discipline_id: 'd-aparatos',
      }),
    )
    // No se bloquea por "seleccioná al menos un plan" -- eso es solo para el alta.
    expect(screen.queryByText('Seleccioná al menos un plan/actividad.')).toBeNull()
  })
})

// Antes, el Admin no validaba el formato de DNI en ningún lado -- un DNI mal
// tipeado se guardaba sin error visible, y como no matcheaba el mismo patrón
// que usa el trigger handle_socio_dni_upsert() en SQL, el socio quedaba con
// su ficha completa acá pero SIN cuenta de PWA, sin que nadie se enterara.
// Mismo patrón ^\d{6,10}$ que ya usa isValidDni() en la PWA (dni.ts).
describe('NuevoSocioModal -- valida el formato de DNI antes de guardar (mismo patrón que la PWA)', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    supabase.from.mockReset()
  })

  function completarCamposObligatorios() {
    fireEvent.change(screen.getByLabelText('Nombre'), { target: { value: 'Facundo' } })
    fireEvent.change(screen.getByLabelText('Apellido'), { target: { value: 'Test' } })
    fireEvent.change(screen.getByLabelText('Email'), { target: { value: 'facu@test.com' } })
  }

  it('DNI con letras: bloquea el guardado con un error claro, sin llamar a Supabase', () => {
    render(<NuevoSocioModal onClose={vi.fn()} onSaved={vi.fn()} />)
    completarCamposObligatorios()
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '30abc999' } })

    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(screen.getByText(/DNI tiene que tener entre 6 y 10 dígitos/)).toBeTruthy()
    expect(supabase.from).not.toHaveBeenCalled()
  })

  it('DNI de menos de 6 dígitos: bloquea el guardado', () => {
    render(<NuevoSocioModal onClose={vi.fn()} onSaved={vi.fn()} />)
    completarCamposObligatorios()
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '123' } })

    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(screen.getByText(/DNI tiene que tener entre 6 y 10 dígitos/)).toBeTruthy()
    expect(supabase.from).not.toHaveBeenCalled()
  })

  it('DNI de más de 10 dígitos: bloquea el guardado', () => {
    render(<NuevoSocioModal onClose={vi.fn()} onSaved={vi.fn()} />)
    completarCamposObligatorios()
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '123456789012' } })

    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(screen.getByText(/DNI tiene que tener entre 6 y 10 dígitos/)).toBeTruthy()
    expect(supabase.from).not.toHaveBeenCalled()
  })

  it('DNI válido (7 dígitos) y al menos un plan: no bloquea por el DNI -- sigue de largo hasta guardar en Supabase', () => {
    // 'socios': el alta real. 'profiles': lo consulta esperarCuentaPwa() justo
    // después del insert (espera a que el trigger on_socio_dni_upsert termine
    // de aprovisionar la cuenta de la PWA) -- sin mockear esta segunda tabla
    // también, esa llamada revienta con un TypeError asíncrono no manejado.
    supabase.from.mockImplementation((tabla) => {
      if (tabla === 'socios') {
        return { insert: () => ({ select: () => Promise.resolve({ data: [{ id: 'nuevo-1' }], error: null }) }) }
      }
      return { select: () => ({ eq: () => ({ maybeSingle: () => Promise.resolve({ data: null, error: null }) }) }) }
    })
    render(<NuevoSocioModal onClose={vi.fn()} onSaved={vi.fn()} />)
    completarCamposObligatorios()
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '3099988' } })
    fireEvent.click(screen.getByRole('checkbox', { name: 'CrossFit' }))

    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(screen.queryByText(/DNI tiene que tener entre 6 y 10 dígitos/)).toBeNull()
    expect(supabase.from).toHaveBeenCalledWith('socios')
  })
})

// Sentido inverso de la sincronización PWA -> Admin (sincronizar_telefono_a_socio,
// ProfileScreen.tsx del otro repo): si Seba edita el teléfono de un socio ya
// existente desde el panel, tiene que reflejarse en profiles.phone -- antes
// de este fix, el socio seguía viendo su teléfono viejo en su propio perfil
// de la PWA para siempre.
describe('NuevoSocioModal -- sincroniza el teléfono editado con profiles.phone (RPC sincronizar_telefono_a_profile)', () => {
  // Necesita al menos una disciplina activa real -- sin ninguna, el modal
  // de edición no tendría nada que guardar salvo en el caso explícito de
  // "sacar la última" (ver el describe de arriba), que no es lo que este
  // describe está probando.
  const socioExistente = {
    id: 's-edit-1',
    nombre: 'Marina',
    apellido: 'Gómez',
    dni: '30555444',
    email: 'marina@test.com',
    telefono: '2610000000',
    plan: ['Boxeo'],
    fechaVencimiento: null,
    creditosPwaPorDisciplina: [{ disciplineId: 'd-boxeo', disciplineName: 'Boxeo', remainingCredits: 4 }],
  }

  beforeEach(() => {
    vi.clearAllMocks()
  })

  it('editar el teléfono de un socio existente llama a sincronizar_telefono_a_profile con el DNI y el teléfono nuevo', async () => {
    supabase.from.mockReturnValue({
      update: () => ({ eq: () => ({ select: () => Promise.resolve({ data: [{ id: socioExistente.id }], error: null }) }) }),
    })
    supabase.rpc.mockResolvedValue({ data: null, error: null })

    render(<NuevoSocioModal socio={socioExistente} onClose={vi.fn()} onSaved={vi.fn()} />)
    fireEvent.change(screen.getByLabelText('Teléfono'), { target: { value: '2610009999' } })

    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await waitFor(() =>
      expect(supabase.rpc).toHaveBeenCalledWith('sincronizar_telefono_a_profile', {
        p_dni: '30555444',
        p_telefono: '2610009999',
      }),
    )
  })

  it('un alta nueva (socio recién creado) NO llama a sincronizar_telefono_a_profile -- ya le llega solo vía el trigger on_socio_dni_upsert', async () => {
    supabase.from.mockImplementation((tabla) => {
      if (tabla === 'socios') {
        return { insert: () => ({ select: () => Promise.resolve({ data: [{ id: 'nuevo-2' }], error: null }) }) }
      }
      return { select: () => ({ eq: () => ({ maybeSingle: () => Promise.resolve({ data: null, error: null }) }) }) }
    })

    render(<NuevoSocioModal onClose={vi.fn()} onSaved={vi.fn()} />)
    fireEvent.change(screen.getByLabelText('Nombre'), { target: { value: 'Nuevo' } })
    fireEvent.change(screen.getByLabelText('Apellido'), { target: { value: 'Socio' } })
    fireEvent.change(screen.getByLabelText('Email'), { target: { value: 'nuevo@test.com' } })
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '3099988' } })
    fireEvent.click(screen.getByRole('checkbox', { name: 'CrossFit' }))

    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await waitFor(() => expect(supabase.from).toHaveBeenCalledWith('socios'))
    expect(supabase.rpc).not.toHaveBeenCalledWith('sincronizar_telefono_a_profile', expect.anything())
  })

  it('si la sincronización de teléfono falla, no bloquea el guardado (best-effort, no crítico)', async () => {
    const onSaved = vi.fn()
    const onClose = vi.fn()
    supabase.from.mockReturnValue({
      update: () => ({ eq: () => ({ select: () => Promise.resolve({ data: [{ id: socioExistente.id }], error: null }) }) }),
    })
    supabase.rpc.mockResolvedValue({ data: null, error: { message: 'function not found in schema cache' } })

    render(<NuevoSocioModal socio={socioExistente} onClose={onClose} onSaved={onSaved} />)
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await waitFor(() => expect(onSaved).toHaveBeenCalled())
    expect(onClose).toHaveBeenCalled()
  })
})

// CAMBIO 1 (sacar el campo viejo "Fecha de vencimiento" de Editar Socio):
// el describe que probaba este campo (fix Agustina Barbero -- la etiqueta
// aclaraba a qué disciplina se aplicaba la edición directa de
// fecha_vencimiento) se elimina entero -- el campo ya no existe bajo el
// modelo de plan único: la única fecha válida es la que el socio ya tiene
// activo, y se maneja con "Cobrar" o con "+ Agregar disciplina"
// (CreditosEditablesSocio.jsx), no con un date picker suelto acá.

// Bug real: la Fecha de Inicio del alta salía de hoyISO() (UTC) -- de 21:00 a
// 23:59 de Argentina proponía MAÑANA, y con ella quedaban ultimo_pago,
// dia_corte, fecha_vencimiento y el p_fecha_inicio de la RPC un día corridos.
// Instantes en UTC (con Z): no depende de la zona de la PC.
describe('NuevoSocioModal -- "hoy" del alta en hora de Argentina (franja 21:00 a 23:59)', () => {
  let socioInsertado
  beforeEach(() => {
    vi.clearAllMocks()
    socioInsertado = null
    window.alert = vi.fn()
    supabase.rpc.mockResolvedValue({ data: null, error: null })
    supabase.from.mockImplementation((tabla) => {
      if (tabla === 'socios') {
        return {
          insert: (fila) => {
            socioInsertado = fila
            return { select: () => Promise.resolve({ data: [{ id: 'nuevo-1' }], error: null }) }
          },
        }
      }
      // profiles: la cuenta de la app ya existe -> corre la RPC de acreditación.
      return { select: () => ({ eq: () => ({ maybeSingle: () => Promise.resolve({ data: { id: 'u-nuevo' }, error: null }) }) }) }
    })
  })
  afterEach(() => vi.useRealTimers())

  function completarAlta() {
    fireEvent.change(screen.getByLabelText('Nombre'), { target: { value: 'Facundo' } })
    fireEvent.change(screen.getByLabelText('Apellido'), { target: { value: 'Test' } })
    fireEvent.change(screen.getByLabelText('Email'), { target: { value: 'facu@test.com' } })
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '30999888' } })
    fireEvent.click(screen.getByRole('checkbox', { name: 'Pase Libre' }))
  }

  it.each([
    ['20:59', '2026-10-22T23:59:00Z', '2026-10-22'],
    ['21:00', '2026-10-23T00:00:00Z', '2026-10-22'],
    ['23:59', '2026-10-23T02:59:00Z', '2026-10-22'],
    ['00:00', '2026-10-23T03:00:00Z', '2026-10-23'],
  ])('%s de Argentina: la Fecha de Inicio propuesta es %s', (_hora, instante, esperada) => {
    vi.useFakeTimers({ toFake: ['Date'] })
    vi.setSystemTime(new Date(instante))
    render(<NuevoSocioModal onClose={vi.fn()} onSaved={vi.fn()} />)
    expect(screen.getByLabelText('Fecha de Inicio')).toHaveValue(esperada)
  })

  it('21:00 de Argentina: el alta guarda 22/10 como inicio, corte 22, vencimiento 22/11 y manda p_fecha_inicio 22/10', async () => {
    vi.useFakeTimers({ toFake: ['Date'] })
    vi.setSystemTime(new Date('2026-10-23T00:00:00Z'))
    render(<NuevoSocioModal onClose={vi.fn()} onSaved={vi.fn()} />)
    completarAlta()
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await waitFor(() => expect(supabase.rpc).toHaveBeenCalledWith('admin_acreditar_creditos_manual', expect.anything()))
    expect(socioInsertado).toEqual(
      expect.objectContaining({ ultimo_pago: '2026-10-22', dia_corte: 22, fecha_vencimiento: '2026-11-22' }),
    )
    expect(supabase.rpc).toHaveBeenCalledWith(
      'admin_acreditar_creditos_manual',
      expect.objectContaining({ p_fecha_inicio: '2026-10-22', p_dias_vigencia: 31, p_incluye_aparatos: true }),
    )
  })

  it('21:00 de Argentina con la Fecha de Inicio vacía: el respaldo también usa 22/10', async () => {
    vi.useFakeTimers({ toFake: ['Date'] })
    vi.setSystemTime(new Date('2026-10-23T00:00:00Z'))
    render(<NuevoSocioModal onClose={vi.fn()} onSaved={vi.fn()} />)
    completarAlta()
    fireEvent.change(screen.getByLabelText('Fecha de Inicio'), { target: { value: '' } })
    fireEvent.submit(screen.getByRole('button', { name: 'Guardar' }).closest('form'))

    await waitFor(() => expect(socioInsertado).not.toBeNull())
    expect(socioInsertado).toEqual(expect.objectContaining({ ultimo_pago: '2026-10-22', dia_corte: 22, fecha_vencimiento: '2026-11-22' }))
  })
})

// T5 -- alta de un socio cuya cuenta de la app no aparece (el trigger que la
// crea es asíncrono, o falló): antes el aviso decía "cargá ... desde Registrar
// Pago" (eso registraba un SEGUNDO cobro). Ahora: el mismo aviso que el cobro
// sin cuenta, con lo cargado en el alta anotado (el alta no guarda los
// créditos en la ficha), y se lo pasa a Socios.jsx para mostrarlo con
// "Entendido". No llama a ningún RPC que acredite.
describe('NuevoSocioModal -- alta sin cuenta en la app (T5)', () => {
  beforeEach(() => {
    vi.clearAllMocks()
  })

  it('avisa "no tiene cuenta... Editar Socio → Créditos" con lo cargado, sin acreditar nada', async () => {
    supabase.from.mockImplementation((tabla) => {
      if (tabla === 'socios') {
        return { insert: () => ({ select: () => Promise.resolve({ data: [{ id: 'nuevo-t5' }], error: null }) }) }
      }
      // profiles: la cuenta nunca aparece.
      return { select: () => ({ eq: () => ({ maybeSingle: () => Promise.resolve({ data: null, error: null }) }) }) }
    })
    const onAvisoSinCuenta = vi.fn()
    const alertSpy = vi.spyOn(window, 'alert').mockImplementation(() => {})

    // Espera corta: la real (~15 s, ESPERA_CUENTA_MODAL) no es lo que se prueba acá.
    const { container } = render(
      <NuevoSocioModal onClose={vi.fn()} onSaved={vi.fn()} onAvisoSinCuenta={onAvisoSinCuenta} esperaCuenta={{ intentos: 3, esperaMs: 1 }} />,
    )
    fireEvent.change(screen.getByLabelText('Nombre'), { target: { value: 'Lucía' } })
    fireEvent.change(screen.getByLabelText('Apellido'), { target: { value: 'Paz' } })
    fireEvent.change(screen.getByLabelText('Email'), { target: { value: 'lucia@test.com' } })
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '30222333' } })
    fireEvent.click(screen.getByRole('checkbox', { name: 'CrossFit' }))
    fireEvent.change(container.querySelector('#credito-CrossFit'), { target: { value: '8' } })

    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await waitFor(() => expect(onAvisoSinCuenta).toHaveBeenCalledTimes(1), { timeout: 9000 })
    const aviso = onAvisoSinCuenta.mock.calls[0][0]
    expect(aviso.titulo).toBe('Socio guardado en la ficha')
    expect(aviso.mensaje).toBe('Este socio no tiene cuenta en la app. Cuando se registre, cargale los créditos desde Editar Socio → Créditos.')
    expect(aviso.detalle).toMatch(/^Anotá lo cobrado: CrossFit 8 créditos — vence el \d{2}\/\d{2}\/\d{4}\.$/)
    expect(supabase.rpc).not.toHaveBeenCalledWith('admin_acreditar_creditos_manual', expect.anything())
    // El aviso viejo ("cargá ... desde Registrar Pago") ya no aparece.
    expect(alertSpy).not.toHaveBeenCalled()
    alertSpy.mockRestore()
  }, 12000)
})

// Caso Florencia Carrascosa (socio 473) -- Editar Socio exigía DNI válido
// SIEMPRE: a ninguno de los ~670 socios históricos sin DNI se le podía editar
// nada. Ahora: el DNI se exige y se manda solo si cambió (nunca ''). Si el
// socio ya tiene cuenta, desde la Tanda CD se cambia con admin-cambiar-dni
// (confirmación, login + cuenta + ficha, casilla para reiniciar la clave); el
// rechazo de DNI-C de la base queda como red de seguridad.
describe('NuevoSocioModal -- edición: DNI solo si cambió, cuenta nueva y DNI con cuenta (caso Florencia)', () => {
  const TEXTO_DNI_CON_CUENTA = 'Este socio ya tiene cuenta en la app. Para corregir el DNI avisale a Facundo.'
  const ESPERA_CORTA = { intentos: 3, esperaMs: 1 }
  const socioBase = {
    id: 473,
    nombre: 'Florencia',
    apellido: 'Carrascosa',
    email: 'flor@test.com',
    telefono: '2610000000',
    plan: [],
    fechaVencimiento: null,
    creditosPwaPorDisciplina: [],
  }

  let cambiosEnviados
  // `cuentas`: dni -> user id (lo que encuentra la búsqueda en profiles).
  // `cuentaAlGuardar`: dni cuya cuenta "aparece" después del UPDATE, recién en
  // la 2da consulta (como la crea on_socio_dni_upsert, en segundo plano).
  // `errorBusqueda`: la búsqueda en profiles da error (red/RLS).
  // Devuelve `cuentasVivas` para que un caso pueda "mover" la cuenta de DNI.
  function mockearBase({ cuentas = {}, cuentaAlGuardar = null, errorUpdate = null, errorBusqueda = null } = {}) {
    cambiosEnviados = null
    const cuentasVivas = { ...cuentas }
    let consultasCuentaNueva = 0
    supabase.rpc.mockResolvedValue({ data: null, error: null })
    supabase.from.mockImplementation((tabla) => {
      if (tabla === 'socios') {
        return {
          update: (cambios) => {
            cambiosEnviados = cambios
            return {
              eq: () => ({
                select: () =>
                  Promise.resolve(errorUpdate ? { data: null, error: errorUpdate } : { data: [{ id: 473 }], error: null }),
              }),
            }
          },
        }
      }
      if (tabla === 'profiles') {
        return {
          select: () => ({
            eq: (_col, valor) => ({
              maybeSingle: () => {
                if (errorBusqueda) return Promise.resolve({ data: null, error: errorBusqueda })
                if (!errorUpdate && cambiosEnviados && valor === cuentaAlGuardar) {
                  consultasCuentaNueva += 1
                  if (consultasCuentaNueva >= 2) cuentasVivas[valor] = 'u-nueva'
                }
                return Promise.resolve({ data: cuentasVivas[valor] ? { id: cuentasVivas[valor] } : null, error: null })
              },
            }),
          }),
        }
      }
      throw new Error(`tabla no mockeada: ${tabla}`)
    })
    return cuentasVivas
  }

  beforeEach(() => {
    vi.clearAllMocks()
    vi.spyOn(window, 'alert').mockImplementation(() => {})
  })
  afterEach(() => vi.restoreAllMocks())

  it('socio sin DNI (null): editar el teléfono guarda SIN mandar dni y sin pedir DNI', async () => {
    mockearBase()
    const onSaved = vi.fn()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: null }} onClose={vi.fn()} onSaved={onSaved} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('Teléfono'), { target: { value: '2619999999' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await waitFor(() => expect(onSaved).toHaveBeenCalled())
    expect(screen.queryByText(/DNI tiene que tener entre 6 y 10 dígitos/)).toBeNull()
    expect(cambiosEnviados).toMatchObject({ telefono: '2619999999' })
    expect('dni' in cambiosEnviados).toBe(false)
    // Sin DNI no hay cuenta: no se sincroniza el teléfono con la app.
    expect(supabase.rpc).not.toHaveBeenCalledWith('sincronizar_telefono_a_profile', expect.anything())
  })

  it('socio con DNI inválido histórico (".") sin tocarlo: guarda sin mandar dni', async () => {
    mockearBase()
    const onSaved = vi.fn()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '.' }} onClose={vi.fn()} onSaved={onSaved} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await waitFor(() => expect(onSaved).toHaveBeenCalled())
    expect('dni' in cambiosEnviados).toBe(false)
  })

  it('si se CAMBIA el DNI a uno inválido, bloquea sin llamar a Supabase', () => {
    mockearBase()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: null }} onClose={vi.fn()} onSaved={vi.fn()} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '12.345' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(screen.getByText(/DNI tiene que tener entre 6 y 10 dígitos/)).toBeTruthy()
    expect(supabase.from).not.toHaveBeenCalledWith('socios')
  })

  it('borrarle el DNI a un socio que lo tenía bien es un cambio: se exige y no se manda ""', () => {
    mockearBase()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '30111222' }} onClose={vi.fn()} onSaved={vi.fn()} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(screen.getByText(/DNI tiene que tener entre 6 y 10 dígitos/)).toBeTruthy()
    expect(cambiosEnviados).toBeNull()
  })

  it('cargarle el DNI: lo manda (sin espacios), muestra "Creando la cuenta en la app…" y cierra cuando la cuenta aparece', async () => {
    mockearBase({ cuentaAlGuardar: '30111222' })
    const onSaved = vi.fn()
    const onClose = vi.fn()
    render(
      <NuevoSocioModal socio={{ ...socioBase, dni: null }} onClose={onClose} onSaved={onSaved} esperaCuenta={{ intentos: 3, esperaMs: 50 }} />,
    )
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: ' 30111222 ' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(await screen.findByText(/Creando la cuenta en la app… Tarda unos segundos/)).toBeTruthy()
    await waitFor(() => expect(onSaved).toHaveBeenCalled())
    expect(onClose).toHaveBeenCalled()
    expect(cambiosEnviados.dni).toBe('30111222')
    expect(window.alert).not.toHaveBeenCalled()
  })

  it('cargarle el DNI y la cuenta no aparece: avisa que los datos se guardaron y que no se pudo crear la cuenta', async () => {
    mockearBase()
    const onSaved = vi.fn()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: null }} onClose={vi.fn()} onSaved={onSaved} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '30111222' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await waitFor(() => expect(onSaved).toHaveBeenCalled())
    expect(window.alert).toHaveBeenCalledWith('Los datos del socio se guardaron. No se pudo crear la cuenta de la app. Avisale a Facundo.')
  })

  // ── Tanda CD: cambiarle el DNI a un socio CON cuenta (antes: mensaje rojo de DNI-C) ──
  const CONFIRMAR_FLOR = 'Vas a cambiar el usuario de la app de Florencia Carrascosa. Va a entrar con el DNI nuevo.'
  const DNI_OCUPADO = 'Ese DNI ya tiene una cuenta. Avisale a Facundo.'

  // La función "mueve" la cuenta al DNI nuevo, como en la base de verdad.
  function mockearCambioOk(cuentasVivas, data = { ok: true, dniNuevo: '44537979', claveReiniciada: true }) {
    supabase.functions.invoke.mockImplementation(async () => {
      delete cuentasVivas['44537978']
      cuentasVivas['44537979'] = 'u-flor'
      return { data, error: null }
    })
  }

  it('Tanda CD: al tocar el DNI de un socio con cuenta aparece "Reiniciar la clave al DNI nuevo", tildada', async () => {
    mockearBase({ cuentas: { 44537978: 'u-flor' } })
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '44537978' }} onClose={vi.fn()} onSaved={vi.fn()} esperaCuenta={ESPERA_CORTA} />)
    expect(screen.queryByLabelText('Reiniciar la clave al DNI nuevo')).toBeNull()

    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '44537979' } })
    const casilla = await screen.findByLabelText('Reiniciar la clave al DNI nuevo')
    expect(casilla.checked).toBe(true)
    // El campo sigue editable y no hay mensaje rojo.
    expect(screen.getByLabelText('DNI').disabled).toBe(false)
    expect(screen.queryByText(TEXTO_DNI_CON_CUENTA)).toBeNull()
  })

  it('Tanda CD: socio SIN cuenta -- no aparece la casilla de la clave', async () => {
    mockearBase()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '30111222' }} onClose={vi.fn()} onSaved={vi.fn()} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '30111223' } })
    await waitFor(() => expect(supabase.from).toHaveBeenCalledWith('profiles'))
    await new Promise((resolve) => setTimeout(resolve, 10))
    expect(screen.queryByLabelText('Reiniciar la clave al DNI nuevo')).toBeNull()
  })

  it('Tanda CD: al guardar pide confirmación con el texto exacto; si cancela, no cambia ni guarda nada', async () => {
    mockearBase({ cuentas: { 44537978: 'u-flor' } })
    vi.spyOn(window, 'confirm').mockReturnValue(false)
    const onSaved = vi.fn()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '44537978' }} onClose={vi.fn()} onSaved={onSaved} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '44537979' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await waitFor(() => expect(window.confirm).toHaveBeenCalledWith(CONFIRMAR_FLOR))
    await waitFor(() => expect(screen.getByRole('button', { name: 'Guardar' }).disabled).toBe(false))
    expect(supabase.functions.invoke).not.toHaveBeenCalled()
    expect(cambiosEnviados).toBeNull()
    expect(onSaved).not.toHaveBeenCalled()
  })

  it('Tanda CD: confirma -- llama a admin-cambiar-dni PRIMERO, guarda la ficha SIN dni, sincroniza el teléfono y muestra la confirmación ADENTRO del modal', async () => {
    const cuentasVivas = mockearBase({ cuentas: { 44537978: 'u-flor' } })
    mockearCambioOk(cuentasVivas)
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    const onSaved = vi.fn()
    const onClose = vi.fn()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '44537978' }} onClose={onClose} onSaved={onSaved} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: ' 44537979 ' } })
    fireEvent.change(screen.getByLabelText('Teléfono'), { target: { value: '2619999999' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(
      await screen.findByText('✓ DNI cambiado de 44537978 a 44537979. Avisale al socio: entra con DNI 44537979 y clave 44537979.'),
    ).toBeTruthy()
    expect(window.confirm).toHaveBeenCalledWith(CONFIRMAR_FLOR)
    expect(supabase.functions.invoke).toHaveBeenCalledWith('admin-cambiar-dni', {
      body: { socioId: 473, dniNuevo: '44537979', reiniciarClave: true },
    })
    expect(cambiosEnviados).toMatchObject({ telefono: '2619999999' })
    expect('dni' in cambiosEnviados).toBe(false)
    expect(supabase.rpc).toHaveBeenCalledWith('sincronizar_telefono_a_profile', { p_dni: '44537979', p_telefono: '2619999999' })
    expect(window.alert).not.toHaveBeenCalled()
    expect(screen.queryByText(/Creando la cuenta en la app/)).toBeNull()
    expect(screen.queryByRole('alert')).toBeNull()

    // El modal NO se cierra ni recarga la tabla hasta "Entendido".
    expect(onSaved).not.toHaveBeenCalled()
    expect(onClose).not.toHaveBeenCalled()
    expect(screen.queryByRole('button', { name: 'Guardar' })).toBeNull()

    fireEvent.click(screen.getByRole('button', { name: 'Entendido' }))
    expect(onSaved).toHaveBeenCalledTimes(1)
    expect(onSaved).toHaveBeenCalledWith() // sin mensaje: solo recarga la tabla
    expect(onClose).toHaveBeenCalledTimes(1)
  })

  it('Tanda CD: el cartel muestra el DNI que devuelve la función (el que quedó guardado)', async () => {
    const cuentasVivas = mockearBase({ cuentas: { 44537978: 'u-flor' } })
    // Caso de laboratorio: la función contesta con otro DNI para ver de dónde lo saca el cartel.
    mockearCambioOk(cuentasVivas, { ok: true, dniNuevo: '44537980', claveReiniciada: true })
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '44537978' }} onClose={vi.fn()} onSaved={vi.fn()} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '44537979' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(
      await screen.findByText('✓ DNI cambiado de 44537978 a 44537980. Avisale al socio: entra con DNI 44537980 y clave 44537980.'),
    ).toBeTruthy()
  })

  it('Tanda CD: DNI nuevo con puntos -- se frena antes, no se llama a la función ni se guarda nada', async () => {
    mockearBase({ cuentas: { 44537978: 'u-flor' } })
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    const onSaved = vi.fn()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '44537978' }} onClose={vi.fn()} onSaved={onSaved} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '44.537.979' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(await screen.findByText(/DNI tiene que tener entre 6 y 10 dígitos/)).toBeTruthy()
    expect(window.confirm).not.toHaveBeenCalled()
    expect(supabase.functions.invoke).not.toHaveBeenCalled()
    expect(cambiosEnviados).toBeNull()
    expect(onSaved).not.toHaveBeenCalled()
  })

  it('Tanda CD: después del cambio, la X hace lo mismo que "Entendido" (cierra y recarga la tabla)', async () => {
    const cuentasVivas = mockearBase({ cuentas: { 44537978: 'u-flor' } })
    mockearCambioOk(cuentasVivas)
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    const onSaved = vi.fn()
    const onClose = vi.fn()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '44537978' }} onClose={onClose} onSaved={onSaved} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '44537979' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await screen.findByRole('button', { name: 'Entendido' })
    expect(onSaved).not.toHaveBeenCalled()
    fireEvent.click(screen.getByRole('button', { name: 'Cerrar' }))
    expect(onSaved).toHaveBeenCalledTimes(1)
    expect(onClose).toHaveBeenCalledTimes(1)
  })

  it('Tanda CD: casilla destildada -- manda reiniciarClave false y la confirmación dice "su misma clave de siempre"', async () => {
    const cuentasVivas = mockearBase({ cuentas: { 44537978: 'u-flor' } })
    mockearCambioOk(cuentasVivas, { ok: true, dniNuevo: '44537979', claveReiniciada: false })
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    const onSaved = vi.fn()
    const onClose = vi.fn()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '44537978' }} onClose={onClose} onSaved={onSaved} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '44537979' } })
    fireEvent.click(await screen.findByLabelText('Reiniciar la clave al DNI nuevo'))
    expect(screen.getByLabelText('Reiniciar la clave al DNI nuevo').checked).toBe(false)
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(
      await screen.findByText('✓ DNI cambiado. Avisale al socio: ahora entra con DNI 44537979 y su misma clave de siempre.'),
    ).toBeTruthy()
    expect(supabase.functions.invoke.mock.calls[0][1].body.reiniciarClave).toBe(false)
    expect(onSaved).not.toHaveBeenCalled()
    expect(onClose).not.toHaveBeenCalled()

    fireEvent.click(screen.getByRole('button', { name: 'Entendido' }))
    expect(onSaved).toHaveBeenCalledWith()
    expect(onClose).toHaveBeenCalled()
  })

  it('Tanda CD: la función dice que el DNI ya tiene cuenta -- mensaje en rojo tal cual, no guarda nada', async () => {
    mockearBase({ cuentas: { 44537978: 'u-flor' } })
    supabase.functions.invoke.mockResolvedValue({
      data: null,
      error: {
        name: 'FunctionsHttpError',
        context: { status: 409, json: async () => ({ ok: false, error: DNI_OCUPADO, motivo: 'dni_en_otra_ficha', estado: 'sin_cambios' }) },
      },
    })
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    vi.spyOn(console, 'error').mockImplementation(() => {})
    const onSaved = vi.fn()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '44537978' }} onClose={vi.fn()} onSaved={onSaved} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '30111222' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(await screen.findByText(DNI_OCUPADO)).toBeTruthy()
    expect(cambiosEnviados).toBeNull()
    expect(supabase.rpc).not.toHaveBeenCalled()
    expect(onSaved).not.toHaveBeenCalled()
  })

  it('Tanda CD: casilla tildada pero no se pudo reiniciar la clave -- confirmación de "su misma clave" + el aviso adentro del modal', async () => {
    const aviso = 'El DNI se cambió, pero no se pudo reiniciar la clave: va a entrar con el DNI nuevo y su clave de siempre.'
    const cuentasVivas = mockearBase({ cuentas: { 44537978: 'u-flor' } })
    mockearCambioOk(cuentasVivas, { ok: true, dniNuevo: '44537979', claveReiniciada: false, aviso })
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    const onSaved = vi.fn()
    const onClose = vi.fn()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '44537978' }} onClose={onClose} onSaved={onSaved} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '44537979' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(
      await screen.findByText('✓ DNI cambiado. Avisale al socio: ahora entra con DNI 44537979 y su misma clave de siempre.'),
    ).toBeTruthy()
    expect(screen.getByRole('alert').textContent).toBe(aviso)
    expect(window.alert).not.toHaveBeenCalled()
    expect(onSaved).not.toHaveBeenCalled()
    expect(onClose).not.toHaveBeenCalled()

    fireEvent.click(screen.getByRole('button', { name: 'Entendido' }))
    expect(onSaved).toHaveBeenCalledWith()
    expect(onClose).toHaveBeenCalled()
  })

  it('Tanda CD: si no se puede saber si tiene cuenta, no cambia ni guarda nada', async () => {
    mockearBase({ errorBusqueda: { message: 'Failed to fetch' } })
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    vi.spyOn(console, 'error').mockImplementation(() => {})
    const onSaved = vi.fn()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '44537978' }} onClose={vi.fn()} onSaved={onSaved} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '44537979' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(await screen.findByText(/No se pudo verificar si el socio tiene cuenta en la app/)).toBeTruthy()
    expect(supabase.functions.invoke).not.toHaveBeenCalled()
    expect(cambiosEnviados).toBeNull()
    expect(onSaved).not.toHaveBeenCalled()
  })

  it('Tanda CD: con una disciplina destildada, la saca con el id de la cuenta de siempre (después del cambio el DNI viejo ya no tiene cuenta)', async () => {
    const cuentasVivas = mockearBase({ cuentas: { 44537978: 'u-flor' } })
    mockearCambioOk(cuentasVivas)
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    const onSaved = vi.fn()
    render(
      <NuevoSocioModal
        socio={{
          ...socioBase,
          dni: '44537978',
          creditosPwaPorDisciplina: [{ disciplineId: 'd-crossfit', disciplineName: 'CrossFit', remainingCredits: 5 }],
        }}
        disciplinasActivas={[{ id: 'd-crossfit', name: 'CrossFit', kind: 'credits' }]}
        onClose={vi.fn()}
        onSaved={onSaved}
        esperaCuenta={ESPERA_CORTA}
      />,
    )
    fireEvent.click(screen.getByRole('checkbox', { name: 'CrossFit' }))
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '44537979' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    await screen.findByRole('button', { name: 'Entendido' })
    expect(supabase.rpc).toHaveBeenCalledWith('admin_quitar_disciplina_socio', { p_user_id: 'u-flor', p_discipline_id: 'd-crossfit' })
    const ordenInvoke = supabase.functions.invoke.mock.invocationCallOrder[0]
    const ordenQuitar = supabase.rpc.mock.invocationCallOrder[
      supabase.rpc.mock.calls.findIndex(([nombre]) => nombre === 'admin_quitar_disciplina_socio')
    ]
    expect(ordenInvoke).toBeLessThan(ordenQuitar)
  })

  it('DNI-C: si la base rechaza el cambio (la consulta previa no vio la cuenta), muestra el mensaje de la base tal cual', async () => {
    mockearBase({ errorUpdate: { code: '23514', message: TEXTO_DNI_CON_CUENTA } })
    const onSaved = vi.fn()
    render(<NuevoSocioModal socio={{ ...socioBase, dni: '44537978' }} onClose={vi.fn()} onSaved={onSaved} esperaCuenta={ESPERA_CORTA} />)
    fireEvent.change(screen.getByLabelText('DNI'), { target: { value: '44537979' } })
    fireEvent.click(screen.getByRole('button', { name: 'Guardar' }))

    expect(await screen.findByText(TEXTO_DNI_CON_CUENTA)).toBeTruthy()
    expect(onSaved).not.toHaveBeenCalled()
  })
})
