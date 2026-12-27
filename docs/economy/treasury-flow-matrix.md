# Matriz de flujos monetarios de Spacetica

Auditoría de referencia: 27 de diciembre de 2026. Alcance: tesorerías por sistema, saldos de naves, carteras de tripulantes, depósitos, préstamos, NPC, P2P, misiones y transporte interestelar.

## Convenciones contables

- **Caja**: variación inmediata del saldo líquido de la tesorería del sistema.
- **Patrimonio**: variación de activos financieros, pasivos o resultado. Una transferencia de caja no es automáticamente un ingreso ni un gasto.
- **Oferta monetaria**: créditos creados, destruidos o transferidos entre cuentas. La transferencia entre cuentas no altera la oferta.
- **Escrow**: saldo segregado temporalmente; sigue siendo una cuenta monetaria, aunque no esté disponible en la cartera de origen.
- Los importes de esta matriz se expresan en créditos (UN).

## Matriz operativa

| Operación | Origen → destino | Caja de tesorería | Efecto patrimonial | Oferta monetaria | Estado observado |
|---|---|---:|---|---|---|
| Dotación inicial | Emisor del universo → tesorería del sistema | +5.000.000 | Aumenta el efectivo inicial del sistema | Creación | Registrada en el ledger NPC |
| NPC compra al jugador | Tesorería → nave | −importe | Tesorería cambia efectivo por inventario; nave cambia inventario por efectivo | Transferencia | Registrada |
| NPC vende en mercado | Nave → tesorería + sumidero comercial | +margen | Nave cambia efectivo por mercancía; el margen es ingreso del sistema | Destrucción de la parte base | Registrada |
| NPC vende en taller | Nave → tesorería + sumidero comercial | +margen | Igual que la venta NPC de mercado | Destrucción de la parte base | Registrada |
| Compra de módulo en astillero | Nave → tesorería + proveedor/sumidero externo | +margen | Nave incorpora un módulo; tesorería reconoce el margen | Destrucción de la parte no ingresada | Registro bancario, no ledger NPC |
| Contratación de tripulante | Nave → tesorería del sistema de contratación | +coste | Transferencia de efectivo; la nave incorpora capacidad laboral | Transferencia | Trigger y bank_transactions |
| Nómina | Nave → cartera personal del tripulante | 0 | Disminuye efectivo de nave y aumenta cartera del tripulante | Transferencia | Bank transaction registra la salida; falta contrapartida de cartera en el ledger de oferta |
| Depósito | Nave → tesorería | +principal | Aumenta efectivo y pasivo por depósitos | Transferencia | Registrada en bank_transactions |
| Interés de depósito devengado | Resultado de tesorería → pasivo del depositante | 0 inmediato | Aumenta pasivo y reconoce gasto financiero | Sin cambio hasta pago | Registrado como devengo |
| Retirada de depósito | Tesorería → nave | −retirada | Disminuye pasivo por depósitos | Transferencia | Registrada en bank_transactions |
| Desembolso de préstamo | Tesorería → nave | −principal | Disminuye caja y aumenta activo por préstamo | Transferencia | Registrada en bank_transactions |
| Interés de préstamo devengado | Deudor → activo financiero de tesorería | 0 inmediato | Aumenta interés por cobrar y resultado financiero | Sin cambio hasta pago | Registrado como devengo |
| Pago de interés de préstamo | Nave → tesorería | +interés | Se cobra el activo financiero; el interés nuevo es ingreso | Transferencia | Registrado en bank_transactions |
| Amortización de principal | Nave → tesorería | +principal | Disminuye el activo por préstamo | Transferencia | Registrada en bank_transactions |
| Comisión P2P | Comprador/escrow → vendedor + tesorería | +comisión | Ingreso por intermediación; el vendedor recibe neto | Transferencia | Función implementada; cero ejecuciones observadas |
| Reserva de compra P2P | Nave → escrow de orden | 0 | Efectivo disponible pasa a saldo restringido del mismo jugador | Transferencia | Se conserva en la orden; no hay journal completo de la reserva |
| Liquidación P2P | Escrow → comprador (reembolso) + vendedor + tesorería | +comisión | Se liquida el intercambio y la comisión | Transferencia | Sin ejecuciones observadas |
| Recompensa de misión de demanda | Emisión del sistema → nave | 0 actualmente | Aumenta efectivo de la nave | Creación actualmente | **Desajuste: no se debita la tesorería** |
| Cancelación de misión | Nave → tesorería | +multa | Ingreso fiscal; disminuye efectivo del jugador | Transferencia | Registrada en bank_transactions |
| Billete de transporte | Nave → operador externo | 0 | Pago por servicio externo | Transferencia a sector externo | Registrado en bank_transactions |
| Reembolso de transporte | Operador externo → nave | 0 | Reversión parcial del pago | Transferencia | Registrado en bank_transactions |
| Multa por cancelación de transporte | Operador externo → tesorería | +multa | Ingreso fiscal | Transferencia | Registrada en bank_transactions |
| Asignación inicial de créditos | Emisor → nave | 0 | Aumenta efectivo del jugador | Creación | Registrada en bank_transactions |
| Concesión administrativa | Emisor → nave | 0 | Aumenta efectivo del jugador | Creación | Existe tipo de evento; revisar todos sus puntos de uso |

## Fórmulas de conservación

Para un flujo completo:

`tesorería + naves + carteras_tripulación + escrow + sector_externo
= créditos_creados - créditos_destruidos`

La igualdad se evalúa sobre las variaciones del flujo, no sobre saldos absolutos. Los movimientos de activos y pasivos (préstamos y depósitos) se registran aparte: no deben confundirse con emisión monetaria.

## Evidencia de base de datos

- Hay 1.331 tesorerías, cada una con dotación inicial de 5.000.000 UN.
- La suma actual de tesorerías es 6.655.334.883 UN.
- El ledger NPC contiene 1.331 dotaciones iniciales y los flujos de mercado/taller.
- En el ledger NPC se observan 1.415.232 UN destruidas por ventas NPC; el margen acumulado de esas ventas es 141.306 UN.
- Las compras NPC a jugadores retiraron 282.507 UN de tesorería.
- Hay seis operaciones históricas no reconciliadas por 40.136 UN.
- El ledger NPC no contiene depósitos, préstamos, nóminas, módulos, multas ni transporte.
- bank_transactions conserva como máximo 50 movimientos por jugador. Por ello no sirve como libro mayor permanente del sistema.
- La suma de caja de tesorería no se puede reconstruir con el ledger NPC y los bank_transactions retenidos. La diferencia aritmética actual entre ambos totales es 476.084 UN, pero no debe etiquetarse como dinero perdido: incluye operaciones bancarias que el ledger NPC no contempla y movimientos históricos que ya no están en bank_transactions.
- La tabla P2P no tiene ejecuciones registradas; por tanto, la comisión y liquidación no tienen validación operativa con datos reales.
- La tabla de rescates tiene un campo reward_credits, pero no se identificó un flujo de liquidación de recompensas.

## Decisiones recomendadas para la implementación

1. Mantener una sola contabilidad permanente de movimientos monetarios del sistema, con cuentas explícitas para tesorería, nave, tripulación, escrow y sector externo. bank_transactions debe seguir siendo el historial personal limitado, no el libro mayor.
2. Registrar por separado variaciones de caja, activos, pasivos, patrimonio y oferta monetaria.
3. Financiar las recompensas de misiones de demanda con la tesorería del sistema de origen. Reservar el importe al aceptar el contrato; liberar la reserva a la nave al completarlo; devolverla a tesorería al cancelar. La multa de cancelación sigue siendo un flujo separado.
4. Tratar el billete y el reembolso del transporte como movimientos contra una cuenta externa del operador, no como emisión o destrucción.
5. Registrar la nómina como transferencia nave → cartera de tripulante.
6. Registrar P2P como escrow → vendedor/comisión/reembolso, sin duplicar el débito de la nave ni la comisión.
7. No pagar recompensas de rescate hasta definir quién las financia y qué evento constituye el rescate completado.
8. Mantener el comportamiento actual de destrucción monetaria en ventas NPC solo si se confirma como regla económica intencional; no sustituirlo por ingresos íntegros a tesorería.
9. No modificar saldos históricos ni inferir contrapartidas ausentes. Los movimientos antiguos no reconciliados deben permanecer identificados como tales.

## Criterios de aceptación

- Cada operación nueva produce un registro permanente, idempotente y atómico con sus contrapartidas.
- La suma de variaciones de cuentas coincide con créditos creados menos créditos destruidos.
- Préstamos y depósitos cuadran con sus activos y pasivos.
- Las reservas P2P y de misiones no desaparecen ni se cuentan dos veces.
- Los saldos de tesorería se pueden reconstruir desde el saldo inicial más los movimientos permanentes.
- Los movimientos antiguos no se reescriben ni se alteran para forzar una conciliación.
- No se introducen tablas, funciones, columnas o componentes sin consumidores reales.
