import { test, expect } from '@playwright/test'
import { loginComoAdmin } from './support/auth.js'
import { tablasBase, DISCIPLINA_CROSSFIT } from './support/fixtures.js'
import { irASocios } from './support/nav.js'
import { mockAdminCambiarEstadoSocio } from './support/rpcCambiarEstadoSocio.js'

// Tanda ES-1 -- dar de baja y reactivar desde Socios, de punta a punta. La
// baja y la reactivación son UNA función de la base (admin_cambiar_estado_socio,
// simulada en rpcCambiarEstadoSocio.js sobre las mismas tablas). Antes eran dos
// pasos sueltos desde el navegador: PATCH a socios y después PATCH a profiles
// (con la cuenta buscada por DNI o email); si fallaba el segundo, quedaba a
// medias y el aviso decía "revisá la consola". DNIs de prueba.

function hoyArgentinaISO() {
  return new Intl.DateTimeFormat('en-CA', {
    timeZone: 'America/Argentina/Mendoza',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).format(new Date())
}

function sumarDias(fechaISO, dias) {
  const fecha = new Date(`${fechaISO}T00:00:00.000Z`)
  fecha.setUTCDate(fecha.getUTCDate() + dias)
  return fecha.toISOString().slice(0, 10)
}

const HOY = hoyArgentinaISO()
const finDelDia = (fechaISO) => new Date(`${fechaISO}T23:59:59-03:00`).toISOString()

const ANA = {
  id: 'e2e-socio-ana',
  nombre: 'Ana',
  apellido: 'Prueba',
  dni: '30111444',
  email: 'ana@e2e.test',
  telefono: '2610000000',
  plan: ['CrossFit'],
  estado: 'Activo',
  fecha_vencimiento: sumarDias(HOY, 20),
  fecha_inicio_cuota: null,
  dia_corte: null,
  created_at: '2026-01-01T00:00:00.000Z',
  ultimo_pago: sumarDias(HOY, -10),
  creditos: 5,
  activo: true,
}

const PERFIL_ANA = {
  id: 'e2e-profile-ana',
  dni: ANA.dni,
  full_name: 'Ana Prueba',
  avatar_url: null,
  created_at: '2026-01-01T00:00:00.000Z',
  role: 'socio',
  active: true,
}

const LOTE_ANA = {
  id: 'uc-ana-crossfit',
  user_id: PERFIL_ANA.id,
  discipline_id: DISCIPLINA_CROSSFIT.id,
  remaining_credits: 5,
  expires_at: finDelDia(sumarDias(HOY, 20)),
  created_at: `${sumarDias(HOY, -10)}T12:00:00.000Z`,
  discipline: DISCIPLINA_CROSSFIT,
}

// Una clase que ya empezó hoy (00:00) y dos que todavía no empezaron.
const CLASE_YA_EMPEZO = { id: 'clase-0000', title: 'CrossFit', discipline_id: DISCIPLINA_CROSSFIT.id, start_time: '00:00:00', end_time: '01:00:00' }
const CLASE_MANANA = { id: 'clase-1000', title: 'CrossFit', discipline_id: DISCIPLINA_CROSSFIT.id, start_time: '10:00:00', end_time: '11:00:00' }
const CLASE_NOCHE = { id: 'clase-1900', title: 'CrossFit', discipline_id: DISCIPLINA_CROSSFIT.id, start_time: '19:00:00', end_time: '20:00:00' }

// El embed `classes(start_time)` lo resuelve PostgREST; el mock de red no, así
// que la fila ya lo trae.
const reserva = (clase, fecha) => ({
  id: `b-${clase.id}-${fecha}`,
  user_id: PERFIL_ANA.id,
  class_id: clase.id,
  booking_date: fecha,
  credit_lote_id: LOTE_ANA.id,
  attended: false,
  classes: { start_time: clase.start_time },
})

function tablasCon({ socio = ANA, perfil = PERFIL_ANA, bookings = [] } = {}) {
  return {
    ...tablasBase(),
    disciplines: [{ ...DISCIPLINA_CROSSFIT, is_active: true }],
    socios: [{ ...socio, plan: [...socio.plan] }],
    profiles: perfil ? [{ ...perfil }] : [],
    user_credits: perfil ? [{ ...LOTE_ANA }] : [],
    classes: [CLASE_YA_EMPEZO, CLASE_MANANA, CLASE_NOCHE],
    bookings,
    notifications: [],
  }
}

// Responde el window.confirm (aceptar o no) y guarda su texto.
function responderConfirm(page, aceptar) {
  const textos = []
  page.on('dialog', async (dialog) => {
    textos.push(dialog.message())
    if (aceptar) await dialog.accept()
    else await dialog.dismiss()
  })
  return textos
}

// Ningún PATCH directo a socios ni a profiles: todo pasa por la función.
function vigilarPatches(page) {
  const patches = []
  page.on('request', (request) => {
    if (request.method() === 'PATCH' && /\/rest\/v1\/(socios|profiles)/.test(request.url())) patches.push(request.url())
  })
  return patches
}

const filaDe = (page, nombre) => page.getByRole('table').getByRole('row', { name: new RegExp(nombre) })
const aviso = (page) => page.getByRole('alertdialog')

test('baja con 2 reservas que no empezaron y 1 que ya empezó: la confirmación las cuenta, la función cancela 2 y devuelve 2 créditos', async ({
  page,
}) => {
  const tables = tablasCon({
    bookings: [reserva(CLASE_YA_EMPEZO, HOY), reserva(CLASE_MANANA, sumarDias(HOY, 1)), reserva(CLASE_NOCHE, sumarDias(HOY, 2))],
  })
  const baja = mockAdminCambiarEstadoSocio(tables)
  const confirmaciones = responderConfirm(page, true)
  const patches = vigilarPatches(page)
  await loginComoAdmin(page, { tables, rpc: { admin_cambiar_estado_socio: baja.admin_cambiar_estado_socio } })
  await irASocios(page)

  await filaDe(page, 'Ana Prueba').getByTitle('Dar de baja').click()

  await expect(aviso(page)).toBeVisible()
  expect(confirmaciones).toHaveLength(1)
  expect(confirmaciones[0]).toContain('¿Confirmás dar de baja a Ana Prueba?')
  expect(confirmaciones[0]).toContain('Se van a cancelar 2 reservas de clases que todavía no empezaron')
  expect(confirmaciones[0]).toContain('Al socio no le llega ningún aviso.')

  await expect(aviso(page)).toContainText('Socio dado de baja')
  await expect(aviso(page)).toContainText('Se cancelaron 2 reservas; se devolvieron 2 créditos.')
  expect(baja.llamadas).toEqual([{ p_socio_id: ANA.id, p_activo: false }])
  expect(tables.socios[0].activo).toBe(false)
  expect(tables.profiles.find((p) => p.id === PERFIL_ANA.id).active).toBe(false)
  // La que ya empezó queda; los créditos se conservan y vuelven los 2 de las canceladas.
  expect(tables.bookings.map((b) => b.class_id)).toEqual([CLASE_YA_EMPEZO.id])
  expect(tables.user_credits[0].remaining_credits).toBe(7)
  expect(tables.notifications).toHaveLength(0)
  expect(patches).toEqual([])

  await aviso(page).getByRole('button', { name: 'Entendido' }).click()
  await expect(aviso(page)).toHaveCount(0)
  await expect(filaDe(page, 'Ana Prueba').getByTitle('Reactivar socio')).toBeVisible()
})

test('baja: si Seba cancela la confirmación, no se llama a la función ni cambia nada', async ({ page }) => {
  const tables = tablasCon({ bookings: [reserva(CLASE_MANANA, sumarDias(HOY, 1))] })
  const baja = mockAdminCambiarEstadoSocio(tables)
  const confirmaciones = responderConfirm(page, false)
  await loginComoAdmin(page, { tables, rpc: { admin_cambiar_estado_socio: baja.admin_cambiar_estado_socio } })
  await irASocios(page)

  await filaDe(page, 'Ana Prueba').getByTitle('Dar de baja').click()

  await expect.poll(() => confirmaciones.length).toBe(1)
  expect(confirmaciones[0]).toContain('Se va a cancelar 1 reserva de una clase que todavía no empezó')
  expect(baja.llamadas).toEqual([])
  expect(tables.socios[0].activo).toBe(true)
  expect(tables.bookings).toHaveLength(1)
  await expect(filaDe(page, 'Ana Prueba').getByTitle('Dar de baja')).toBeVisible()
})

test('reactivar: la confirmación avisa que las reservas no vuelven; ficha y cuenta quedan activas', async ({ page }) => {
  const tables = tablasCon({ socio: { ...ANA, activo: false }, perfil: { ...PERFIL_ANA, active: false } })
  const baja = mockAdminCambiarEstadoSocio(tables)
  const confirmaciones = responderConfirm(page, true)
  const patches = vigilarPatches(page)
  await loginComoAdmin(page, { tables, rpc: { admin_cambiar_estado_socio: baja.admin_cambiar_estado_socio } })
  await irASocios(page)

  await filaDe(page, 'Ana Prueba').getByTitle('Reactivar socio').click()

  await expect(page.getByText('Socio reactivado', { exact: true })).toBeVisible()
  expect(confirmaciones[0]).toContain('¿Confirmás reactivar a Ana Prueba?')
  expect(confirmaciones[0]).toContain('Las reservas que se cancelaron en la baja no vuelven.')
  expect(baja.llamadas).toEqual([{ p_socio_id: ANA.id, p_activo: true }])
  expect(tables.socios[0].activo).toBe(true)
  expect(tables.profiles.find((p) => p.id === PERFIL_ANA.id).active).toBe(true)
  expect(patches).toEqual([])
  await expect(filaDe(page, 'Ana Prueba').getByTitle('Dar de baja')).toBeVisible()
})

test('baja de un socio sin cuenta en la app: solo cambia la ficha y lo dice', async ({ page }) => {
  const tables = tablasCon({ perfil: null })
  const baja = mockAdminCambiarEstadoSocio(tables)
  const confirmaciones = responderConfirm(page, true)
  await loginComoAdmin(page, { tables, rpc: { admin_cambiar_estado_socio: baja.admin_cambiar_estado_socio } })
  await irASocios(page)

  await filaDe(page, 'Ana Prueba').getByTitle('Dar de baja').click()

  await expect(page.getByText('Socio dado de baja (no tiene cuenta en la app: solo cambió la ficha).')).toBeVisible()
  expect(confirmaciones[0]).toBe('¿Confirmás dar de baja a Ana Prueba?\nNo tiene cuenta en la app: solo cambia la ficha.')
  expect(tables.socios[0].activo).toBe(false)
})

test('la función rechaza (P0001): aviso en rojo con su texto, no cambia nada', async ({ page }) => {
  // El DNI de la ficha es el de una cuenta que no es de socio.
  const tables = tablasCon({ perfil: { ...PERFIL_ANA, role: 'admin' } })
  const baja = mockAdminCambiarEstadoSocio(tables)
  responderConfirm(page, true)
  await loginComoAdmin(page, { tables, rpc: { admin_cambiar_estado_socio: baja.admin_cambiar_estado_socio } })
  await irASocios(page)

  await filaDe(page, 'Ana Prueba').getByTitle('Dar de baja').click()

  await expect(aviso(page)).toHaveAttribute('data-tipo', 'error')
  await expect(aviso(page)).toContainText('No se dio de baja')
  await expect(aviso(page)).toContainText(
    'El DNI de esta ficha es el de una cuenta que no es de socio, así que no se cambió nada. Revisá el DNI de la ficha.',
  )
  expect(tables.socios[0].activo).toBe(true)
  expect(tables.profiles.find((p) => p.id === PERFIL_ANA.id).active).toBe(true)
  await aviso(page).getByRole('button', { name: 'Entendido' }).click()
  await expect(aviso(page)).toHaveCount(0)
})

test('error técnico de la función: aviso en rojo en castellano, sin "revisá la consola" ni el texto en inglés', async ({ page }) => {
  const tables = tablasCon()
  responderConfirm(page, true)
  await loginComoAdmin(page, {
    tables,
    rpc: {
      admin_cambiar_estado_socio: {
        __e2eError: { status: 403, body: { code: '42501', message: 'permission denied for function admin_cambiar_estado_socio' } },
      },
    },
  })
  await irASocios(page)

  await filaDe(page, 'Ana Prueba').getByTitle('Dar de baja').click()

  await expect(aviso(page)).toContainText('No se pudo dar de baja al socio. No se cambió nada. Volvé a intentar y, si sigue, avisale a Facundo.')
  await expect(aviso(page)).not.toContainText(/consola|permission/i)
  expect(tables.socios[0].activo).toBe(true)
})

test('si no se pueden leer las reservas antes de la baja, no pregunta ni da de baja: aviso en rojo', async ({ page }) => {
  const tables = tablasCon({ bookings: [reserva(CLASE_MANANA, sumarDias(HOY, 1))] })
  const baja = mockAdminCambiarEstadoSocio(tables)
  const confirmaciones = responderConfirm(page, true)
  await loginComoAdmin(page, { tables, rpc: { admin_cambiar_estado_socio: baja.admin_cambiar_estado_socio } })
  await irASocios(page)
  // Registrada después del mock general: tiene prioridad.
  await page.route('**/rest/v1/bookings*', (route) =>
    route.fulfill({ status: 500, contentType: 'application/json', body: JSON.stringify({ code: 'XX000', message: 'falla simulada' }) }),
  )

  await filaDe(page, 'Ana Prueba').getByTitle('Dar de baja').click()

  await expect(aviso(page)).toContainText('No se pudieron revisar las reservas de Ana Prueba antes de darlo de baja.')
  await expect(aviso(page)).toContainText('No se cambió nada.')
  expect(confirmaciones).toEqual([])
  expect(baja.llamadas).toEqual([])
  expect(tables.socios[0].activo).toBe(true)
  expect(tables.bookings).toHaveLength(1)
})
