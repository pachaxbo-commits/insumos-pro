> Cierre posterior: [QA integral de PR #36](CIERRE_PR36_MICA_20261220.md) y [publicación/recuperación](PUBLICACION_CONTROLADA_PR36.md). Este documento conserva el estado del 17/12.

> Actualización 17/12/2026: existe una implementación en la rama de QA `codex/correcciones-operativas-20261217`, aún no publicada. Véase [informe y límites](CORRECCIONES_OPERATIVAS_20261217.md). El texto siguiente describe el baseline de Production 152.

# Propuesta mínima: unidades físicas por lote (NO implementada)

## Límite comprobado

`products.stock_current` es un saldo numérico por producto. `inventory_lots` guarda cantidades y costo unitario, pero no `physical_unit_id`. La selección FIFO y los consumos trabajan con cantidad por producto; los movimientos no constituyen un ledger con unidad física propia por cada lote. Por eso no se puede cargar un lote de 45 KG y sumarlo a un saldo histórico de UNIDADES sin cambiar el significado de los datos.

El peso documental de #35 no resuelve ese límite y no se presenta como un saldo KG. La simplificación de etiquetas tampoco lo modifica. No se duplican productos como alternativa.

## Diseño mínimo a revisar

1. Congelar unidad física y factor/snapshot en cada lote nuevo, movimiento y consumo; los costos quedan expresados por esa unidad física explícita.
2. Filtrar la asignación FIFO por unidad física compatible. KG/LIBRA/ARROBA pueden normalizarse con equivalencias físicas verificadas; UNIDAD no se convierte a masa por el nombre del producto, por un saco anterior o por un peso documental agregado.
3. Derivar disponibilidades por producto y unidad desde una fuente única de movimientos/lotes. No mantener otro saldo KG que se actualice independientemente del saldo UNIDAD. La API de stock devolvería cantidades por unidad, no una suma entre dimensiones.
4. Conservar `stock_current` como compatibilidad del inventario original durante una transición definida. Ningún consumidor debe interpretarlo como suma de KG y UNIDADES. Retirarlo o cambiar su función requiere migrar todos los lectores y escritores.
5. Compras, preparación, entrega, conciliaciones, reversión, rectificaciones y recibos deben transportar la unidad del consumo y sus costos. El usuario seguiría indicando solo unidad comercial y cantidad física cuando falte; los detalles de selección de lote permanecerían internos.
6. Resolver unidades de lotes históricos únicamente desde snapshots/documentación autoritativa. Los casos ambiguos quedan pendientes de revisión administrativa; no se deducen por similitud de nombres ni se reetiquetan consumos FIFO o recibos emitidos.

## Cambios que necesitan autorización expresa

- Nuevas columnas y restricciones de unidad en lotes, movimientos y consumos.
- Adaptación de los RPC de ingresos, descuentos FIFO, conciliación, reversión y rectificación para asignar y conservar unidades.
- Sustitución progresiva del saldo escalar por la proyección por unidad y actualización de sus consumidores, reportes y exportaciones.
- Plan de conciliación de existencias, costos y lotes históricos, con respaldo, simulación, discrepancias y aprobación caso por caso.
- Tratamiento de aperturas/ajustes necesarios y de registros cuya unidad histórica no pueda probarse.
- Cualquier migración o regularización en Production.

## Riesgos y criterio de aprobación

El riesgo principal es reinterpretar un saldo o costo antiguo en otra dimensión, descontar dos veces un empaque y su peso, o incluir en un mismo FIFO lotes con costos por unidades incompatibles. La aprobación exige ensayar productos con ambos tipos de lote, remanentes parciales, múltiples consumos, rectificaciones y reversión; comprobar saldos/costos por unidad antes/después y demostrar que recibos emitidos y movimientos originales siguen intactos.

Hasta entonces, PIMENTÓN mantiene su inventario original en UNIDAD. SACO y KG pueden conservarse como información comercial/documental; el ingreso o descuento real necesita el conteo correspondiente en UNIDADES. No existe un nuevo saldo KG en esta entrega.
