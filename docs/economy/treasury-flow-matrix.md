# Matriz de flujos monetarios de Spacetica

Auditoría e implementación: 27 de diciembre de 2026. Alcance: tesorerías por sistema, naves, carteras de tripulantes, depósitos, préstamos, NPC, P2P, misiones y transporte interestelar.

## Convenciones

- **Caja de tesorería**: variación inmediata del saldo líquido de `bank_treasuries.treasury_credits`.
- **Patrimonio financiero**: activos por préstamos, pasivos por depósitos y resultado financiero/fiscal.
- **Oferta monetaria**: variación de créditos entre cuentas. Una transferencia no crea ni destruye créditos.
- **Escrow**: cuenta restringida que conserva los créditos mientras una orden o contrato está pendiente.
- Los importes se expresan en créditos (UN).

## Matriz de flujos

| Operación | Origen → destino | Caja de tesorería | Efecto patrimonial | Oferta monetaria | Registro |
|---|---|---:|---|---|---|
| Dotación inicial | Emisor → tesorería del sistema | +5.000.000 | Capitalización inicial del sistema | Creación | Ledger permanente, canal system |
| NPC compra al jugador | Tesorería → nave | −importe | Efectivo cambia por inventario NPC | Transferencia | Ledger permanente, canal market/workshop |
| NPC vende en mercado/taller | Nave → tesorería + sumidero NPC | +margen | Ingreso del margen comercial | Destrucción de la parte base | Ledger permanente; se conservan los seis casos históricos no reconciliados |
| Compra de módulo | Nave → tesorería + proveedor/sumidero | +margen | La nave incorpora un módulo | Destrucción de la parte no ingresada | Ledger bancario permanente |
| Contratación | Nave → tesorería del sistema de contratación | +coste | Ingreso por contratación | Transferencia | Ledger bancario permanente |
| Nómina | Nave → cartera del tripulante | 0 | Baja saldo de nave y aumenta cartera del tripulante | Transferencia | Ledger bancario permanente con contrapartida crew |
| Depósito | Nave → tesorería | +principal | Aumentan efectivo y pasivo por depósitos | Transferencia | Ledger bancario permanente |
| Interés de depósito devengado | Resultado → pasivo del depositante | 0 inmediato | Aumenta pasivo y reduce resultado | Sin cambio | Ledger registra pasivo y resultado |
| Retirada de depósito | Tesorería → nave | −importe | Disminuye pasivo por depósitos | Transferencia | Ledger bancario permanente |
| Desembolso de préstamo | Tesorería → nave | −principal | Aumenta activo por préstamo | Transferencia | Ledger registra activo financiero |
| Interés de préstamo devengado | Deudor → activo por cobrar | 0 inmediato | Aumenta activo y resultado financiero | Sin cambio | Ledger registra activo e ingreso devengado |
| Pago de interés | Nave → tesorería | +interés | Reduce interés por cobrar; reconoce solo interés nuevo como resultado | Transferencia | Ledger bancario permanente |
| Amortización de principal | Nave → tesorería | +principal | Disminuye activo por préstamo | Transferencia | Ledger bancario permanente |
| Orden P2P de compra | Nave → escrow P2P | 0 | Efectivo disponible pasa a activo restringido del jugador | Transferencia | Ledger permanente |
| Liquidación P2P | Escrow → vendedor + tesorería + comprador (reembolso) | +comisión | Vendedor recibe neto; comprador recupera mejora de precio | Transferencia | Ledger permanente; cero ejecuciones observadas |
| Recompensa de misión de demanda | Tesorería → escrow → nave | −reserva al aceptar; sin segundo débito al pagar | Se reconoce el gasto al liquidar el contrato | Transferencia | Reserva y liquidación registradas en ledger |
| Cancelación de misión | Escrow → tesorería; nave → tesorería (multa) | +reserva liberada + multa | Se devuelve la reserva; la multa es ingreso | Transferencia | Ledger bancario permanente |
| Billete de transporte | Nave → operador externo | 0 | Pago por servicio externo | Transferencia a sector externo | Ledger permanente con contrapartida externa |
| Reembolso de transporte | Operador externo → nave | 0 | Reversión parcial del pago | Transferencia | Ledger permanente |
| Multa por cancelación de transporte | Operador externo → tesorería | +multa | Ingreso fiscal | Transferencia | Ledger permanente |
| Dotación inicial de nave | Emisor → nave | 0 | Aumenta efectivo del jugador | Creación | Ledger bancario permanente |
| Concesión administrativa | Emisor → nave | 0 | Aumenta efectivo del jugador | Creación | Ledger bancario permanente si se registra mediante bank_transactions |
| Recompensa de rescate | Sin flujo de liquidación identificado | 0 | No hay obligación liquidada ni pago | Sin cambio actualmente | Pendiente de definir financiador y evento de rescate completado |

## Libro mayor permanente

El ledger NPC fue renombrado a `private.system_credit_supply_ledger` y ampliado para registrar movimientos de mercado, taller y banco. `bank_transactions` continúa siendo el historial personal limitado a 50 movimientos; ya no es la única fuente de auditoría del sistema.

Cada fila permanente registra, como mínimo:

- Variación de tesorería, nave, cartera de tripulante, escrow y sector externo.
- Créditos creados y destruidos, sujetos a una restricción de conservación.
- Variación del activo por préstamos.
- Variación del pasivo por depósitos.
- Resultado financiero/fiscal de tesorería.

La restricción de conservación es:

`tesorería + nave + tripulación + escrow + sector_externo
= créditos_creados - créditos_destruidos`

La ecuación se aplica a las variaciones de cada operación. Los movimientos patrimoniales de préstamos y depósitos se registran aparte y no se confunden con emisión monetaria.

## Evidencia y conciliación

Estado inmediatamente después de la migración:

| Indicador | Valor |
|---|---:|
| Tesorerías | 1.331 |
| Saldo agregado de tesorerías | 6.655.334.883 UN |
| Filas del ledger permanente | 1.538 |
| Créditos creados registrados | 6.655.161.780 UN |
| Créditos destruidos registrados | 1.433.232 UN |
| Variación acumulada de tesorería en el ledger | 6.654.964.987 UN |
| Violaciones de conservación | 0 |
| Diferencia histórica no reconciliada | 369.896 UN |

La diferencia de 369.896 UN no se corrige artificialmente. El ledger anterior no registraba operaciones bancarias y `bank_transactions` elimina movimientos antiguos al superar el límite de 50 por jugador. Los movimientos previos ya eliminados no se pueden reconstruir con certeza. El nuevo ledger captura los flujos futuros y se hizo backfill de los movimientos personales que todavía estaban retenidos.

Otros datos observados:

- La dotación inicial registrada es de 6.655.000.000 UN.
- Las ventas NPC han destruido 1.415.232 UN; el margen comercial registrado es 141.306 UN.
- Las compras NPC a jugadores retiraron 282.507 UN de tesorería.
- Hay seis operaciones NPC históricas no reconciliadas por 40.136 UN. Se preservaron sin inventar contrapartidas.
- La compra de módulo observada registra 19.800 UN pagados, 1.800 UN ingresados a tesorería y 18.000 UN destruidos.
- Nóminas registradas: 22.698 UN transferidas a carteras de tripulantes.
- La recompensa histórica de misión por 111.780 UN se conserva como emisión, porque se pagó antes de la nueva regla.
- No había misiones de demanda aceptadas al aplicar la migración; no se descontó dinero de jugadores ni se modificó el saldo de las tesorerías por contratos preexistentes.
- No hay ejecuciones P2P registradas; el escrow y la liquidación están instrumentados, pero falta validación con operaciones reales.
- No se identificó un flujo que liquide recompensas de rescate.

## Reglas implementadas y límites

1. Las recompensas nuevas de misiones de demanda se financian con la tesorería del sistema de origen. La aceptación reserva el total; la entrega lo transfiere al jugador; la cancelación devuelve la reserva y cobra la multa por separado. Si no hay liquidez suficiente, la aceptación falla sin alterar la oferta.
2. El escrow de órdenes P2P se trata como saldo del jugador, no como gasto. La mejora de precio se devuelve y no se duplica el débito de compra.
3. El transporte se contabiliza contra el sector externo del operador.
4. La nómina se registra como transferencia nave → cartera de tripulante.
5. Se conserva la regla actual de destrucción de la parte base en ventas NPC. No se cambió el modelo de precios.
6. Las recompensas de rescate permanecen sin pago hasta definir quién las financia y cuál es el evento de liquidación.
7. No se reescribieron saldos históricos ni se forzó la conciliación de operaciones antiguas.

## Criterios de aceptación

- Cada flujo nuevo genera un registro permanente, atómico e idempotente.
- Las variaciones de cuentas coinciden con créditos creados menos destruidos.
- Préstamos y depósitos actualizan sus activos y pasivos sin alterar artificialmente la oferta monetaria.
- Las reservas de misiones y P2P no desaparecen ni se cuentan dos veces.
- El saldo de tesorería puede reconstruirse con el saldo inicial y los movimientos permanentes posteriores a la migración.
- Los datos históricos no reconciliados permanecen identificados.
- No se incorporan tablas, funciones, columnas ni componentes sin uso.
