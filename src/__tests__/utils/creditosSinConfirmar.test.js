import { describe, it, expect } from 'vitest'
import { creditosSinConfirmar } from '../../utils/creditosSinConfirmar'

// Tanda PSC (parte 1) -- qué quedó a medio cargar en Créditos de Editar Socio.
// Caso real: Seba eligió CrossFit, puso 10 en «Agregar disciplina» y tocó el
// «Guardar» grande sin tocar «Agregar»: no se cargó nada y no hubo aviso.

const CROSSFIT = { disciplina: 'CrossFit', disciplineId: 'd-crossfit', remainingCredits: 10 }
const BOXEO = { disciplina: 'Boxeo', disciplineId: 'd-boxeo', remainingCredits: 6 }

describe('creditosSinConfirmar', () => {
  it('sin nada abierto ni tipeado: lista vacía', () => {
    expect(creditosSinConfirmar({ filas: [CROSSFIT, BOXEO] })).toEqual([])
    expect(creditosSinConfirmar()).toEqual([])
  })

  it('caso Leo: fila «Agregar» con CrossFit y 10', () => {
    expect(creditosSinConfirmar({ agregar: { disciplina: 'CrossFit', cantidad: '10' } })).toEqual([
      { clave: 'agregar', texto: 'CrossFit: 10 créditos sin agregar. Tocá «Agregar» o «Cancelar» en esa fila.' },
    ])
  })

  it('fila «Agregar» con 1: en singular', () => {
    expect(creditosSinConfirmar({ agregar: { disciplina: 'Boxeo', cantidad: '1' } })[0].texto).toBe(
      'Boxeo: 1 crédito sin agregar. Tocá «Agregar» o «Cancelar» en esa fila.',
    )
  })

  it('fila «Agregar» con disciplina y sin cantidad, o con cantidad y sin disciplina: también cuenta', () => {
    expect(creditosSinConfirmar({ agregar: { disciplina: 'CrossFit', cantidad: '' } })[0].texto).toBe(
      'CrossFit: elegida sin poner los créditos. Poné los créditos y tocá «Agregar», o tocá «Cancelar» en esa fila.',
    )
    expect(creditosSinConfirmar({ agregar: { disciplina: '', cantidad: '10' } })[0].texto).toBe(
      'Agregar disciplina: pusiste 10 créditos sin elegir la disciplina. Elegila y tocá «Agregar», o tocá «Cancelar» en esa fila.',
    )
  })

  it('fila «Agregar» abierta pero vacía (o solo espacios): no cuenta', () => {
    expect(creditosSinConfirmar({ agregar: { disciplina: '', cantidad: '' } })).toEqual([])
    expect(creditosSinConfirmar({ agregar: { disciplina: '', cantidad: '   ' } })).toEqual([])
  })

  it('número de una fila distinto al saldo, sin su «Guardar»', () => {
    expect(creditosSinConfirmar({ filas: [CROSSFIT, BOXEO], editados: { 'd-boxeo': '8' } })).toEqual([
      { clave: 'fila:d-boxeo', texto: 'Boxeo: pusiste 8 (tiene 6) sin tocar su «Guardar». Tocá «Guardar» o volvé a 6.' },
    ])
  })

  it('número tipeado igual al saldo, vacío, o de una fila que ya no está: no cuenta', () => {
    expect(creditosSinConfirmar({ filas: [BOXEO], editados: { 'd-boxeo': '6' } })).toEqual([])
    expect(creditosSinConfirmar({ filas: [BOXEO], editados: { 'd-boxeo': ' 06 ' } })).toEqual([])
    expect(creditosSinConfirmar({ filas: [BOXEO], editados: { 'd-boxeo': '' } })).toEqual([])
    expect(creditosSinConfirmar({ filas: [BOXEO], editados: { 'd-kick': '3' } })).toEqual([])
  })

  it('número no válido (decimal o texto): cuenta, no se puede guardar así', () => {
    expect(creditosSinConfirmar({ filas: [BOXEO], editados: { 'd-boxeo': '6.5' } })).toHaveLength(1)
    expect(creditosSinConfirmar({ filas: [BOXEO], editados: { 'd-boxeo': 'abc' } })).toHaveLength(1)
  })

  it('fecha elegida distinta a la del plan, sin «Guardar fecha»', () => {
    expect(creditosSinConfirmar({ fecha: { nueva: '2027-01-15', actual: '2027-01-02' } })).toEqual([
      {
        clave: 'fecha',
        texto: 'Vencimiento del plan: elegiste 15/01/2027 sin «Guardar fecha». Tocá «Guardar fecha» o «Cancelar».',
      },
    ])
  })

  it('editor de fecha abierto con la misma fecha, o vacío: no cuenta', () => {
    expect(creditosSinConfirmar({ fecha: { nueva: '2027-01-02', actual: '2027-01-02' } })).toEqual([])
    expect(creditosSinConfirmar({ fecha: { nueva: '', actual: '2027-01-02' } })).toEqual([])
  })

  it('algo guardándose', () => {
    expect(creditosSinConfirmar({ guardando: 'CrossFit' })).toEqual([
      { clave: 'guardando', texto: 'Se está guardando CrossFit, esperá un segundo.' },
    ])
  })

  it('todo junto: en el orden en que se ve (fecha, filas, «Agregar», guardando)', () => {
    const claves = creditosSinConfirmar({
      filas: [CROSSFIT, BOXEO],
      editados: { 'd-crossfit': '12', 'd-boxeo': '8' },
      agregar: { disciplina: 'Kickstrike', cantidad: '4' },
      fecha: { nueva: '2027-01-15', actual: '2027-01-02' },
      guardando: 'Aparatos',
    }).map((p) => p.clave)
    expect(claves).toEqual(['fecha', 'fila:d-crossfit', 'fila:d-boxeo', 'agregar', 'guardando'])
  })
})
