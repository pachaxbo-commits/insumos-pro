"use client";

import type { MarketSheetModel, MarketSheetRow } from "@/lib/market-sheet/model";
import styles from "./market-sheet-table.module.css";

function formatQuantity(value: number) {
  return new Intl.NumberFormat("es-BO", { maximumFractionDigits: 3 }).format(
    value,
  );
}

function quantity(value: number | null) { return value === null ? "—" : formatQuantity(value); }
function formatUnitCell(row: MarketSheetRow) { return row.commercialUnitLabel; }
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
    <div className={`${styles.screenTable} mt-3 overflow-x-auto`}>
      <table className="w-full min-w-max border-collapse text-sm">
        <thead>
          <tr className="bg-slate-200">
            <th className="border border-slate-500 px-2 py-2">N°</th>
            <th className="min-w-52 border border-slate-500 px-2 py-2 text-center">
              PRODUCTO
            </th>
            <th className="border border-slate-500 px-2 py-2">
              <div>UD</div>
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
              className="border-y-2 border-emerald-800 px-2 py-2 text-center"
            >
              PRODUCTOS CON PEDIDO · {model.totalLineCount} CLIENTE-PRODUCTO
            </th>
            {model.customers.map((customer, customerIndex) => (
              <th key={customer.key} className="border-y-2 border-x border-emerald-800 p-0 text-center align-middle text-sm font-bold leading-none text-emerald-950">
                <div className="grid grid-cols-[minmax(0,1fr)_2rem] items-center px-2 py-1">
                  <span>{model.customerLineCounts[customerIndex]}</span>
                  <span aria-hidden="true" />
                </div>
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
            <h2 className="mb-1 text-center text-base font-bold">QB INSUMOS · HOJA DE PROVISIÓN</h2>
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

                    </td>
                    {customerIndexes.map((customerIndex) => (
                      <td key={customerIndex}>
                        {row.quantities[customerIndex] ? formatQuantity(row.quantities[customerIndex]) : ""}
                        <small className="block">{row.customerLines[customerIndex]?.map(l=>l.requestedNote).filter(Boolean).join(" · ")}</small>
                      </td>
                    ))}
                    <td>{quantity(row.requestedTotal)}</td>
                    <td>{quantity(row.deliveredTotal)}</td>
                    <td>{quantity(row.pendingTotal)}</td>
                    <td>{quantity(row.stockAvailable)}</td>
                    <td>
                      {quantity(row.toProvision)}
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
      <td className="border-r border-slate-300 px-2 py-1 text-center font-medium text-slate-900">{row.productName}</td>
      <td className="border-r border-slate-300 px-2 py-1 text-center font-medium text-slate-700">
        {formatUnitCell(row)}
      </td>
      {row.customerLines.map((lines, customerIndex) => (
        <td key={customers[customerIndex]?.key} aria-label={`${row.productName} para ${customers[customerIndex]?.name}: cantidad solicitada`}
          className="border-r border-slate-500 p-0">
          <div className="grid min-w-52 grid-cols-[minmax(0,1fr)_2rem] items-center px-2 py-2 text-center">
            <span className="text-base font-bold leading-tight">{row.quantities[customerIndex] ? formatQuantity(row.quantities[customerIndex]) : ""}</span>
            <span className="truncate text-xs font-normal" title={lines.map(l=>l.requestedNote).filter(Boolean).join(" · ")}>{lines.map(l=>l.requestedNote).filter(Boolean).join(" · ")}</span>
          </div>
        </td>
      ))}
      <td className="border-r border-slate-400 bg-emerald-50 px-2 py-1 text-center font-bold text-slate-900">
        {quantity(row.requestedTotal)}
      </td>
      <td className="border-r border-slate-300 bg-emerald-50 px-2 py-1 text-center font-medium text-slate-900">
        {quantity(row.deliveredTotal)}
      </td>
      <td className="border-r border-slate-300 bg-amber-50 px-2 py-1 text-center font-medium text-slate-900">
        {quantity(row.pendingTotal)}
      </td>
      <td className="border-r border-slate-300 bg-sky-50 px-2 py-1 text-center font-medium text-slate-900">
        {quantity(row.stockAvailable)}
      </td>
      <td className={`border-r border-slate-300 px-2 py-1 text-center font-bold ${row.isCoveredByStock === true ? "bg-emerald-100 text-emerald-900" : row.isCoveredByStock === false ? "bg-rose-50 text-rose-700" : "bg-amber-100 text-amber-900"}`}>
        {quantity(row.toProvision)}
      </td>
    </tr>
  );
}
