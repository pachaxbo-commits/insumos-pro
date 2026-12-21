import ExcelJS from "exceljs";
import { receiptReferenceAmounts } from "./line-pricing.ts";
import type { QbReceipt } from "@/types/qb-receipts";

export async function buildReceiptWorkbook(receipt: QbReceipt, internal: boolean) {
  const workbook = new ExcelJS.Workbook();
  const sheet = workbook.addWorksheet(internal ? "Recibo interno" : "Recibo");
  sheet.addRow(["Recibo", receipt.number, "Estado", receipt.status]);
  sheet.addRow(["Cliente", receipt.customerName, "Periodo", receipt.periodStart, receipt.periodEnd]);
  sheet.addRow([]);
  const headers = internal ? [
    "Producto", "Cantidad comercial", "Unidad comercial", "Entregado", "Unidad base",
    "Peso real", "Unidad de peso", "Peso normalizado (KG)", "Venta por unidad (Bs)", "Venta total (Bs)",
    "Costo total (Bs)", "Margen total (Bs)", "Costo ref./ARROBA", "Precio ref./ARROBA",
  ] : ["Producto", "Cantidad entregada", "Total (Bs)"];
  sheet.addRow(headers).font = { bold: true };

  for (const line of receipt.lines) {
    if (!internal) {
      const quantity = line.commercialQuantitySnapshot !== null && line.commercialUnitLabelSnapshot?.trim()
        ? `${new Intl.NumberFormat("es-BO", { maximumFractionDigits: 6 }).format(line.commercialQuantitySnapshot)} ${line.commercialUnitLabelSnapshot}`
        : "No registrada en este recibo histórico";
      sheet.addRow([line.productName, quantity, line.lineTotal]);
      continue;
    }
    const references=receiptReferenceAmounts(line);
    const values = [
      line.productName, line.commercialQuantitySnapshot, line.commercialUnitLabelSnapshot,
      line.deliveredBaseQuantity, line.baseUnitSymbol, line.actualWeightValue,
      line.actualWeightUnitSymbol, line.actualWeightKilograms,
      line.inputMode === "amount_bs" ? null : line.finalUnitPrice, line.lineTotal,
      line.costTotalPrecise === null ? null : Number(line.costTotalPrecise),
      line.profitTotalPrecise === null ? null : Number(line.profitTotalPrecise),
      references.costPerArroba,references.salePerArroba,
    ];
    sheet.addRow(values);
  }
  sheet.addRow(["Total del recibo", ...Array<null>(internal ? 8 : 1).fill(null), receipt.hasPendingPrices ? null : receipt.totalAmount]);
  sheet.getColumn(1).width = 36;
  for (let column = 2; column <= headers.length; column++) {
    sheet.getColumn(column).width = headers[column - 1].length + 3;
    if (internal ? column >= 9 : column === 3) sheet.getColumn(column).numFmt = "#,##0.00######";
  }
  if (!internal) {
    sheet.getColumn(2).width = 28;
    sheet.getColumn(2).alignment = { wrapText: true, vertical: "middle" };
  }
  sheet.views = [{ state: "frozen", ySplit: 4 }];
  return workbook.xlsx.writeBuffer();
}
