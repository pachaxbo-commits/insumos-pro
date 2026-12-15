# Precios referenciales de compras — auditoría y QA

**Cierre integral actualizado:** [RPC completos, persistencia, Excel autenticado y diagnóstico real de Production](final-qa/README.md). Los bloqueos registrados al final de este informe inicial quedan sustituidos por ese cierre.

Base: `origin/main` en `6faea18`. Rama: `codex/purchase-reference-prices-20261215`.
Trabajo aislado en worktree; los archivos ajenos de la carpeta original se conservaron.

## Causa raíz comprobada

1. `referenceFor` solo resolvía `option.unitId`: una presentación tiene `presentationId` y nunca llegaba al cálculo, aunque tuviera factor válido.
2. Las filas guardadas usaban un input independiente: cambiar costo o unidad no recalculaba y cambiar la referencia convertía el origen a manual.
3. El selector de referencias y la creación en servidor solo aceptaban nombres ARROBA/CUARTILLA/LIBRA; KG no era elegible.
4. El helper y la acción de creación bloqueaban por nombre CARGA/CHIPA/AMARRO/BANDEJA en vez de resolver la equivalencia física específica.
5. En edición y rectificación, una medición efectiva sobrescribía `v_factor`; después se reutilizaba ese factor de inventario para calcular la referencia comercial. Por ejemplo: CAJA fija de 22,5 KG a 270 Bs, medida en 20 KG, guardaba 151,875 Bs/ARROBA en vez de la equivalencia comercial 135 Bs/ARROBA.
6. La acción de creación enviaba factores físicos sin normalizar a los 9 decimales que exige el RPC; bases como ARROBA al comprar KG podían rechazar la creación por una comparación exacta de factores.

No se atribuye un error concreto a datos de Mica sin consultarlos. Estos defectos están comprobados en código y fixtures, no en sus registros productivos.

## Corrección

- Un resolver común usa unidad física o presentación del producto: factor de presentación × factor de su unidad base.
- Nuevas filas y borradores actualizan referencias al cambiar costo, unidad de compra o referencia. El origen manual permanece manual, incluso si cambia el costo; existe una acción explícita para volver al automático.
- Un precio guardado sin origen se trata conservadoramente como manual. Un borrador sin referencia usa automático; para persistirlo es necesario Guardar.
- Las referencias aceptan unidades físicas compatibles, incluido KG. Los nombres comerciales sin factor no aportan conversión.
- Un empaque variable solo obtiene una referencia si se mide esta compra; no adquiere una equivalencia universal.
- Confirmadas: valor histórico guardado y origen se mantienen; el cálculo actual se muestra por separado y nunca se escribe al visualizar. Rectificar sigue usando exclusivamente el flujo auditado existente, solo para administrador.
- El Excel mantiene el valor guardado y añade origen y referencia informativa con configuración actual. No reemplaza valores históricos.
- Cálculo decimal con `decimal.js`: total comercial a 4 decimales, referencia a 8, visualización monetaria a 2. Los costos de compra con más de 4 decimales se rechazan en acciones para evitar una referencia que difiera del costo almacenado `numeric(18,4)`.
- Nueva migración idempotente `20261215120000_qb_purchase_reference_commercial_equivalence.sql`: sustituye únicamente el denominador de referencia en creación, edición y rectificación por la equivalencia comercial configurada. Conserva las demás instrucciones, permisos, auditoría, stock y FIFO. Aborta si no encuentra exactamente los cuerpos esperados. No toca datos históricos.
- La acción normaliza el factor físico a 9 decimales para coincidir con el RPC; la referencia usa el factor comercial original. Para validar creación en la nueva versión se requiere aplicar la migración en QA primero.
- No se aplicaron migraciones en Supabase local, staging ni Production y no se modificaron datos reales. La migración solo se ejecutó en el fixture aislado de CI. No hay cambios de venta, factores de recibos, rutas o RLS.
- Se deshabilitó el despliegue automático de esta rama en `vercel.json`.

## Casos que requieren configuración o intervención

- Falta de unidad física base, mapeo inactivo, presentación sin factor aprobado o dimensiones incompatibles: configurar mediante los flujos existentes.
- Dimensión `legacy_dump`: no es una equivalencia física segura. No convertir por parecido del nombre ni asignar factores globales a CAJA/SACO/CARGA/UNIDAD.
- Presentación variable sin medición: registrar cantidad física de esta compra; mientras tanto, puede usarse una referencia manual.
- Referencia manual distinta de la calculada: puede ser intencional; no clasificarla automáticamente como dato erróneo.
- Confirmada incoherente: revisar intención y configuración histórica; cualquier corrección debe pasar por rectificación auditada.

## Ejemplos verificados

| Compra | Referencia | Resultado |
| --- | --- | --- |
| 12,40 Bs/KG | ARROBA = 11,25 KG | 139,50 Bs/ARROBA |
| 225 Bs/ARROBA | KG | 20,00 Bs/KG |
| 12,40 Bs/KG | LIBRA = 0,453592 KG | 5,6245408 → 5,62 Bs/LIBRA |
| 225 Bs/ARROBA | CUARTILLA = 2,7 KG | 54,00 Bs/CUARTILLA |
| 270 Bs/CAJA, 22,5 KG/CAJA | KG / ARROBA | 12,00 / 135,00 Bs |
| 600 Bs/SACO, 50 KG/SACO | KG | 12,00 Bs/KG |
| Empaque variable de 270 Bs sin medición | ARROBA | Sin cálculo |
| Ese empaque medido en 22,5 KG | ARROBA | 135,00 Bs/ARROBA |

CUARTILLA y LIBRA usan los factores canónicos existentes en `20260712090500_qb2_units_presentations.sql`; no se cambió ninguno. La configuración real vigente de Production aún requiere lectura.

## Validación ejecutada

- `npm run lint`: aprobado.
- `npx --no-install tsc --noEmit`: aprobado al limpiar los tipos generados de la ruta temporal de QA.
- `npm run build`: aprobado sin variables ni conexión de base de datos.
- `node --experimental-strip-types --test scripts/qb-purchase-reference-prices.test.mjs scripts/qb-warehouse-purchases.test.mjs scripts/qb-warehouse-purchase-units.test.mjs scripts/qb-warehouse-purchase-rectification.test.mjs scripts/qb-owner-observations.test.mjs`: 67 pruebas aprobadas.
- `node scripts/qa-purchase-reference-ui.mjs`: aprobado en Chrome headless con el componente real, fixtures sintéticos y servidor Next local. Crea una ruta temporal y la elimina al terminar; no llama acciones de escritura.
- UI: nueva fila, cambios de costo y unidades, CAJA fija, comercial sin medición y con medición, cambio manual/retorno automático, borrador existente, borrador manual, heredado sin origen, confirmada y formulario de rectificación. Se verificaron también campos `reference_price`, unidad y origen en el FormData del borrador.
- Exportación: contrato estático del endpoint y mismos cálculos numéricos del motor; no se descargó un Excel autenticado desde una base de QA.
- Las pruebas existentes que trataban todo nombre CARGA como inseguro se ajustaron para distinguir factor físico configurado de etiqueta comercial. También se actualizó una aserción preexistente del selector comercial que estaba desfasada respecto a main.

Capturas (solo fixtures sintéticos):

- [Borradores y confirmada](draft-and-confirmed.png)
- [Fila nueva automática](new-row-auto.png)
- [Rectificación con valor manual](rectification-manual.png)

## Verificación PostgreSQL en CI

Se añadió `purchase-reference-migration.yml` para ejecutar la migración real dos veces en PostgreSQL 17 aislado y verificar cálculos, idempotencia, cuerpo restante y ACLs. Usa funciones reducidas como fixture: es una prueba de la transformación SQL, no una prueba integral de los RPC con el esquema de Supabase. Resultado: aprobado en [GitHub Actions, ejecución 49647769362](https://github.com/pachaxbo-commits/insumos-pro/actions/runs/49647769362), sobre el commit de implementación `adb9ba4`. Se aplicó la migración dos veces únicamente en ese fixture aislado.

## Validación pendiente y motivo

- PostgreSQL/Supabase local: Docker no está activo; no se ejecutaron los contratos SQL de persistencia, confirmación ni rectificación. Las pruebas automáticas de estos contratos revisan su código, no sustituyen una ejecución de base de datos.
- No hay staging autorizado conectado. No se probaron escrituras sobre Production.
- Supabase no está conectado a esta sesión: no se consultaron registros de Mica y no se afirma haber clasificado casos reales.
- Consulta preparada: `scripts/production-close/purchase-reference-prices-readonly.sql`. Solo para `tekfwbhvqtojpfqusosg`, transacción READ ONLY y ROLLBACK. Filtra compras de actor con nombre Mica, source KG y referencia ARROBA; separa falta de cálculo, dimensión heredada, equivalencia y revisión administrativa. Si el flujo anterior eliminó `reference_unit_id` al guardar una referencia vacía, esos registros no permiten inferir que se había elegido ARROBA y requieren revisión aparte.
- La PR queda en borrador hasta completar estos puntos. No mergear ni desplegar.

## Discrepancia documental

ONBOARDING y FLUJO_PRUEBA_E2E describen Ingresos/Compras como pausados. En main actual, `roles.ts`, `transition-policy.ts` y `app-sidebar.tsx` habilitan Ingresos y Hoja de Compras para los roles vigentes, incluido Supervisor según ruta. Se siguió el código vigente sin ampliar accesos.
