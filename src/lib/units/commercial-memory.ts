export type CommercialObservation = {
  productId: string; label: string; commercialQuantity: number; physicalQuantity: number | null;
  physicalUnitId: string; observedAt: string;
};
export const commonCommercialLabels = ["SACO", "CAJA", "PAQUETE", "BOLSA", "CARGA", "MANOJO"];
export const commercialLabelKey = (value: string) => value.trim().replace(/\s+/g," ").toLocaleUpperCase("es");
export function previousPurchaseEstimate(observations: CommercialObservation[], productId: string, label: string, quantity: number, physicalUnitId: string) {
  const previous = observations.find(item => item.productId===productId && commercialLabelKey(item.label)===commercialLabelKey(label));
  if (!previous || previous.physicalUnitId!==physicalUnitId || previous.physicalQuantity===null || previous.physicalQuantity<=0 || previous.commercialQuantity<=0 || !Number.isFinite(quantity) || quantity<=0) return null;
  return {quantity:Number((quantity*previous.physicalQuantity/previous.commercialQuantity).toFixed(6)),date:previous.observedAt.slice(0,10)};
}
