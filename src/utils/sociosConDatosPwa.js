import { estadoOperativoSocio } from './socioMetrics'
import {
  fetchAvataresYNiveles,
  fetchCreditosPorDisciplina,
  fetchMembresiasVigentesPorDni,
  fetchTodosLosSocios,
} from './fichaSocioPwa'

// Tanda A -- UNA sola manera de cargar y de decidir quién es "activo", para
// Home, Socios y Reportes.
//
// Por qué existe (caso real, Reportes vs Socios diferían en 1): las tres
// pantallas ya llamaban a la misma estadoOperativoSocio(), pero cada una le
// pasaba DATOS distintos. Socios y Home traían `socios` sin paginar (tope de
// 1000 de Supabase, con 1016 socios en producción) y Reportes sí paginaba:
// un socio activo que caía fuera de las primeras 1000 filas contaba en
// Reportes y no en Socios. Además Socios/Home calculaban el número ANTES de
// que llegaran créditos y Aparatos (71 -> 102 a los segundos).
//
// Ahora las tres pantallas:
//   1. cargan con cargarSociosConDatosPwa() -- TODOS los socios, paginados, y
//      sus créditos/Aparatos reales, todo junto; si cualquier parte falla,
//      LANZA (R5): nunca se devuelve una lista cortada ni un Map vacío;
//   2. arman cada socio con combinarSocioConPwa();
//   3. deciden con esSocioActivo() / estadoOperativoSocio().
// Si las tres usan esto, no pueden volver a diferir.

// Lo que necesita estadoOperativoSocio() además de la fila de `socios`.
// `aparatosVigenteReal` es TRI-ESTADO (true | false | undefined, ver
// fetchMembresiasVigentesPorDni): se pasa CRUDO, nunca coercionado.
export function combinarSocioConPwa(socio, { creditosPorDni, membresias }) {
  return {
    ...socio,
    creditosPwaPorDisciplina: creditosPorDni.get(socio.dni) ?? [],
    aparatosVigenteReal: membresias.vigentePorDni.get(socio.dni),
    membresiasVigentes: membresias.disciplinasPorDni.get(socio.dni) ?? [],
  }
}

// La ÚNICA definición de "socio activo" del panel.
export function esSocioActivo(socioCombinado, fechaReferencia = new Date()) {
  return estadoOperativoSocio(socioCombinado, fechaReferencia) === 'activo'
}

// Créditos + Aparatos (+ avatar/nivel si `conNiveles`) de esos DNIs, todo con
// `lanzarSiFalla`: o llega todo, o se lanza. `signal` (opcional): abortarlo
// cancela los pedidos en curso.
export async function cargarDatosPwaDeSocios(dnis, { conNiveles = false, signal } = {}) {
  const opciones = { lanzarSiFalla: true, signal }
  const [creditosPorDni, membresias, gamificacionPorDni] = await Promise.all([
    fetchCreditosPorDisciplina(dnis, opciones),
    fetchMembresiasVigentesPorDni(dnis, opciones),
    conNiveles ? fetchAvataresYNiveles(dnis, opciones) : Promise.resolve(new Map()),
  ])
  return { creditosPorDni, membresias, gamificacionPorDni }
}

export class ErrorCargaSocios extends Error {}

// TODOS los socios (paginados, orden fijo por id) + sus datos de la app.
// Lanza ErrorCargaSocios si falla la tabla `socios`, o el error de la parte
// de la app que haya fallado. `signal` (opcional): abortarlo cancela los
// pedidos en curso.
export async function cargarSociosConDatosPwa({ conNiveles = false, signal } = {}) {
  const { data, error } = await fetchTodosLosSocios({ signal })
  if (error) throw new ErrorCargaSocios(`No se pudieron cargar los socios: ${error.message}`)
  const filas = data ?? []
  const datos = await cargarDatosPwaDeSocios(
    filas.map((s) => s.dni),
    { conNiveles, signal },
  )
  return { filas, ...datos }
}

// Límite de tiempo de la carga completa de Socios. Ni el navegador ni
// supabase-js le ponen un límite a un pedido: uno que nunca contesta
// (conexión colgada) dejaba la pantalla en "Cargando socios…" para siempre,
// sin botón para salir (caso real, video de Seba). Una carga normal tarda
// unos pocos segundos; 25 s deja margen para una conexión lenta y para los
// reintentos de supabase-js (hasta 7 s por pedido que falla).
export const LIMITE_CARGA_SOCIOS_MS = 25_000

export class ErrorTiempoAgotado extends Error {}

// Espera `promesa` hasta `ms`. Si no terminó, rechaza con ErrorTiempoAgotado
// y aborta `controlador`, así los pedidos que seguían colgados se cancelan.
// Si la promesa original contesta después, su respuesta se descarta.
export function conLimiteDeTiempo(promesa, ms, controlador) {
  let temporizador
  const limite = new Promise((_, rechazar) => {
    temporizador = setTimeout(() => {
      rechazar(new ErrorTiempoAgotado(`La carga tardó más de ${ms / 1000} s.`))
      controlador?.abort()
    }, ms)
  })
  return Promise.race([promesa, limite]).finally(() => clearTimeout(temporizador))
}
