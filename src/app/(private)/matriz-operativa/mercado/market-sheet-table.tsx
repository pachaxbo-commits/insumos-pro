"use client";

import type { MarketSheetModel, MarketSheetRow } from "@/lib/market-sheet/model";
import styles from "./market-sheet-table.module.css";

function formatQuantity(value: number) {
  return new Intl.NumberFormat("es-BO", { maximumFractionDigits: 3 }).format(
    value,
  );
}

function formatPhysicalSummaryValue(
  value: number | null,
  unitSymbol: string,
  provisionStatus: MarketSheetRow["provisionStatus"],
  pendingCommercialSummary: string | null = null,
) {
  if (value !== null) {
    return `${formatQuantity(value)} ${unitSymbol}`;
  }
  if (provisionStatus === "pending_weight") {
    return pendingCommercialSummary
      ? `Peso pendiente (${pendingCommercialSummary})`
      : "Peso pendiente";
  }
  return "Revisar";
}

function commercialDiffersFromInventory(row: MarketSheetRow) {
  return (
    row.commercialUnitLabel.trim().toLocaleLowerCase("es") !==
    row.inventoryUnitSymbol.trim().toLocaleLowerCase("es")
  );
}

function formatUnitCell(row: MarketSheetRow) {
  const differs = commercialDiffersFromInventory(row);
  return (
    <div className="space-y-0.5 leading-tight">
      <span className="block font-semibold text-slate-900">{row.commercialUnitLabel}</span>
      {row.commercialUnits.length > 1 ? (
        <span className="block text-xs text-slate-600">
          {row.commercialUnits.join(" / ")}
        </span>
      ) : null}
      {differs ? (
        <span className="block rounded bg-slate-100 px-1 py-0.5 text-xs font-medium text-slate-700">
          Inv: {row.inventoryUnitSymbol}
        </span>
      ) : null}
    </div>
  );
}

export function MarketSheetTable({
  model,
}: {
  model: MarketSheetModel;
}) {
  const customerPages = Array.from(
    { length: Math.ceil(model.customers.length / 2) },
    (_, index) => model.customers.slice(index * 2, index * 2 + 2),
  );

  return (
    <>
    {model.commercialRows?.length ? <section className={`${styles.screenTable} mt-3 min-w-0 space-y-2`}>
      <h2 className="text-lg font-semibold">Pedido comercial</h2>
      <p className="text-sm text-slate-600">Cada fila conserva la unidad solicitada. Las equivalencias distintas se muestran por separado.</p>
      <div className="max-w-full overflow-x-auto rounded border">
        <table className="w-full min-w-max border-collapse text-sm">
          <thead className="bg-slate-200"><tr>
            <th className="p-3 text-left">PRODUCTO</th><th className="p-3">UD</th>
            {model.customers.map(customer => <th key={customer.key} className="min-w-28 p-3">{customer.name}</th>)}
            <th className="p-3">TOTAL</th>
          </tr></thead>
          <tbody>{model.commercialRows.map(row => <tr key={row.key} className="border-t">
            <th className="p-3 text-left font-medium">{row.productName}<span className="block text-xs font-normal text-slate-500">{row.category}</span></th>
            <td className="p-3" title={row.equivalence}>{row.unit}<span className="block text-xs text-slate-500">{row.equivalence}</span></td>
            {row.quantities.map((value,index) => <td key={index} className="p-3 text-center tabular-nums">{value ? formatQuantity(value) : "—"}</td>)}
            <td className="p-3 text-center font-semibold tabular-nums">{formatQuantity(row.total)}</td>
          </tr>)}</tbody>
        </table>
      </div>
    </section> : null}
    <div className={styles.printPages}>
      {model.commercialRows?.length ? customerPages.map((customers,pageIndex) => <section key={pageIndex} className={styles.printPage}>
        <h2 className="mb-2 text-center font-bold">QB INSUMOS · PEDIDO COMERCIAL · {model.operationalDate}</h2>
        <table><thead><tr><th>PRODUCTO</th><th>UD</th>{customers.map(c => <th key={c.key}>{c.name}</th>)}<th>TOTAL</th></tr></thead>
          <tbody>{model.commercialRows?.map(row => <tr key={row.key}><th>{row.productName}<small className="block font-normal">{row.category}</small></th><td>{row.unit}<small className="block">{row.equivalence}</small></td>{customers.map(c => <td key={c.key}>{formatQuantity(row.quantities[model.customers.indexOf(c)])}</td>)}<td>{formatQuantity(row.total)}</td></tr>)}</tbody>
        </table>
        <p className="mt-2 text-xs">Total de todos los clientes; cada fila conserva su unidad y equivalencia.</p>
      </section>) : null}
    </div>
    <h2 className="mt-6 text-lg font-semibold print:hidden">Resumen físico para almacén</h2>
    <div className={`${styles.screenTable} mt-3 overflow-x-auto`}>
      <table className="w-full min-w-max border-collapse text-sm">
        <thead>
          <tr className="bg-slate-200">
            <th className="border border-slate-500 px-2 py-2">N°</th>
            <th className="min-w-52 border border-slate-500 px-2 py-2 text-left">
              PRODUCTO
            </th>
            <th className="border border-slate-500 px-2 py-2">
              <div>UD</div>
              <div className="text-xs font-normal text-slate-700">Comercial / Inv.</div>
            </th>
            {model.customers.map((customer) => (
              <th key={customer.key} className="min-w-52 border border-slate-500 px-2 py-2 text-center">
                <div>{customer.name}</div>
                <div className="mt-1 grid grid-cols-[minmax(0,1fr)_2rem] text-xs font-medium">
                  <span>Solicitado</span>
                  <span>Notas</span>
                </div>
              </th>
            ))}
            <th className="border border-slate-500 bg-emerald-100 px-2 py-2 font-bold">
              SOLICITADO
            </th>
            <th className="border border-slate-500 bg-emerald-50 px-2 py-2 font-bold">
              ENTREGADO
            </th>
            <th className="border border-slate-500 bg-amber-50 px-2 py-2 font-bold">
              PENDIENTE
            </th>
            <th className="border border-slate-500 bg-sky-100 px-2 py-2 font-bold">
              STOCK ACTUAL DISPONIBLE
            </th>
            <th className="border border-slate-500 bg-amber-100 px-2 py-2 font-bold">
              A PROVISIONAR
            </th>
          </tr>
        </thead>
        <tbody>
          {model.rows.map((row, index) => (
            <MarketSheetTableRow
              key={row.key}
              row={row}
              index={index}
              customers={model.customers}
            />
          ))}
        </tbody>
        <tfoot>
          <tr className="bg-emerald-100 font-bold">
            <th
              colSpan={3}
              className="border-y-2 border-emerald-800 px-2 py-2 text-left"
            >
              PRODUCTOS CON PEDIDO · {model.totalLineCount} CLIENTE-PRODUCTO
            </th>
            {model.customers.map((customer, customerIndex) => (
              <th key={customer.key} className="border-y-2 border-r border-emerald-800 px-2 py-1 text-center align-middle text-sm font-bold leading-none text-emerald-950">
                {model.customerLineCounts[customerIndex]}
              </th>
            ))}
            <th className="border-y-2 border-emerald-800" colSpan={5} />
          </tr>
        </tfoot>
      </table>
    </div>
    <div className={styles.printPages}>
      {customerPages.map((customers, pageIndex) => {
        const customerIndexes = customers.map((customer) => model.customers.indexOf(customer));
        return (
          <section key={pageIndex} className={styles.printPage}>
            <h2 className="mb-1 text-center text-base font-bold">QB INSUMOS · RESUMEN FÍSICO DE PROVISIÓN</h2>
            <p className="mb-2 text-center text-xs">Fecha operativa: {model.operationalDate} · Clientes {customers.map((customer) => customer.name).join(" · ")}</p>
            <table>
              <thead>
                <tr>
                  <th style={{ width: "3%" }}>N°</th>
                  <th style={{ width: "13%" }}>PRODUCTO</th>
                  <th style={{ width: "5%" }}>UD</th>
                  {customers.map((customer) => <th key={customer.key} style={{ width: "17%" }}>{customer.name}<br />Solicitado</th>)}
                  <th style={{ width: "5.5%" }}>SOLICITADO</th>
                  <th style={{ width: "5.5%" }}>ENTREGADO</th>
                  <th style={{ width: "5.5%" }}>PENDIENTE</th>
                  <th style={{ width: "5.5%" }}>STOCK</th>
                  <th style={{ width: "5.5%" }}>A PROVISIONAR</th>
                </tr>
              </thead>
              <tbody>
                {model.rows.map((row, rowIndex) => (
                  <tr key={row.key} style={{ backgroundColor: row.productColor ?? "#fff" }}>
                    <td>{rowIndex + 1}</td>
                    <td>{row.productName}</td>
                    <td>
                      {row.commercialUnitLabel}
                      {row.commercialUnits.length > 1 ? ` (${row.commercialUnits.join(" / ")})` : ""}
                      {commercialDiffersFromInventory(row) ? ` · Inv: ${row.inventoryUnitSymbol}` : ""}
                    </td>
                    {customerIndexes.map((customerIndex) => (
                      <td key={customerIndex}>
                        {row.customerLines[customerIndex]?.map((line) => (
                          <div key={line.orderItemId}>
                            <span className="text-base font-bold leading-tight">{formatQuantity(line.requestedQuantity)} {line.requestedUnitLabel}</span>
                          </div>
                        ))}
                      </td>
                    ))}
                    <td>{formatPhysicalSummaryValue(row.requestedTotal, row.inventoryUnitSymbol, row.provisionStatus, row.pendingWeightCommercialSummary)}</td>
                    <td>{formatPhysicalSummaryValue(row.deliveredTotal, row.inventoryUnitSymbol, row.provisionStatus)}</td>
                    <td>{formatPhysicalSummaryValue(row.pendingTotal, row.inventoryUnitSymbol, row.provisionStatus)}</td>
                    <td>{row.stockAvailable === null ? "Revisar unidad" : `${formatQuantity(row.stockAvailable)} ${row.inventoryUnitSymbol}`}</td>
                    <td>
                      {row.provisionStatus === "pending_weight"
                        ? "Peso pendiente"
                        : row.toProvision === null
                          ? "Revisar unidad"
                          : row.pendingTotal === 0
                            ? "Sin pendiente"
                            : `${formatQuantity(row.toProvision)} ${row.inventoryUnitSymbol}`}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </section>
        );
      })}
    </div>
    </>
  );
}

function MarketSheetTableRow({ row, index, customers }: {
  row: MarketSheetRow;
  index: number;
  customers: MarketSheetModel["customers"];
}) {
  return (
    <tr style={{ backgroundColor: row.productColor ?? "#FFFFFF" }} className="border-b border-slate-300">
      <td className="border-r border-slate-300 px-2 py-1 text-center font-mono">{index + 1}</td>
      <td className="border-r border-slate-300 px-2 py-1 font-medium text-slate-900">{row.productName}</td>
      <td className="border-r border-slate-300 px-2 py-1 text-center font-medium text-slate-700">
        {formatUnitCell(row)}
      </td>
      {row.customerLines.map((lines, customerIndex) => (
        <td key={customers[customerIndex]?.key} aria-label={`${row.productName} para ${customers[customerIndex]?.name}: cantidad solicitada`}
          className="border-r border-slate-500 p-0">
          <div className="min-w-52 divide-y divide-slate-200">
            {lines.length ? lines.map((line) => (
              <div key={line.orderItemId} className="px-2 py-2 text-base font-bold leading-tight">
                {formatQuantity(line.requestedQuantity)} {line.requestedUnitLabel}
              </div>
            )) : <span aria-hidden="true" className="block min-h-6 px-2 py-1">&nbsp;</span>}
          </div>
        </td>
      ))}
      <td className="border-r border-slate-400 bg-emerald-50 px-2 py-1 text-center font-bold text-slate-900">
        {formatPhysicalSummaryValue(row.requestedTotal, row.inventoryUnitSymbol, row.provisionStatus, row.pendingWeightCommercialSummary)}
      </td>
      <td className="border-r border-slate-300 bg-emerald-50 px-2 py-1 text-center font-medium text-slate-900">
        {formatPhysicalSummaryValue(row.deliveredTotal, row.inventoryUnitSymbol, row.provisionStatus)}
      </td>
      <td className="border-r border-slate-300 bg-amber-50 px-2 py-1 text-center font-medium text-slate-900">
        {formatPhysicalSummaryValue(row.pendingTotal, row.inventoryUnitSymbol, row.provisionStatus)}
      </td>
      <td className="border-r border-slate-300 bg-sky-50 px-2 py-1 text-center font-medium text-slate-900">
        {row.stockAvailable === null ? "Revisar" : `${formatQuantity(row.stockAvailable)} ${row.inventoryUnitSymbol}`}
      </td>
      <td className={`border-r border-slate-300 px-2 py-1 text-center font-bold ${row.isCoveredByStock === true ? "bg-emerald-100 text-emerald-900" : row.isCoveredByStock === false ? "bg-rose-50 text-rose-700" : "bg-amber-100 text-amber-900"}`}>
        {row.provisionStatus === "pending_weight" ? (
          <span className="inline-block rounded bg-amber-200 px-1.5 py-0.5 text-sm font-semibold text-amber-950">
            Peso pendiente
          </span>
        ) : row.toProvision === null ? (
          <span className="font-semibold">Revisar unidad</span>
        ) : row.toProvision > 0 ? (
          `${formatQuantity(row.toProvision)} ${row.inventoryUnitSymbol}`
        ) : row.pendingTotal === 0 ? (
          <span className="inline-block rounded bg-slate-100 px-1 py-0.5 text-xs font-semibold text-slate-700">Sin pendiente</span>
        ) : (
          <span className="inline-block rounded bg-emerald-200 px-1 py-0.5 text-xs font-semibold text-emerald-800">Cubierto por stock</span>
        )}
      </td>
    </tr>
  );
}
