import { redirect } from 'next/navigation'
export default async function Design({params}:{params:Promise<{id:string}>}){
  const {id}=await params
  redirect('/screens/'+encodeURIComponent(id.replace(/-[DM]$/,'')))
}
