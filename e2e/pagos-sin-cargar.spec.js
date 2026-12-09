import { test, expect } from '@playwright/test'
import { loginComoAdmin } from './support/auth.js'
import { tablasBase, DISCIPLINA_CROSSFIT, DISCIPLINA_APARATOS } from './support/fixtures.js'
import { irASocios } from './support/nav.js'
import {
  finDelDiaArgentinaISO,
  mockAdminAgregarAparatosSocio,
  mockAdminEditarFechaVencimientoSocio,
  mockAdminFijarCreditosDisciplina,
  mockPendientesDeCargar,
} from './support/rpcMocks.js'

// Tanda PSC -- "Pagos sin cargar en la app" de punta a punta. La lista sale de
// mockPendientesDeCargar(tables): se calcula en cada llamada desde las mismas
// tablas, con el criterio del SQL (Pendientes-UP + PSC), así que cargar algo
// desde Editar Socio saca al socio de verdad.
//
// Casos reales (auditoría del 09/12/2026, video de Seba): Leo Ortiz pagó
// Aparatos sin cuenta; Seba puso CrossFit 10 en «Agregar disciplina», tocó el
// «Guardar» grande y no se cargó nada. Enrique Vazquez quedó "Sin plan" porque
// el «Guardar» de Editar Socio le borró `plan`. DNIs de prueba, no los reales.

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

const ddmmaaaa = (fechaISO) => fechaISO.split('-').reverse().join('/')
const aLasArgentina = (fechaISO, hora) => new Date(`${fechaISO}T${hora}:00-03:00`).toISOString()

const HOY = hoyArgentinaISO()
// "pagó Aparatos hasta el 02/01/2027": la fecha de la ficha, a 24 días.
const FECHA_FICHA = sumarDias(HOY, 24)

function socioFicha({ id, nombre, apellido, dni, plan, fechaVencimiento = FECHA_FICHA, ultimoPago = HOY, creditos = 0 }) {
  return {
    id,
    nombre,
    apellido,
    dni,
    email: `${id}@e2e.test`,
    telefono: '2610000000',
    plan,
    estado: 'Activo',
    fecha_vencimiento: fechaVencimiento,
    fecha_inicio_cuota: null,
    dia_corte: null,
    created_at: '2026-01-01T00:00:00.000Z',
    ultimo_pago: ultimoPago,
    creditos,
    activo: true,
  }
}

const perfilDe = (socio) => ({
  id: `e2e-profile-${socio.id}`,
  dni: socio.dni,
  full_name: `${socio.nombre} ${socio.apellido}`,
  avatar_url: null,
  created_at: '2026-01-01T00:00:00.000Z',
  role: 'socio',
})

function lote(socio, disciplina, remaining, expiresAt, createdAt) {
  return {
    id: `uc-${socio.id}-${disciplina.id}`,
    user_id: perfilDe(socio).id,
    discipline_id: disciplina.id,
    remaining_credits: remaining,
    expires_at: expiresAt,
    created_at: createdAt,
    discipline: disciplina,
  }
}

const LEO = socioFicha({ id: 'e2e-socio-leo', nombre: 'Leo', apellido: 'Ortiz', dni: '30111333', plan: ['Aparatos'] })
const ENRIQUE = socioFicha({
  id: 'e2e-socio-enrique',
  nombre: 'Enrique',
  apellido: 'Vazquez',
  dni: '30222444',
  plan: [],
  fechaVencimiento: sumarDias(HOY, 29),
  ultimoPago: sumarDias(HOY, -8),
})

function tablasCon(socios, userCredits = []) {
  return {
    ...tablasBase(),
    // is_active: el catálogo de Editar Socio (Socios.jsx) solo trae las activas.
    disciplines: [
      { ...DISCIPLINA_CROSSFIT, is_active: true },
      { ...DISCIPLINA_APARATOS, is_active: true },
    ],
    socios: socios.map((s) => ({ ...s, plan: [...s.plan] })),
    profiles: socios.map(perfilDe),
    user_credits: userCredits,
  }
}

function rpcDe(tables) {
  return {
    admin_socios_pendientes_de_cargar: mockPendientesDeCargar(tables),
    admin_agregar_aparatos_socio: mockAdminAgregarAparatosSocio(tables),
    admin_fijar_creditos_disciplina: mockAdminFijarCreditosDisciplina(tables),
    admin_editar_fecha_vencimiento_socio: mockAdminEditarFechaVencimientoSocio(tables),
    sincronizar_telefono_a_profile: null,
  }
}

const tituloEditar = (page) => page.getByRole('heading', { name: 'Editar Socio' })
// El «Guardar» grande del modal (cada fila de Créditos tiene el suyo).
const guardarGrande = (page) => page.locator('form button[type="submit"]')
const avisoSinConfirmar = (page) => page.getByTestId('creditos-sin-confirmar')

async function cargarDesdeElAviso(page, nombreCompleto) {
  await irASocios(page)
  const cartel = page.getByTestId('pendientes-de-cargar')
  await expect(cartel).toBeVisible()
  await cartel.getByRole('button', { name: 'Ver quiénes' }).click()
  const lista = page.getByRole('list', { name: 'Pagos sin cargar en la app' })
  await lista.getByRole('listitem').filter({ hasText: nombreCompleto }).getByRole('button', { name: 'Cargar créditos' }).click()
  await expect(tituloEditar(page)).toBeVisible()
}

test.beforeEach(async ({ page }) => {
  page.on('dialog', (dialog) => dialog.accept())
})

test('1. aviso → «Cargar créditos» → lo que pagó según la ficha → «Agregar Aparatos» → sale del aviso y se ve en verde', async ({
  page,
}) => {
  const tables = tablasCon([LEO])
  await loginComoAdmin(page, { tables, rpc: rpcDe(tables) })

  await cargarDesdeElAviso(page, 'Leo Ortiz')
  const recuadro = page.getByTestId('pago-segun-ficha')
  await expect(recuadro).toContainText(`Lo que pagó según la ficha: Aparatos · hasta el ${ddmmaaaa(FECHA_FICHA)}`)
  await expect(recuadro.getByRole('status')).toHaveCount(0)

  await page.getByRole('button', { name: 'Agregar Aparatos' }).click()

  await expect(recuadro.getByRole('status')).toHaveText('Listo: ya no figura en «Pagos sin cargar en la app».')
  expect(tables.user_credits.filter((uc) => uc.discipline_id === DISCIPLINA_APARATOS.id)).toHaveLength(1)

  await page.getByRole('button', { name: 'Cerrar', exact: true }).click()
  await expect(tituloEditar(page)).toHaveCount(0)
  await expect(page.getByTestId('pendientes-de-cargar')).toHaveCount(0)
})

test('2a-c. fila de «Agregar» a medias: «Guardar», «Cancelar» y la X no cierran; Enter hace «Agregar»', async ({ page }) => {
  const tables = tablasCon([LEO])
  await loginComoAdmin(page, { tables, rpc: rpcDe(tables) })
  await cargarDesdeElAviso(page, 'Leo Ortiz')

  // Lo del video: CrossFit, 10, sin tocar «Agregar».
  await page.getByRole('button', { name: 'Agregar disciplina' }).click()
  await page.getByLabel('Disciplina a agregar').selectOption({ label: DISCIPLINA_CROSSFIT.name })
  await page.getByLabel('Créditos a agregar').fill('10')
  await page.getByLabel('Teléfono').fill('2619999999')

  // a) «Guardar» grande: no guarda nada y dice qué falta.
  await guardarGrande(page).click()
  await expect(avisoSinConfirmar(page)).toContainText('No se guardó nada. En Créditos quedó algo sin confirmar:')
  await expect(avisoSinConfirmar(page)).toContainText('CrossFit: 10 créditos sin agregar. Tocá «Agregar» o «Cancelar» en esa fila.')
  await expect(page.getByTestId('fila-agregar-disciplina')).toHaveClass(/border-red-500/)
  await expect(tituloEditar(page)).toBeVisible()
  expect(tables.socios[0].telefono).toBe('2610000000')
  expect(tables.user_credits).toHaveLength(0)

  // b) «Cancelar» grande (el último; la fila tiene el suyo) y la X tampoco cierran.
  await page.getByRole('button', { name: 'Cancelar', exact: true }).last().click()
  await expect(avisoSinConfirmar(page)).toContainText('No se cerró.')
  await expect(tituloEditar(page)).toBeVisible()
  await page.getByRole('button', { name: 'Cerrar', exact: true }).click()
  await expect(tituloEditar(page)).toBeVisible()

  // c) Enter en la cantidad = «Agregar» (no el «Guardar» grande).
  await page.getByLabel('Créditos a agregar').press('Enter')
  await expect(page.getByLabel('Créditos de CrossFit')).toHaveValue('10')
  await expect(avisoSinConfirmar(page)).toHaveCount(0)
  await expect(tituloEditar(page)).toBeVisible()
  expect(tables.user_credits.filter((uc) => uc.discipline_id === DISCIPLINA_CROSSFIT.id).map((uc) => uc.remaining_credits)).toEqual([10])
  expect(tables.socios[0].telefono).toBe('2610000000')

  // Ya sin nada pendiente, «Guardar» guarda y cierra.
  await guardarGrande(page).click()
  await expect(tituloEditar(page)).toHaveCount(0)
  expect(tables.socios[0].telefono).toBe('2619999999')
})

test('2d. número sin su «Guardar» y fecha sin «Guardar fecha» bloquean; al deshacerlos, se puede guardar', async ({ page }) => {
  const socio = socioFicha({
    id: 'e2e-socio-carla',
    nombre: 'Carla',
    apellido: 'Paz',
    dni: '30333555',
    plan: ['CrossFit'],
    fechaVencimiento: sumarDias(HOY, 10),
    ultimoPago: sumarDias(HOY, -20),
    creditos: 10,
  })
  const expiraOriginal = aLasArgentina(sumarDias(HOY, 10), '18:00')
  const tables = tablasCon([socio], [lote(socio, DISCIPLINA_CROSSFIT, 10, expiraOriginal, aLasArgentina(sumarDias(HOY, -20), '10:00'))])
  await loginComoAdmin(page, { tables, rpc: rpcDe(tables) })

  await irASocios(page)
  await page.getByRole('table').getByRole('row', { name: /Carla Paz/ }).getByTitle('Editar').click()
  await expect(tituloEditar(page)).toBeVisible()

  const fechaNueva = sumarDias(HOY, 40)
  await page.getByLabel('Créditos de CrossFit').fill('8')
  await page.getByRole('button', { name: 'Editar vencimiento del plan' }).click()
  await page.getByLabel('Nueva fecha de vencimiento del plan').fill(fechaNueva)

  await guardarGrande(page).click()
  await expect(avisoSinConfirmar(page)).toContainText(
    `Vencimiento del plan: elegiste ${ddmmaaaa(fechaNueva)} sin «Guardar fecha». Tocá «Guardar fecha» o «Cancelar».`,
  )
  await expect(avisoSinConfirmar(page)).toContainText('CrossFit: pusiste 8 (tiene 10) sin tocar su «Guardar». Tocá «Guardar» o volvé a 10.')
  await expect(tituloEditar(page)).toBeVisible()

  // Deshacer las dos cosas: el aviso se va solo.
  await page.getByLabel('Créditos de CrossFit').fill('10')
  await page.getByTestId('editor-fecha-plan').getByRole('button', { name: 'Cancelar' }).click()
  await expect(avisoSinConfirmar(page)).toHaveCount(0)

  await guardarGrande(page).click()
  await expect(tituloEditar(page)).toHaveCount(0)
  expect(tables.user_credits[0].remaining_credits).toBe(10)
  expect(tables.user_credits[0].expires_at).toBe(expiraOriginal)
})

test('3. pendiente y «Guardar» sin tocar nada: `plan` queda igual y el aviso sigue diciendo qué pagó', async ({ page }) => {
  const tables = tablasCon([LEO])
  await loginComoAdmin(page, { tables, rpc: rpcDe(tables) })
  await cargarDesdeElAviso(page, 'Leo Ortiz')

  await guardarGrande(page).click()
  await expect(tituloEditar(page)).toHaveCount(0)

  // Antes quedaba [] (lo activo en la app, que era nada): caso Enrique.
  expect(tables.socios[0].plan).toEqual(['Aparatos'])
  await expect(page.getByRole('list', { name: 'Pagos sin cargar en la app' })).toContainText(
    `Lo que pagó: Aparatos · 0 créditos · hasta el ${ddmmaaaa(FECHA_FICHA)}`,
  )
})

test('4. «Agregar Aparatos» y el lápiz a la fecha de la ficha: lote y ficha con esa fecha, y sale del aviso', async ({ page }) => {
  const tables = tablasCon([LEO])
  await loginComoAdmin(page, { tables, rpc: rpcDe(tables) })
  await cargarDesdeElAviso(page, 'Leo Ortiz')

  await page.getByRole('button', { name: 'Agregar Aparatos' }).click()
  // Sin cerrar el modal: aparece "Vencimiento del plan" con el lápiz.
  await page.getByRole('button', { name: 'Editar vencimiento del plan' }).click()
  await page.getByLabel('Nueva fecha de vencimiento del plan').fill(FECHA_FICHA)
  await page.getByRole('button', { name: 'Guardar fecha' }).click()

  const loteAparatos = () => tables.user_credits.find((uc) => uc.discipline_id === DISCIPLINA_APARATOS.id)
  await expect.poll(() => loteAparatos()?.expires_at).toBe(finDelDiaArgentinaISO(FECHA_FICHA))
  await expect.poll(() => tables.socios[0].fecha_vencimiento).toBe(FECHA_FICHA)
  await expect(page.getByText('Vencimiento del plan:').locator('..')).toContainText(ddmmaaaa(FECHA_FICHA))
  await expect(page.getByTestId('pago-segun-ficha').getByRole('status')).toHaveText(
    'Listo: ya no figura en «Pagos sin cargar en la app».',
  )

  await page.getByRole('button', { name: 'Cerrar', exact: true }).click()
  await expect(page.getByTestId('pendientes-de-cargar')).toHaveCount(0)
})

test('5. lote viejo vigente que no cubre lo pagado: figura, no hay «Agregar Aparatos»; al llevar la fecha a la de la ficha, sale', async ({
  page,
}) => {
  const socio = socioFicha({
    id: 'e2e-socio-maria',
    nombre: 'María',
    apellido: 'Gil',
    dni: '30444666',
    plan: ['Aparatos'],
    ultimoPago: sumarDias(HOY, -3),
  })
  // Aparatos de un plan anterior: creado antes del pago, vence en 5 días (no llega a la fecha pagada).
  const tables = tablasCon(
    [socio],
    [lote(socio, DISCIPLINA_APARATOS, null, aLasArgentina(sumarDias(HOY, 5), '18:00'), aLasArgentina(sumarDias(HOY, -20), '10:00'))],
  )
  await loginComoAdmin(page, { tables, rpc: rpcDe(tables) })

  await cargarDesdeElAviso(page, 'María Gil')
  await expect(page.getByTestId('pago-segun-ficha')).toContainText(`Aparatos · hasta el ${ddmmaaaa(FECHA_FICHA)}`)
  await expect(page.getByText('Vencimiento del plan:')).toBeVisible()
  await expect(page.getByRole('button', { name: 'Agregar Aparatos' })).toHaveCount(0)

  await page.getByRole('button', { name: 'Editar vencimiento del plan' }).click()
  await page.getByLabel('Nueva fecha de vencimiento del plan').fill(FECHA_FICHA)
  await page.getByRole('button', { name: 'Guardar fecha' }).click()

  // Editar la fecha no crea ningún lote: sale por PSC (ahora cubre lo pagado), no por Pendientes-UP.
  await expect(page.getByTestId('pago-segun-ficha').getByRole('status')).toHaveText(
    'Listo: ya no figura en «Pagos sin cargar en la app».',
  )
  expect(tables.user_credits).toHaveLength(1)
  expect(tables.user_credits[0].expires_at).toBe(finDelDiaArgentinaISO(FECHA_FICHA))

  await page.getByRole('button', { name: 'Cerrar', exact: true }).click()
  await expect(page.getByTestId('pendientes-de-cargar')).toHaveCount(0)
})

test('6. caso Leo: lote vigente que cubre lo pagado (creado la noche antes del pago) -- no aparece en el aviso', async ({ page }) => {
  const leo = { ...LEO, ultimo_pago: sumarDias(HOY, -7) }
  const loteLeo = lote(leo, DISCIPLINA_APARATOS, null, finDelDiaArgentinaISO(FECHA_FICHA), aLasArgentina(sumarDias(HOY, -8), '20:32'))
  // Sin PSC figuraba: el lote se creó ANTES de las 00:00 del día del pago.
  expect(new Date(loteLeo.created_at).getTime()).toBeLessThan(new Date(`${leo.ultimo_pago}T00:00:00-03:00`).getTime())

  // Enrique (sin plan) sí figura: el cartel se dibuja, así que si Leo
  // estuviera en la lista diría "2 socios pagaron".
  const tables = tablasCon([leo, ENRIQUE], [loteLeo])
  await loginComoAdmin(page, { tables, rpc: rpcDe(tables) })
  await irASocios(page)

  const cartel = page.getByTestId('pendientes-de-cargar')
  await expect(cartel).toContainText('Enrique Vazquez pagó cuando todavía no tenía cuenta en la app')
  await cartel.getByRole('button', { name: 'Ver quiénes' }).click()
  const lista = page.getByRole('list', { name: 'Pagos sin cargar en la app' })
  await expect(lista.getByRole('listitem')).toHaveCount(1)
  await expect(lista).not.toContainText('Leo Ortiz')
})

test('7. plan vacío: sigue figurando y Editar Socio dice que la ficha no dice qué pagó', async ({ page }) => {
  const tables = tablasCon([ENRIQUE])
  await loginComoAdmin(page, { tables, rpc: rpcDe(tables) })

  await cargarDesdeElAviso(page, 'Enrique Vazquez')
  const recuadro = page.getByTestId('pago-segun-ficha')
  await expect(recuadro).toContainText(`La ficha no dice qué pagó (sin plan) · hasta el ${ddmmaaaa(ENRIQUE.fecha_vencimiento)}.`)
  await expect(recuadro).toContainText('Preguntale al socio qué pagó antes de cargar.')
})
