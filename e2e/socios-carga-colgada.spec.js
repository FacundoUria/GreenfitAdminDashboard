import { test, expect } from '@playwright/test'
import { loginComoAdmin } from './support/auth.js'
import { irASocios } from './support/nav.js'
import { DISCIPLINA_CROSSFIT } from './support/fixtures.js'

// Caso real (video de Seba): Socios quedó en "Cargando socios…" y "Socios
// Activos: Cargando…" para siempre. Un pedido que nunca contesta no tiene
// límite propio ni en el navegador ni en supabase-js. Ahora la carga
// completa se corta a los 25 s con el aviso en rojo y "Reintentar".
// El reloj de Playwright salta esos 25 s sin esperarlos de verdad.

const SOCIO = {
  id: 'socio-carga-colgada',
  nombre: 'Lucía',
  apellido: 'Colgada',
  dni: '11000099',
  email: 'lucia.colgada@e2e.test',
  plan: ['CrossFit'],
  estado: 'Activo',
  fecha_vencimiento: null,
  dia_corte: null,
  creditos: 4,
  activo: true,
  created_at: '2024-01-01T00:00:00.000Z',
}
const PROFILE = { id: 'profile-lucia', dni: SOCIO.dni, full_name: 'Lucía Colgada' }

function enDias(dias) {
  const fecha = new Date()
  fecha.setDate(fecha.getDate() + dias)
  return `${fecha.toISOString().slice(0, 10)}T12:00:00.000Z`
}

test('Socios: si un pedido de la carga nunca contesta, a los 25 s sale el aviso con "Reintentar" y reintentar carga bien', async ({
  page,
}) => {
  await page.clock.install()
  await loginComoAdmin(page, {
    tables: {
      socios: [SOCIO],
      profiles: [PROFILE],
      user_credits: [
        {
          id: 'uc-lucia-crossfit',
          user_id: PROFILE.id,
          discipline_id: DISCIPLINA_CROSSFIT.id,
          remaining_credits: 4,
          expires_at: enDias(30),
          discipline: DISCIPLINA_CROSSFIT,
        },
      ],
      disciplines: [DISCIPLINA_CROSSFIT],
      configuracion: [{ id: 1, dias_tolerancia: 5, limite_cancelacion_minutos: 120, alias_cvu: null, titular_cuenta: null }],
      xp_events: [],
      bookings: [],
      classes: [],
      routines: [],
      pagos_socio: [],
    },
  })
  // Home termina su propia carga antes de colgar nada.
  await expect(page.getByTestId('kpi-activos')).toBeVisible()

  // Desde acá, user_credits no contesta nunca. Esta ruta se registra después
  // de la del mock general, así que tiene prioridad; con `colgar` en false le
  // pasa el pedido al mock general.
  let colgar = true
  const colgados = []
  await page.route(
    (url) => url.pathname === '/rest/v1/user_credits',
    (route) => {
      if (colgar) {
        colgados.push(route)
        return
      }
      return route.fallback()
    },
  )

  await irASocios(page)
  await expect(page.getByText('Cargando socios...')).toBeVisible()
  await expect(page.getByTestId('kpi-activos')).toContainText('Cargando…')
  await expect.poll(() => colgados.length).toBeGreaterThan(0)

  // Un poco antes del límite sigue cargando.
  await page.clock.fastForward(23_000)
  await expect(page.getByText('Cargando socios...')).toBeVisible()

  // Pasado el límite: aviso en rojo, "Reintentar" y la tarjeta ya no dice "Cargando…".
  await page.clock.fastForward(3_000)
  await expect(page.getByText(/tardó más de 25 segundos y se cortó/)).toBeVisible()
  await expect(page.getByText('Cargando socios...')).toHaveCount(0)
  await expect(page.getByTestId('kpi-activos')).toContainText('—')
  await expect(page.getByTestId('kpi-activos')).not.toContainText('Cargando…')

  // Vuelve la conexión: "Reintentar" carga la tabla y el número.
  colgar = false
  await page.getByRole('button', { name: 'Reintentar' }).click()
  await expect(page.getByRole('table').getByText('Lucía Colgada')).toBeVisible()
  await expect(page.getByTestId('kpi-activos')).toContainText('1')
  await expect(page.getByText(/tardó más de 25 segundos/)).toHaveCount(0)
})
