> Cierre posterior: [QA integral de PR #36](CIERRE_PR36_MICA_20261220.md) y [publicación/recuperación](PUBLICACION_CONTROLADA_PR36.md). Este documento conserva el estado del 17/12.

# Correcciones operativas — QA, sin publicación

Base: main `aeaa4a4c2ac44d73d816db54b7a72373d70700b0`, 152 migraciones. Rama `codex/correcciones-operativas-20261217`.

## Hoja de Provisión

Se elimina la tabla «Pedido comercial», su impresión y su hoja Excel adicional. La tabla original conserva colores, encabezados, notas, columnas y pie. Las celdas de clientes contienen números centrados. Se agrupa por producto, unidad/presentación comercial capturada; se suman cantidades comerciales, nunca peso o preparación. Entregado y Pendiente conservan cantidades comerciales persistidas.

El stock se asigna una sola vez entre filas compatibles de una misma base: primero unidades base, después las otras presentaciones fijas. La última fila compatible muestra el remanente. Así no se ofrece el mismo saldo dos veces. Presentaciones variables o incompatibles muestran «—» en stock y provisión; esto no impide mostrar solicitado/entregado/pendiente. Los saldos de bases independientes tampoco se suman.

Aceptación autenticada: NARANJA 10+5=15; PAPA HOLANDESA MEDIANA 2 ARROBA; PIMENTÓN ROJO 7 UNIDAD; TOMATE 5 KG y 2 CAJA en filas independientes del mismo color. Pantalla, Excel y PDF en `qa-correcciones-20261217/`.

## Recibos

Causa comprobada: la lectura de referencias descartaba unidades `legacy_dump` aun cuando el snapshot referenciado conservaba una conversión válida. Se admite esa evidencia únicamente para el recibo y producto correspondientes, verificando cantidad, factor, base y catálogo físico vigente. Una presentación debe tener snapshot con identificador; una unidad universal debe conciliar su factor con el catálogo. No se regulariza ninguna unidad antigua.

La referencia comparte una función entre tabla, diálogo y Excel interno: total de esta entrega / cantidad física × factor por arroba, o total / cantidad comercial entregada por ARROBA cuando existe ese snapshot. No usa solicitado para dividir importes entregados. 8 Bs/KG → 90 Bs/@; 10 Bs/KG → 112,50 Bs/@. Faltando costo o venta, el resultado queda pendiente.

Existe un único botón «Ver cálculos» fuera de la tabla, con selector de producto y simulación sin guardar. Se conservan controles financieros de Supervisor. Exportación de cliente sin columnas de costo. Los importes emitidos y FIFO no se reescriben.

Auditoría real, solo lectura: `qa-correcciones-20261217/recibos-production-readonly.json`, diez líneas, Production 152 migraciones. PAPA HOLANDESA GRANDE: snapshot 2 ARROBA = 22,5 KG, sin pesaje adicional; costo total 422,50 → referencia 211,25/@. TOMATE CAJA: snapshot 2 CAJA = 45 KG; costo 195,65217405 → 48,91304351/@. PIMENTON ROJO: entrega 5 UNIDAD con peso documental 0,907184 KG y costo/venta pendientes; ese peso no crea stock KG ni permite inventar importes. También existen líneas KG. El filtro no depende del nombre de Mica ni del creador.

## Compras e inventario por unidad

Migración propuesta `20261217100000_qb_inventory_physical_basis.sql`. Es nueva, transaccional e idempotente, con definiciones completas de los RPC modificados, sin reemplazos de texto en tiempo de ejecución.

NULL en `physical_inventory_unit_id` conserva el inventario original sin backfill. Para nuevas bases independientes, lotes, movimientos, consumos y opciones de pedido llevan unidad explícita. El saldo nuevo deriva de remanentes de lotes; no existe otro contador KG actualizado en paralelo. FIFO filtra por base y nunca utiliza lotes antiguos de otra unidad. El precio comercial queda separado del costo físico y de las tarifas de venta.

El selector físico permite unidades físicas realmente admitidas: masa aprobada normalizada a KG, UNIDAD y LITRO. Preserva cantidad/unidad originales seleccionadas en snapshot y al recargar. Se retira Peso adicional de la fila nueva; información documental histórica se conserva. Stock, Kardex y exportación de movimientos conservan las bases. No se duplican productos.

Prueba RPC real con rollback: PIMENTÓN con 5 UNIDAD históricas; compra 2 SACO × Bs 225, ingreso 45 KG; costo 10 Bs/KG; confirmar dos veces no duplica; rectificación auditada sin consumir, repetida con misma clave, conserva 45 KG y 5 UNIDAD; preparar una vez 21 KG, entregar sin repetir pesaje, FIFO Bs 210; saldo 24 KG + 5 UNIDAD; recibo conserva 1 SACO entregado y 21 KG físicos. No cambia `controls_actual_weight` del producto original. Los lotes consumidos conservan los bloqueos de rectificación existentes. No se permite trasladar una compra física independiente a otro producto mediante esa rectificación.

## Respaldo, restauración e integridad

Se reutilizó el respaldo lógico manual protegido de 152 migraciones fuera del repositorio, en la carpeta privada de Codex `backups/qb-20261217`. Incluye esquema/datos public+private y procedimiento de recuperación; no se copiaron secretos ni credenciales de autenticación. Su restauración ya estaba conciliada en `qb_backup_verify_20261217_v2`.

Se creó una nueva base local desde esa restauración y se aplicó la migración propuesta. `scripts/qa-physical-schema-integrity.py` compara todos los valores de columnas anteriores y multiplicidades de filas public/private con EXCEPT ALL de JSONB (ignora únicamente la columna nueva NULL; compara números por valor, no por escala textual). Resultado en `qa-correcciones-20261217/restauracion-integridad.txt`: sin cambios históricos. Las ampliaciones de precisión no recalculan valores.

## Validación y límites

37 pruebas de Provisión/Recibos pasan. TypeScript y lint pasan. La compilación final `npm run build -- --webpack` pasó. Build utiliza Webpack porque el enlace local a node_modules queda fuera de la raíz admitida por Turbopack; no se cambia el compilador de Production.

Los 191 contratos RPC existentes conservan firma, retorno, permisos y configuración; solo cambian 13 cuerpos previstos. Se incorporan 11 funciones, sin acceso anónimo ni exposición de helpers privados (`contratos-rpc.json`).

Regresiones RPC medidas, compras sin equivalencia, memoria comercial, rectificación histórica y FIFO pasan en QA. El ensayo antiguo `qb_commercial_quantity_sale_rollback.sql` falla en CUARTILLA tanto sobre el esquema restaurado 152 como con la migración: `comparacion-regresiones-baseline.txt`. No se modifica el factor ni se oculta ese fallo. El primer ensayo FIFO en la base sintética encontró un email de fixture ya existente; al usar emails únicos pasó tanto en baseline como en la copia migrada.

Los recorridos adicionales no cubiertos por la aceptación (edición administrativa de pedidos ya creados con una base independiente, ajustes manuales de esa base y conciliación externa entre bases) requieren ampliar QA antes de autorizar esta migración. Los escritores históricos continúan limitados al saldo original y las operaciones incompatibles se rechazan; no se intenta compensarlas convirtiendo UNIDAD a KG. No declarar lista la publicación integral sin cerrar esa matriz de compatibilidad.

No se hizo merge, despliegue ni escritura en Production. La rama deshabilita despliegues automáticos de Vercel. Antes de una publicación futura: repetir baseline 152, verificar backup recuperable y hashes, resolver el fallo de aceptación heredado sin cambiar CUARTILLA sin autorización, cerrar las regresiones indicadas, aplicar únicamente la migración auditada y luego desplegar/verificar autenticación y saldos por unidad. Este informe no solicita publicación.
