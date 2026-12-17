import "server-only";
import { createSupabaseServerClient } from "@/lib/supabase/server";
import type { CommercialObservation } from "./commercial-memory";
export async function getCommercialPurchaseObservations(productIds: string[]): Promise<CommercialObservation[]> {
  const supabase=await createSupabaseServerClient();
  if (!supabase || !productIds.length) return [];
  const result: CommercialObservation[]=[];
  for(let start=0;start<productIds.length;start+=200) for(let offset=0;;offset+=500) {
    const {data,error}=await supabase.rpc("get_qb_commercial_purchase_observations",{p_products:productIds.slice(start,start+200)}).range(offset,offset+499);
    if(error) throw new Error("No se pudieron consultar las unidades utilizadas: "+error.message);
    for(const row of data ?? []) result.push({productId:row.product_id,label:row.label,commercialQuantity:Number(row.commercial_quantity),physicalQuantity:row.physical_quantity==null?null:Number(row.physical_quantity),physicalUnitId:row.physical_unit_id,observedAt:row.observed_at});
    if((data?.length??0)<500) break;
  }
  return result;
}
