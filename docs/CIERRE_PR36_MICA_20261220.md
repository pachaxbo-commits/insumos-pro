# Cierre de QA — encargo de Mica / PR #36

Continuación del SHA a9a8b7f12783dfb6abc2f3e316b81f5c0534c362. Se conserva la misma PR en borrador. No se publicó ni se modificó Production. Main auditado: aeaa4a4c2ac44d73d816db54b7a72373d70700b0, 152 migraciones.

## CUARTILLA: causa y solución

El factor vigente sigue siendo 2,7 KG/CUARTILLA; no se modificó. El fallo original tenía tres expectativas obsoletas: comparaba el peso de seis decimales con el movimiento del inventario original de tres decimales, esperaba una venta calculada aun con FIFO histórico sin costo y consultaba una columna anterior de origen externo.

Se conserva y amplía la prueba, sin saltarla: 1 CUARTILLA, peso adicional 6 LIBRAS = 2,721552 KG, movimiento original 2,722 KG según la precisión vigente. La diferencia de 0,000448 KG es el redondeo ya existente, no un cambio del factor. Un saldo histórico sin costo genera consumo FIFO desconocido y recibo pendiente hasta que Administración ingresa un costo explícito. En el fixture, Bs 10 sobre la base comercial capturada 2,7 KG produce Bs 27; no se cambia la tarifa configurada ni se rellena un recibo histórico.

Se añadió además el recorrido valorizado: compra 3 KG a Bs 10/KG, pedido/preparación/entrega de 1 CUARTILLA con peso 2,721552 KG, FIFO de 2,722 KG con costo Bs 27,22 y saldo 0,278 KG. El recibo con factores cero usa ese costo real Bs 27,22 y mantiene intacta la tarifa maestra Bs 112,50/ARROBA. Así la prueba distingue precio comercial, medición, precisión de inventario y costo FIFO.

La prueba revisada de CUARTILLA pasa tanto en el baseline 152 como en la versión nueva. La variante valorizada y el recorrido completo están en qb_physical_operations_complete_rollback.sql. No se cambió ningún factor, tarifa o registro de Production.

## Matriz de aceptación: esperado y obtenido

| Requerimiento | Esperado | Obtenido / evidencia |
| --- | --- | --- |
| Una sola Provisión | Tabla original y colores, sin Pedido comercial adicional | Tabla única; cinco filas de aceptación, Excel de una hoja, PDF; evidencia.json y provision-1600.png |
| Cantidades y Solicitado | Números centrados; suma comercial independiente del peso | NARANJA 10+5=15; PAPA HOLANDESA MEDIANA 2 ARROBA; PIMENTÓN ROJO 7 UNIDAD |
| Unidades distintas | TOMATE 5 KG y 2 CAJA separados, mismo color | Ambas filas presentes; la CAJA variable muestra guion en stock/provisión; no se duplican 45 KG |
| Referencias sin nuevo pesaje | Costo 8/KG → 90/@; venta 10/KG → 112,50/@ | RPC, tabla, diálogo y Excel para ARROBA y KG con actual_weight_kg NULL; evidencia.referencesWithoutAdditionalWeighing |
| Cálculos | Un botón discreto fuera de cada tabla de recibo; simulación sin guardar | Un único botón por recibo y selector de producto; mismas referencias y motor decimal |
| Cargar stock | SACO comercial; ingreso físico KG; persistencia al recargar | 2 SACOS a Bs 225, 45 KG persistidos; capturas de fila nueva y borrador recargado |
| Peso adicional | No sustituye al ingreso real | Ausente de la fila nueva; los datos documentales anteriores se conservan |
| Edición antes de preparar | Conservar base física y no mover stock | Pedido SACO 1→2 mantiene KG y 5 UNIDADES originales; RPC integral |
| Edición después de preparar | Auditar y limpiar cantidad/peso/check desactualizados | SACO 2→1, preparación en cero y peso NULL; también cambio explícito a UNIDAD sin entrega confirmada |
| Entrega parcial | Consumir únicamente la parte de bodega preparada | 0,6 SACO / 3 KG consume Bs 34 (2×10 + 1×14); quedan 2 KG |
| FIFO con varios costos | Respetar orden y unidad de cada lote | 5 KG = 2×10 + 3×14 = Bs 62; tarifa efectiva Bs 12,40/KG; original 5 UNIDAD independiente |
| Reversión | Compensar por unidad, sin borrar historia ni duplicar reintentos | La parcial vuelve a 5 KG una sola vez; nueva entrega completa cuesta Bs 62 |
| Ajuste manual | Elegir saldo, registrar lotes/bajas y actor | +4 KG a Bs 16, salida 1 y conteo final 2; replay no duplica; el saldo original no cambia |
| Costo de ajuste | Desconocido no es cero; cero explícito no es desconocido | NULL queda pendiente; costo cero con procedencia física explícita conserva FIFO conocido |
| Conciliación | Resolver solo pendientes de la misma base | Pendiente 1 KG y 2 UNIDAD: ingreso KG concilia solo 1 KG; ingreso UNIT concilia solo 2 UNIT |
| Deshacer conciliación | Restaurar la unidad del consumo y cancelar la solicitud | Reversión repone 3 KG de bodega+conciliación; no afecta UNIT |
| Anulaciones | Cancelar pedido sin movimiento; recibo no cambia inventario | Cancelación antes/después de Preparación; recibo anulado conserva costos/venta; emitido bloquea reversión hasta flujo autorizado |
| Rectificación de compra | Sustituir solo lote no consumido; auditar; preservar referencia manual | 2 KG/Bs 20 → 2,5 KG/Bs 30, costo Bs 12/KG; UNIT original 3 intacto; referencia manual 150 conservada; original movimiento/snapshot presentes |
| Dependencias FIFO | Bloquear rectificar lotes consumidos | Bloqueo FIFO_DEPENDENCY; ningún cambio parcial |
| Caso inverso | KG original y UNIT nuevo también separados | KG original 5; ingreso 6 UNIT, consumo 2 UNIT cuesta Bs 10, quedan 4 UNIT; control de peso original true intacto |
| Unidades aprobadas y deshabilitadas | ARROBA conserva factor; deshabilitada no se reactiva | Memoria usa la unidad física existente, no crea otra ARROBA; guardar con opción deshabilitada revierte todos los inserts |
| Concurrencia | Reintento único; conflicto de saldo obsoleto | Dos sesiones con misma clave cambian una vez; claves distintas con mismo saldo: una confirma y otra da conflicto; concurrencia.json |
| Stock/Kardex/reportes | Cantidades separadas y unidad de cada movimiento | Stock muestra UNIT y KG; Kardex conserva bases y Excel seis decimales; agrupaciones de reportes separadas; reporte activo por sede conserva solo importes Bs |
| Permisos | Administración operativa; Supervisor sin importes privados ni ajuste | QA autenticada y RPC; exportación interna denegada y sin Ver cálculos para Supervisor |
| Histórico y configuración | Ninguna reinterpretación o relleno por migrar | Dos SQL aplicados dos veces en copia restaurada; 75 tablas con valores previos intactos, contratos/permisos conservados |

## Cambios de cierre

Se añadió la migración 20261219230000_qb_physical_inventory_operational_contracts.sql después de la propuesta 20261217100000. Contiene definiciones determinísticas completas, sin sustituciones de pg_get_functiondef en ejecución.

Corrige edición de pedidos para transportar la base física, inferencia de conflicto de unidades permitidas tras ampliar su índice único, separación de conciliaciones/FIFO, procedencia de ajustes y lectura del costo/unidad consumida en Recibos. El ajuste usa el diálogo existente, un selector de saldo y costo opcional explícito; no crea productos ni cambia tarifas.

La confirmación conserva distribuciones explícitas de bodega/externo y evita descontar más que la preparación efectiva. En unidades fijas con pesaje adicional se conserva la medición física de la misma cantidad comercial preparada. El cliente automático sigue funcionando si tiene preparación válida; un cliente antiguo sin preparación ni origen confirmado se rechaza.

Se conservó el resultado aprobado del ensayo FIFO de 9 KG, corrigiendo un fixture incoherente que preparaba solo 6 KG y esperaba descontar 9. Ahora prepara los 9 KG que entrega; la prueba parcial separada comprueba que preparar 3 y entregar 5 descuenta solo 3. No se debilitó la comprobación FIFO ni se desactivó ninguna prueba.

La restauración local necesitó replicar permisos Auth de plataforma (USAGE de authenticated y ejecución de uid/role/email), comprobados en Production en lectura. Era un permiso del bootstrap aislado, no una modificación de RLS/RPC de aplicación ni una escritura productiva.

## Auditoría real de recibos

Se consultaron las 13 líneas existentes sin filtrar producto o actor: recibos-auditoria-ampliada.json. Ocho permiten alguna referencia con equivalencia canónica, snapshot verificado o masa documentada. Tres tienen importes pendientes (PAPA HOLANDESA GRANDE, ACEITE, PIMENTON ROJO); dos NARANJAS en UNIDAD no tienen masa/equivalencia segura y conservan referencias no calculables.

Ejemplos reales: PAPA HOLANDESA MEDIANA 23 KG, costo 184 → 90/@, venta 195,04 → 95,40/@ sin nuevo pesaje; TOMATE 2 CAJA = 45 KG, costo 195,65217405 → 48,91304351/@; PIMENTON VERDE con masa documentada produce referencia informativa, sin convertir su saldo UNIT a KG. Los importes o equivalencias faltantes necesitan datos reales de Administración/Mica, no un relleno automático.

## Validaciones

117 pruebas unitarias/contratos JS y 20 ensayos SQL con rollback pasan; incluye CUARTILLA, clasificación, recepción, gastos, edición, entrega, FIFO, reversión y recibos. TypeScript, lint y build Next.js con Webpack pasan. Webpack se utiliza por el enlace local de node_modules fuera de la raíz admitida por Turbopack; no se cambia el compilador de Production.

QA autenticada repite computadora, laptop, tablet y celular (1600/1024/768/390), Excel real y PDF. Los archivos JSON/TXT e imágenes están en qa-pr36-cierre. El build tiene resultado persistido en build.json. El informe final de la sesión autenticada está en evidencia.json; no interpretar archivos parciales de una corrida interrumpida como aprobación.

Durante una corrida con Next en modo desarrollo se observó un error interno de inicialización del router. No se filtró ni se ignoró: se repitió toda la sesión con build optimizado y next start. La corrida final completó las comprobaciones sin errores de runtime; no se atribuye una causa interna no demostrada.

Respaldo lógico restaurado de 75 tablas, 378 productos y 43 clientes, fuera de Git con ACL restringida. Se revalidó contra Production el 20/12: cero tablas diferentes. Manifest y recuperación: respaldo-verificado.json, respaldo-revalidado.json y PUBLICACION_CONTROLADA_PR36.md.

No quedan escenarios funcionales de esta matriz pendientes: evidencia.json registra QA optimizada sin errores de runtime y rpc-integrales.json confirma 20 ensayos aprobados. El estado de publicación permanece pendiente de autorización: PR en borrador, Production en 152 migraciones. El destino futuro es 154, en dos pasos; no se hizo merge, despliegue ni regularización de legacy_dump.
