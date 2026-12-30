import screens from '../../../../../packages/contracts/screens.json'
import Link from 'next/link'
import { notFound } from 'next/navigation'
import Home from '../../page'
import Customer from '../../customer'
import Driver from '../../driver'

type Props = {params:Promise<{id:string}>; searchParams:Promise<{record?:string}>}

export default async function Page({params,searchParams}:Props) {
  const {id}=await params
  const s=screens.find(row=>row.ID===id)
  if(!s) notFound()
  if(id==='PUB-01') return <Home/>
  const {record}=await searchParams
  const key=typeof record==='string' && /^[0-9a-f-]{36}$/i.test(record)?record:''
  if(/^DRV-0[23467]$/.test(id)){
    return <Driver key={id+key} title={s.Screen} screen={id} tripId={key}/>
  }
  if(/^CUS-(0[2-9]|1[0-5])$/.test(id)){
    return <Customer key={id+key} screen={Number(id.slice(4))} title={s.Screen} record={key}/>
  }
  return <section className="workspace"><Link href="/screens">← Screen directory</Link>
    <h1>{s.Screen}</h1><div className="panel"><h2>Planned functionality</h2><p>{s.Requirements}</p>
    <p>This screen has not been implemented yet.</p></div></section>
}
