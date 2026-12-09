import { formatFecha } from './fecha'

// Tanda PSC (parte 1) -- qué quedó a medio cargar en "Créditos" de Editar
// Socio. Caso real (video de Seba, Leo Ortiz): eligió CrossFit, puso 10 en la
// fila de «Agregar disciplina», tocó el «Guardar» grande sin tocar «Agregar»
// y no se cargó nada, sin ningún aviso. Con esta lista, NuevoSocioModal no
// se cierra (Guardar, Cancelar, X) mientras quede algo acá.
//
// Pura, sin React: recibe el estado del editor y devuelve [{ clave, texto }]
// en el orden en que se ve en pantalla. `clave` identifica la fila para
// marcarla en rojo: 'fecha', 'fila:<disciplineId>', 'agregar', 'guardando'.
//
// - `fecha`: { nueva, actual } ('YYYY-MM-DD') solo si el editor de
//   "Vencimiento del plan" está abierto; cuenta si eligió otra fecha.
// - `filas` + `editados`: { [disciplineId]: texto tipeado } solo de las filas
//   que se tocaron; cuenta si el número es distinto al saldo real.
// - `agregar`: { disciplina, cantidad } solo si la fila «Agregar disciplina»
//   está abierta; cuenta si eligió disciplina o puso cantidad.
// - `guardando`: nombre de lo que se está guardando ahora (o null).
//
// Un campo vacío no cuenta: no hay nada tipeado que se pueda perder.
export function creditosSinConfirmar({ filas = [], editados = {}, agregar = null, fecha = null, guardando = null } = {}) {
  const pendientes = []

  if (fecha && fecha.nueva && fecha.nueva !== fecha.actual) {
    pendientes.push({
      clave: 'fecha',
      texto: `Vencimiento del plan: elegiste ${formatFecha(fecha.nueva)} sin «Guardar fecha». Tocá «Guardar fecha» o «Cancelar».`,
    })
  }

  for (const fila of filas) {
    const texto = (editados[fila.disciplineId] ?? '').trim()
    if (texto === '') continue
    if (Number(texto) === fila.remainingCredits) continue
    pendientes.push({
      clave: `fila:${fila.disciplineId}`,
      texto: `${fila.disciplina}: pusiste ${texto} (tiene ${fila.remainingCredits}) sin tocar su «Guardar». Tocá «Guardar» o volvé a ${fila.remainingCredits}.`,
    })
  }

  if (agregar) {
    const disciplina = (agregar.disciplina ?? '').trim()
    const cantidad = (agregar.cantidad ?? '').trim()
    const creditos = cantidad === '1' ? '1 crédito' : `${cantidad} créditos`
    if (disciplina && cantidad) {
      pendientes.push({
        clave: 'agregar',
        texto: `${disciplina}: ${creditos} sin agregar. Tocá «Agregar» o «Cancelar» en esa fila.`,
      })
    } else if (disciplina) {
      pendientes.push({
        clave: 'agregar',
        texto: `${disciplina}: elegida sin poner los créditos. Poné los créditos y tocá «Agregar», o tocá «Cancelar» en esa fila.`,
      })
    } else if (cantidad) {
      pendientes.push({
        clave: 'agregar',
        texto: `Agregar disciplina: pusiste ${creditos} sin elegir la disciplina. Elegila y tocá «Agregar», o tocá «Cancelar» en esa fila.`,
      })
    }
  }

  if (guardando) {
    pendientes.push({ clave: 'guardando', texto: `Se está guardando ${guardando}, esperá un segundo.` })
  }

  return pendientes
}
