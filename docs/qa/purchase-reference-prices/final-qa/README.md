# Cierre integral de PR #33

## Resultado

Validación integral aprobada sobre Supabase QA aislado con el esquema real de 147 migraciones, seguida de la migración de PR #33 (148 en QA). Se ejecutaron los tres RPC completos, la página real con sesión autenticada y el endpoint Excel. Se revisaron registros de Production exclusivamente mediante SQL READ ONLY.

No se repitieron las 67 pruebas ya aprobadas. No se modificaron módulos funcionales ni la migración propuesta: se añadieron pruebas de integración, evidencias y el diagnóstico ampliado.

## Entorno y procedencia del esquema

- WSL disponible: `QB-Ubuntu-QA-Restaurada`, PostgreSQL 18 con fixtures antiguos. Se encontraron también varios stacks Docker de QA.
- Fuente reutilizada: `supabase_db_qb-pr30-production-schema-141-qa`, cuyo historial real contiene **143** migraciones. El nombre histórico del contenedor no corresponde a su cantidad vigente.
- Se creó un stack separado: `supabase_db_qb-pr33-qa-147`, API `http://127.0.0.1:56321`, PostgreSQL local `56322`. El Next de prueba se ejecutó en `http://localhost:3443` y se detuvo al finalizar.
- Se restauraron únicamente los esquemas `public` y `private` de QA, sin copiar datos de negocio, usuarios, contraseñas, tokens ni cookies. Las cuentas y operaciones de prueba son sintéticas.
- Se aplicaron las cuatro migraciones canónicas faltantes: `20261207210000`, `20261211120000`, `20261211121000`, `20261211122000`. Se comprobó el historial de 147 versiones antes de aplicar la nueva.
- El intento inicial desde cero se detuvo en `20260725010300_qb_legacy_repeatable_order_templates.sql` porque exige una importación histórica de plantillas. No se editaron migraciones para omitir esa condición. Se utilizó el esquema QA existente, como permite la solicitud.
- La procedencia de los RPC se confirmó además contra Production: sus cuerpos originales, firmas, resultados, ACLs, `SECURITY DEFINER` y configuración coinciden exactamente con los observados en el proyecto autorizado.

## Migración contra funciones completas

Archivo vigente: `supabase/migrations/20261215120000_qb_purchase_reference_commercial_equivalence.sql`.

| RPC completo | Cuerpo original MD5, idéntico a Production | Resultado |
| --- | --- | --- |
| `create_qb_warehouse_purchase_draft` | `c6273347515785ba34ce9169dc013f0b` | PASS |
| `update_qb_warehouse_purchase_draft` | `42bd1b2a2fa17826b0300e3c2b1132c3` | PASS |
| `rectify_qb_confirmed_warehouse_purchase` | `bb3cbffb99a0587e543efdd9eb46b16a` | PASS |

Se comparó cada cuerpo completo antes y después, permitiendo únicamente el reemplazo previsto del denominador. Se verificó:

- Firma, tipo de retorno, propietario, ACLs, `SECURITY DEFINER` y `search_path` sin cambios.
- **181 funciones restantes** de `public`, `private` y `auth`, sin cambios por la migración.
- Compras, movimientos, lotes, recibos y líneas de recibos con los mismos digests antes y después de aplicar la migración. La compra histórica manual y su lote existían antes de aplicarla.
- Segunda ejecución de la migración idempotente: mismos contratos, cuerpos y datos.
- Los tres RPC rechazan clientes anónimos y usuarios autenticados con rol `ventas`; RLS impide leer esas compras con dichos clientes.

Se conserva el reemplazo acotado mediante `pg_get_functiondef`: se validó en los tres cuerpos completos idénticos al esquema productivo vigente y se demostró que el resto de cada función permanece intacto. La migración exige exactamente una coincidencia y aborta ante un patrón inesperado; no pretende modificar versiones desconocidas. No fue necesario introducir una redefinición extensa ni editar una migración ya ejecutada en QA. Antes de cualquier aplicación futura debe comprobarse que las firmas y cuerpos siguen correspondiendo a este preflight.

## Persistencia real, inventario y auditoría

Ejecutado mediante PostgREST/RPC con JWT de usuario QA administrador; las lecturas de comprobación usan la tabla real.

| Caso | Evidencia persistida |
| --- | --- |
| Crear KG a 12,40 Bs | Referencia calculada **139,50 Bs/ARROBA** |
| Editar borrador KG a 20 Bs | Referencia persistida **225 Bs/ARROBA**, origen `calculated` |
| Referencia manual 148 Bs; cambiar costo a 20 Bs | Conserva **148**, origen `manual` |
| CAJA fija 22,5 KG, costo 270 Bs; medir solo 20 KG | Referencia comercial **135 Bs/ARROBA**; lote real **20 KG** a **13,50 Bs/KG** |
| Presentación variable sin peso | Referencia y unidad referencial vacías; cantidad física 0; no lote ni stock |
| Presentación variable medida en 22,5 KG, costo 270 Bs | Referencia persistida **135 Bs/ARROBA**; sigue como borrador, sin mover stock |
| Producto con base ARROBA comprado por KG | Factor físico normalizado a 9 decimales; guarda **139,50 Bs/ARROBA** |
| Confirmada histórica manual | Mantiene **150 Bs/ARROBA**; referencia informativa **139,50** |
| Rectificar confirmada de 12,40 a 20 Bs/KG | Guarda **225 Bs/ARROBA**; auditoría conserva antes **139,50**, después **225** |

La rectificación conserva el movimiento original, registra reversión y reemplazo y mantiene el snapshot anterior. Repetir la misma clave devuelve el mismo evento con `replayed=true`, sin duplicar movimientos. La confirmación repetida de CAJA mantiene un único lote. Los precios de venta de fixtures permanecen en 999 Bs; no se usan las referencias como tarifas de venta.

Pruebas adicionales con rollback:

- `supabase/tests/qb_fifo_oldest_lot_rollback.sql`: PASS. Confirmación real, entrega de 9 KG, consumo FIFO 5 + 4 y saldo 1; sin peso inventado ni descuento duplicado.
- `supabase/tests/qb_warehouse_purchase_rectification_rollback.sql`: PASS. Rectificación completa, compensación de stock y costos, idempotencia, rechazo de recibos emitidos y borradores vinculados, conciliación y consumos FIFO parciales/completos; auditoría inmutable.
- Guardas adicionales: rechazo de lote consumido y de edición de auditoría, con fixtures revertidos. El producto variable conserva stock 0 y cero lotes.

## Recarga y Excel autenticados

Se inició sesión en `/login` con una cuenta sintética, se abrió `/ingresos/compras-almacen?date=2026-12-15` y se recargó la página real. Se verificaron las referencias persistidas de KG y manual, además del histórico y la información actual de la confirmada.

Se descargó `/api/ingresos/compras-almacen.xlsx?date=2026-12-15` usando la misma sesión: **HTTP 200**. El archivo se abrió con ExcelJS y se comprobaron las celdas:

| Fila | Referencia guardada | Origen | Referencia informativa |
| --- | --- | --- | --- |
| Histórica | 150 | manual | 139,50 |
| Manual con costo modificado | 148 | manual | 225 |
| KG editado | 225 | calculated | 225 |
| CAJA fija con peso distinto | 135 | calculated | 135 |
| Variable sin peso | Vacío | Sin origen registrado | Vacío |
| Variable medida | 135 | calculated | 135 |
| Rectificada | 225 | calculated | 225 |

- [Captura autenticada después de recargar](authenticated-reload.png)
- [Excel descargado desde la sesión QA](authenticated-purchases.xlsx)
- [Evidencia de RPC, contratos y persistencia](rpc-evidence.json)

## Production: revisión exclusivamente de lectura

Proyecto verificado: **`tekfwbhvqtojpfqusosg`**, 147 migraciones. La consulta confirmó `transaction_read_only = on`, usó `BEGIN TRANSACTION READ ONLY` y terminó con `ROLLBACK`. No se aplicó la migración ni se modificaron datos reales.

Se eliminó el filtro por nombre del autor y se incluyeron las compras comerciales y referencias vacías. Se encontraron **7 compras no anuladas**: 6 confirmadas y 1 borrador. Ningún autor de esas filas coincide por nombre con Mica; ese hecho no se utiliza para excluirlas ni para adjudicarle autoría.

Todas usan la dimensión **`legacy_dump`**, incluso las unidades etiquetadas KG, ARROBA o CUARTILLA. Sus nombres no autorizan convertirlas entre sí. Cinco tienen referencia vacía; dos conservan valores manuales. No se encontró en este conjunto un caso con equivalencia física aprobada cuya única falla fuese no guardar el cálculo.

| ID parcial / fecha | Producto y compra | Clasificación / acción permitida |
| --- | --- | --- |
| `27b4bbee` · 07/12 | PAPA HOLANDESA GRANDE, CARGA; confirmada; referencia vacía | Unidad antigua incompatible. Si se corrige el histórico, requiere revisión administrativa y rectificación auditada. |
| `acafff28` · 29/11 | PIMENTON ROJO, CAJA; borrador; sin medición ni referencia | Unidad antigua incompatible y presentación sin equivalencia/medición. Configurar mediante los flujos existentes, sin inventar peso. |
| `90866c89` · 28/11 | PIMENTON ROJO, SACO; confirmada; referencia vacía | Unidad antigua incompatible; inventario en UNIDAD no permite inferir KG. Cualquier corrección histórica requiere rectificación. |
| `07762196` · 26/11 | PIMENTON VERDE, SACO; confirmada; manual 10/CUARTILLA | Referencia manual a conservar; unidad heredada no convertible. No se certifica ni se cuestiona su intención comercial por una fórmula. |
| `6af68f58` · 26/11 | TOMATE, CAJA; confirmada; manual 50/ARROBA | Referencia manual a conservar; KG y ARROBA pertenecen a `legacy_dump`. No recalcular ni sobrescribir. |
| `95c70372` · 26/11 | NARANJA, UNIDAD; confirmada; referencia vacía | Unidad antigua incompatible; no equivale a peso. Revisión administrativa si se desea corregir. |
| `5fc07370` · 13/11 | PAPA HOLANDESA GRANDE, KG; confirmada; referencia vacía | El KG es `legacy_dump`, no una equivalencia física aprobada hacia ARROBA. Requiere revisión de configuración e histórico. |

Si `reference_unit_id` está vacío no se presume que el usuario seleccionó ARROBA. Se conserva esa falta de evidencia. La configuración heredada se informa como hallazgo comprobado, no como una suposición.

[Diagnóstico estructurado, sin nombres personales ni credenciales](production-readonly.json). La consulta reproducible está en `scripts/production-close/purchase-reference-prices-readonly.sql`; es de lectura y no hace backfill.

## Comandos y cierre

Ejecutados específicamente para este cierre:

- `node scripts/qa-pr33-full-rpc.mjs`: PASS sobre el baseline QA 147; aplica la migración únicamente al contenedor QA explícito.
- `node scripts/qa-pr33-domain-guards.mjs`: PASS sobre QA 148.
- `node scripts/qa-pr33-production-readonly.mjs`: PASS, únicamente consulta autorizada.
- `node scripts/qa-pr33-compare-contracts.mjs`: PASS, tres hashes, firmas y permisos coincidentes.
- Los dos contratos SQL anteriores: PASS, terminados en ROLLBACK.
- TypeScript, lint y build: PASS. Las 67 pruebas anteriores se conservan y no se volvieron a ejecutar.

Los scripts usan claves públicas locales en memoria y cuentas QA de contraseña aleatoria; no guardan ni imprimen contraseñas, tokens ni cookies. `--ui-only` permite repetir exclusivamente la recarga y exportación sobre el QA ya poblado; no vuelve a ejecutar los RPC de negocio.

**Bloqueos técnicos del cierre: ninguno identificado.** Queda una decisión administrativa sobre las unidades heredadas de los registros productivos y la autorización del usuario para cualquier aplicación futura. PR #33 permanece sin merge ni despliegue. La migración solo se aplicó a QA/CI, nunca a Production. No se realizaron correcciones de Productos ni de los datos históricos.
