import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest'
import { render, screen, waitFor, within, cleanup, act, fireEvent } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'

// Caso real (video de Seba): Socios quedó en "Cargando socios…" y "Socios
// Activos: Cargando…" para siempre. Un pedido que nunca contesta no tiene
// límite propio, ni en el navegador ni en supabase-js. Ahora la carga
// completa tiene LIMITE_CARGA_SOCIOS_MS: pasado ese tiempo sale el aviso en
// rojo con "Reintentar", los pedidos colgados se cancelan, y si alguno
// contesta tarde no pisa la carga nueva.

vi.mock('../../components/SociosTabla', () => ({
  default: ({ socios }) => <div data-testid="tabla-socios" data-filas={socios.length} />,
}))
vi.mock('../../context/useAuth', () => ({ useAuth: () => ({ usuario: { id: 'admin-1', nombre: 'Seba' } }) }))

const { base } = vi.hoisted(() => ({ base: { tablas: {}, colgar: new Set(), colgados: [] } }))

vi.mock('../../lib/supabaseClient', () => {
  const crearChain = (tabla) => {
    const q = { in: null, signal: null }
    const chain = {}
    for (const metodo of ['select', 'eq', 'order', 'gte', 'lte', 'is', 'limit', 'neq']) chain[metodo] = () => chain
    chain.in = (columna, valores) => ((q.in = { columna, valores: new Set(valores) }), chain)
    chain.abortSignal = (signal) => ((q.signal = signal), chain)
    const calcular = (desde, hasta) => {
      let filas = base.tablas[tabla] ?? []
      if (q.in) filas = filas.filter((f) => q.in.valores.has(f[q.in.columna]))
      return { data: filas.slice(desde, hasta + 1), error: null }
    }
    const responder = (desde, hasta) => {
      // Pedido colgado: no contesta nunca, ni siquiera si lo abortan (el peor
      // caso), hasta que el test lo suelta. Se guarda su señal para comprobar
      // que la pantalla sí lo canceló.
      if (base.colgar.has(tabla)) {
        return new Promise((resolve) => {
          base.colgados.push({ tabla, signal: q.signal, soltar: () => resolve(calcular(desde, hasta)) })
        })
      }
      return Promise.resolve(calcular(desde, hasta))
    }
    chain.range = (desde, hasta) => responder(desde, hasta)
    chain.then = (resolve, reject) => responder(0, 999).then(resolve, reject)
    return chain
  }
  return {
    supabase: {
      from: (tabla) => crearChain(tabla),
      rpc: () => Promise.resolve({ data: [], error: null }),
    },
  }
})

import Socios from '../../pages/Socios'
import { LIMITE_CARGA_SOCIOS_MS } from '../../utils/sociosConDatosPwa'

const CROSSFIT = { id: 'd-cf', name: 'CrossFit', kind: 'credits', is_active: true }
const TOTAL = 5

// 5 socios con cuenta y créditos de CrossFit vigentes: los 5 son activos.
function armarBase() {
  const socios = []
  const profiles = []
  const userCredits = []
  for (let i = 0; i < TOTAL; i += 1) {
    const dni = String(30000000 + i)
    socios.push({
      id: i + 1,
      nombre: `Socio ${i}`,
      apellido: 'Prueba',
      dni,
      activo: true,
      plan: [],
      creditos: 0,
      fecha_vencimiento: null,
      created_at: '2020-01-01T00:00:00.000Z',
    })
    profiles.push({ id: `u-${dni}`, dni, avatar_url: null })
    userCredits.push({ id: `c-${i}`, user_id: `u-${dni}`, remaining_credits: 4, expires_at: '2099-01-01T12:00:00.000Z', discipline: CROSSFIT })
  }
  base.tablas = { socios, profiles, user_credits: userCredits, xp_events: [], disciplines: [CROSSFIT] }
}

const renderSocios = () =>
  render(
    <MemoryRouter>
      <Socios />
    </MemoryRouter>,
  )
const kpiActivos = () => within(screen.getByTestId('kpi-activos'))
const AVISO_TIEMPO = /tardó más de 25 segundos y se cortó/

beforeEach(() => {
  base.colgar = new Set()
  base.colgados = []
  // Solo setTimeout es falso (el límite); el tiempo igual avanza solo, así
  // waitFor/findBy siguen funcionando.
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'], shouldAdvanceTime: true })
  vi.spyOn(console, 'error').mockImplementation(() => {})
})
afterEach(() => {
  cleanup()
  vi.useRealTimers()
  console.error.mockRestore()
})

describe('Socios -- límite de tiempo de la carga completa', () => {
  it('el límite es de 25 segundos', () => {
    expect(LIMITE_CARGA_SOCIOS_MS).toBe(25_000)
  })

  it('un pedido que nunca contesta: al llegar al límite, aviso en rojo con "Reintentar" y "Socios Activos" deja de decir "Cargando…"', async () => {
    armarBase()
    base.colgar.add('user_credits')
    renderSocios()
    await waitFor(() => expect(base.colgados.length).toBeGreaterThan(0))

    // Un segundo antes del límite sigue cargando.
    await act(() => vi.advanceTimersByTimeAsync(LIMITE_CARGA_SOCIOS_MS - 1000))
    expect(screen.getByText('Cargando socios...')).toBeInTheDocument()
    expect(kpiActivos().getByText('Cargando…')).toBeInTheDocument()
    expect(screen.queryByText(AVISO_TIEMPO)).toBeNull()

    await act(() => vi.advanceTimersByTimeAsync(1000))
    expect(await screen.findByText(AVISO_TIEMPO)).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Reintentar' })).toBeInTheDocument()
    expect(screen.queryByText('Cargando socios...')).toBeNull()
    expect(kpiActivos().queryByText('Cargando…')).toBeNull()
    expect(kpiActivos().getByText('—')).toBeInTheDocument()
    expect(screen.queryByTestId('tabla-socios')).toBeNull()
    // Los pedidos que seguían colgados quedaron cancelados.
    expect(base.colgados.every((c) => c.signal?.aborted)).toBe(true)
  })

  it('"Reintentar" vuelve a cargar, y la respuesta tardía del pedido colgado no pisa la carga nueva', async () => {
    armarBase()
    base.colgar.add('user_credits')
    renderSocios()
    await waitFor(() => expect(base.colgados.length).toBeGreaterThan(0))
    await act(() => vi.advanceTimersByTimeAsync(LIMITE_CARGA_SOCIOS_MS))
    await screen.findByText(AVISO_TIEMPO)

    // Vuelve la conexión: "Reintentar" carga los 5.
    const colgadosViejos = [...base.colgados]
    base.colgar.clear()
    fireEvent.click(screen.getByRole('button', { name: 'Reintentar' }))
    await waitFor(() => expect(screen.getByTestId('tabla-socios')).toBeInTheDocument())
    expect(screen.getByTestId('tabla-socios').dataset.filas).toBe(String(TOTAL))
    expect(kpiActivos().getByText(String(TOTAL))).toBeInTheDocument()

    // Ahora contestan, tarde, los pedidos colgados de la primera carga, y con
    // otros datos (sin créditos): si pisaran la carga nueva, los activos
    // bajarían a 0. Además pasa otro límite entero: la carga nueva ya
    // terminó, así que no puede aparecer el aviso.
    base.tablas.user_credits = []
    await act(async () => {
      colgadosViejos.forEach((c) => c.soltar())
      await vi.advanceTimersByTimeAsync(LIMITE_CARGA_SOCIOS_MS)
    })
    expect(kpiActivos().getByText(String(TOTAL))).toBeInTheDocument()
    expect(screen.getByTestId('tabla-socios').dataset.filas).toBe(String(TOTAL))
    expect(screen.queryByText(AVISO_TIEMPO)).toBeNull()
  })

  it('una carga lenta que termina antes del límite se muestra normal y no se corta después', async () => {
    armarBase()
    base.colgar.add('user_credits')
    renderSocios()
    await waitFor(() => expect(base.colgados.length).toBeGreaterThan(0))

    await act(() => vi.advanceTimersByTimeAsync(20_000))
    await act(async () => {
      base.colgar.clear()
      base.colgados.forEach((c) => c.soltar())
    })
    await waitFor(() => expect(screen.getByTestId('tabla-socios')).toBeInTheDocument())
    expect(kpiActivos().getByText(String(TOTAL))).toBeInTheDocument()

    await act(() => vi.advanceTimersByTimeAsync(LIMITE_CARGA_SOCIOS_MS))
    expect(screen.queryByText(AVISO_TIEMPO)).toBeNull()
    expect(screen.getByTestId('tabla-socios')).toBeInTheDocument()
  })
})
