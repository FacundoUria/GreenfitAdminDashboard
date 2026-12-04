import { test, expect } from '@playwright/test'
import { loginComoAdmin } from './support/auth.js'
import { tablasBase, DISCIPLINA_CROSSFIT, PROFILE_MARTINA } from './support/fixtures.js'
import { irADisciplinas } from './support/nav.js'

// Tanda ES-0 -- sacar un horario sin perder historial. El tacho de Editar
// Disciplina ya no borra la clase: la marca, Guardar pide confirmar (con lo
// que devuelve admin_guardar_disciplina en modo "revisar") y la clase queda
// sin días (como la "Kick"), con todas sus reservas viejas. Sus reservas de
// clases que todavía no empezaron se cancelan con devolución de crédito. La
// función se simula en e2e/support/rpcGuardarDisciplina.js.

const ZONA = 'America/Argentina/Mendoza'
const hoyArgentina = () =>
  new Intl.DateTimeFormat('en-CA', { timeZone: ZONA, year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date())
function sumarDias(iso, n) {
  const d = new Date(`${iso}T12:00:00Z`)
  d.setUTCDate(d.getUTCDate() + n)
  return d.toISOString().slice(0, 10)
}
// La próxima fecha (desde mañana) que cae en alguno de esos días de la semana.
function proximaFecha(dias) {
  for (let n = 1; n <= 7; n += 1) {
    const fecha = sumarDias(hoyArgentina(), n)
    if (dias.includes(new Date(`${fecha}T12:00:00Z`).getUTCDay())) return fecha
  }
  throw new Error('sin fecha')
}

const FRANJA_MANANA = {
  id: 'clase-manana',
  discipline_id: DISCIPLINA_CROSSFIT.id,
  title: 'CrossFit',
  instructor: 'Seba',
  capacity: 20,
  days_of_week: [1, 3, 5],
  start_time: '08:00:00',
  end_time: '09:00:00',
  fecha_unica: null,
}
const FRANJA_SABADO = {
  id: 'clase-sabado',
  discipline_id: DISCIPLINA_CROSSFIT.id,
  title: 'CrossFit',
  instructor: null,
  capacity: 20,
  days_of_week: [6],
  start_time: '10:00:00',
  end_time: '11:00:00',
  fecha_unica: null,
}
const LOTE_MARTINA = {
  id: 'uc-sacar-horario',
  user_id: PROFILE_MARTINA.id,
  discipline_id: DISCIPLINA_CROSSFIT.id,
  remaining_credits: 4,
  created_at: '2026-11-01T00:00:00.000Z',
  discipline: DISCIPLINA_CROSSFIT,
}
const reserva = (id, fecha) => ({
  id,
  user_id: PROFILE_MARTINA.id,
  class_id: FRANJA_MANANA.id,
  booking_date: fecha,
  attended: null,
  credit_lote_id: LOTE_MARTINA.id,
})

test('el tacho no borra: el horario queda sin días, la reserva futura se cancela con el crédito y el historial queda', async ({
  page,
}) => {
  const tables = tablasBase()
  // Lote propio (el de tablasBase() es un objeto compartido entre specs y otros lo modifican).
  tables.user_credits = [{ ...LOTE_MARTINA, expires_at: new Date(Date.now() + 30 * 86_400_000).toISOString() }]
  tables.classes = [{ ...FRANJA_MANANA }, { ...FRANJA_SABADO }]
  tables.bookings = [
    reserva('b-futura', proximaFecha([1, 3, 5])),
    reserva('b-ayer', sumarDias(hoyArgentina(), -1)),
    reserva('b-vieja', sumarDias(hoyArgentina(), -30)),
  ]
  const borrados = []
  page.on('request', (request) => {
    if (request.method() === 'DELETE' && request.url().includes('/rest/v1/classes')) borrados.push(request.url())
  })

  await loginComoAdmin(page, { tables })
  await irADisciplinas(page)
  const tarjeta = page.getByTestId(`disciplina-card-${DISCIPLINA_CROSSFIT.id}`)
  await expect(tarjeta.getByText('Lun, Mié, Vie — 08:00 a 09:00 hs')).toBeVisible()
  await tarjeta.getByText('Editar', { exact: true }).click()

  // El tacho solo marca.
  await page.getByRole('button', { name: 'Sacar franja 1' }).click()
  await expect(page.getByText(/Se saca al guardar/)).toBeVisible()

  // Guardar: primero revisa y pide confirmar.
  await page.getByRole('button', { name: 'Guardar' }).click()
  const confirmacion = page.getByRole('alertdialog', { name: 'Confirmar sacar horario' })
  await expect(confirmacion.getByText('Vas a sacar este horario:')).toBeVisible()
  await expect(confirmacion.getByText('Lun, Mié, Vie — 08:00 a 09:00 hs')).toBeVisible()
  await expect(confirmacion.getByText(/Hay 1 reserva de una clase que todavía no empezó/)).toBeVisible()
  await expect(confirmacion.getByText(/Ayer tuvo 1 reserva/)).toBeVisible()
  // Hasta confirmar, nada cambió.
  expect(tables.classes.find((c) => c.id === FRANJA_MANANA.id).days_of_week).toEqual([1, 3, 5])
  expect(tables.bookings).toHaveLength(3)

  await confirmacion.getByRole('button', { name: 'Sacar y cancelar 1 reserva' }).click()

  // Qué pasó con el crédito, dentro de la ventana, hasta "Entendido".
  await expect(page.getByText('Listo: horario sacado')).toBeVisible()
  await expect(page.getByText('Crédito devuelto a 1 de 1.')).toBeVisible()
  await expect(page.getByText(/Martina Ríos: crédito devuelto/)).toBeVisible()
  await page.getByRole('button', { name: 'Entendido' }).click()

  // La tarjeta ya no muestra el horario sacado.
  await expect(tarjeta.getByText('Sáb — 10:00 a 11:00 hs')).toBeVisible()
  await expect(tarjeta.getByText('08:00 a 09:00', { exact: false })).toHaveCount(0)

  // La clase sigue existiendo, sin días; las reservas viejas siguen; la futura
  // se canceló con su motivo y el crédito volvió; nadie recibió aviso.
  expect(borrados).toEqual([])
  expect(tables.classes.find((c) => c.id === FRANJA_MANANA.id).days_of_week).toEqual([])
  expect(tables.bookings.map((b) => b.id).sort()).toEqual(['b-ayer', 'b-vieja'])
  expect(tables.booking_cancellations).toHaveLength(1)
  expect(tables.booking_cancellations[0]).toMatchObject({ class_id: FRANJA_MANANA.id, reason: 'El gimnasio sacó este horario' })
  expect(tables.user_credits.find((f) => f.id === LOTE_MARTINA.id).remaining_credits).toBe(5)
  expect(tables.notifications ?? []).toHaveLength(0)

  // Al volver a abrir Editar, el horario sacado ya no está.
  await tarjeta.getByText('Editar', { exact: true }).click()
  await expect(page.getByText('Franja 1')).toBeVisible()
  await expect(page.getByLabel('Desde')).toHaveValue('10:00')
  await expect(page.getByText('Franja 2')).toHaveCount(0)
})

test('un horario ya sacado (sin días) no aparece en la tarjeta, ni en Editar, ni en Anunciar', async ({ page }) => {
  const tables = tablasBase()
  tables.classes = [
    { ...FRANJA_MANANA, id: 'clase-kick', title: 'Kick viejo', days_of_week: [], start_time: '19:00:00', end_time: '20:00:00' },
    { ...FRANJA_SABADO, id: 'clase-noche', title: 'CrossFit Noche', days_of_week: [2, 4], start_time: '21:00:00', end_time: '22:00:00' },
  ]

  await loginComoAdmin(page, { tables })
  await irADisciplinas(page)
  const tarjeta = page.getByTestId(`disciplina-card-${DISCIPLINA_CROSSFIT.id}`)
  await expect(tarjeta.getByText('Mar, Jue — 21:00 a 22:00 hs')).toBeVisible()
  await expect(tarjeta.getByText('19:00 a 20:00', { exact: false })).toHaveCount(0)

  await tarjeta.getByText('Editar', { exact: true }).click()
  await expect(page.getByText('Franja 1')).toBeVisible()
  await expect(page.getByLabel('Desde')).toHaveValue('21:00')
  await expect(page.getByText('Franja 2')).toHaveCount(0)
  await page.getByRole('button', { name: 'Cancelar' }).click()

  await page.getByRole('link', { name: 'Anunciar', exact: true }).click()
  await page.getByLabel('Audiencia').selectOption('class')
  const opciones = page.getByLabel('Clase').locator('option')
  await expect(opciones).toHaveText(['Elegí una clase...', 'CrossFit Noche · 21:00'])
})

test('una regla de la base se muestra en castellano dentro de la ventana y no se guarda nada', async ({ page }) => {
  const tables = tablasBase()
  tables.classes = [{ ...FRANJA_MANANA }]
  const miercoles = proximaFecha([3])
  tables.bookings = [reserva('b-miercoles', miercoles)]

  await loginComoAdmin(page, { tables })
  await irADisciplinas(page)
  await page.getByTestId(`disciplina-card-${DISCIPLINA_CROSSFIT.id}`).getByText('Editar', { exact: true }).click()
  await expect(page.getByText('Franja 1')).toBeVisible()

  // Le saca el miércoles a una franja que tiene una reserva ese día.
  await page.getByRole('button', { name: 'Mi', exact: true }).click()
  await page.getByRole('button', { name: 'Guardar' }).click()

  const ddmm = `${miercoles.slice(8, 10)}/${miercoles.slice(5, 7)}`
  await expect(page.getByRole('alert')).toHaveText(
    `Hay reservas de hoy en adelante en los días que le sacás a una franja: ${ddmm} a las 08:00 (1 reserva). Cancelá primero la clase en esas fechas desde Clases (devuelve el crédito y avisa a los socios) y después sacá el día.`,
  )
  await expect(page.getByText('Editar Disciplina')).toBeVisible()
  expect(tables.classes[0].days_of_week).toEqual([1, 3, 5])
  expect(tables.bookings).toHaveLength(1)
})
