"use server";

import { revalidatePath } from "next/cache";
import { z } from "zod";
import { requireRoleAccess } from "@/lib/auth/session";
import { createSupabaseServerClient } from "@/lib/supabase/server";

const inputSchema=z.object({
  product_id:z.uuid(),receipt_date:z.iso.date(),source_quantity:z.coerce.number().finite().positive().max(999999999),
  unit_cost:z.coerce.number().finite().min(0).max(999999999),
  effective_quantity:z.coerce.number().finite().positive().max(999999999),effective_unit_id:z.uuid(),
  physical_commercial_label:z.string().trim().min(1).max(120),notes:z.string().max(2000),
});

export async function savePhysicalWarehousePurchaseAction(formData:FormData){
  const auth=await requireRoleAccess("/ingresos/compras-almacen");
  if(!['administrador','inventario','supervisor'].includes(auth.user.role??"" ))return {success:false,message:"No tienes permiso para guardar compras."};
  const parsed=inputSchema.safeParse(Object.fromEntries(formData));
  if(!parsed.success)return {success:false,message:parsed.error.issues[0]?.message??"Completa los datos de compra y su cantidad física."};
  const supabase=await createSupabaseServerClient();if(!supabase)return {success:false,message:"Supabase no disponible."};
  const line=formData.get('id');const stamp=formData.get('expected_updated_at');
  if(line && (!z.uuid().safeParse(line).success || !z.iso.datetime({offset:true}).safeParse(stamp).success))return {success:false,message:"Recarga el borrador antes de guardar."};
  const referencePrice=formData.get('reference_price');const referenceUnit=formData.get('reference_unit_id');
  const referenceOrigin=formData.get('reference_price_origin');
  if(referencePrice && (!z.coerce.number().finite().min(0).max(999999).safeParse(referencePrice).success || !z.uuid().safeParse(referenceUnit).success || !z.enum(['manual','calculated']).safeParse(referenceOrigin).success))return {success:false,message:"Revisa el precio referencial y su unidad."};
  const {error}=await supabase.rpc('save_qb_physical_warehouse_purchase',{
    p_line_id:line||null,p_expected_updated_at:stamp||null,p_quantity:parsed.data.effective_quantity,p_unit_id:parsed.data.effective_unit_id,
    p_purchase:{product_id:parsed.data.product_id,date:parsed.data.receipt_date,quantity:parsed.data.source_quantity,unit_cost:parsed.data.unit_cost,
      label:parsed.data.physical_commercial_label,notes:parsed.data.notes,reference_unit_id:referenceUnit||null,
      reference_price:referencePrice?Number(referencePrice):null,reference_price_origin:referencePrice?referenceOrigin:null},
  });
  if(error)return {success:false,message:error.code==='40001'?"La compra cambió en otra sesión. Recarga antes de guardar.":error.message};
  revalidatePath('/ingresos/compras-almacen');revalidatePath('/stock');revalidatePath('/pedidos');
  return {success:true,message:"Compra guardada con su cantidad y unidad física."};
}
