'use client'
import Link from 'next/link'
import {useContext, useEffect, useRef, useState, type FormEvent} from 'react'
import {api, Auth, Connection} from './session'

type Trip = {
  id: string
  state: string
  revision: number
  assignment_id?: string
  milestones?: {kind: string; occurred_at: string}[]
}
const listPath = '/screens/DRV-02'
const tripPath = (screen: string, id: string) => '/screens/'+screen+'?record='+encodeURIComponent(id)
const labels: Record<string, string> = {picked_up:'Pickup confirmed',in_transit:'In transit',delivered:'Delivery confirmed'}
const commands: Record<string, {state: string; verb: string; label: string}> = {
  'DRV-04': {state:'assigned',verb:'pickup',label:'Confirm pickup'},
  'DRV-06': {state:'picked_up',verb:'start',label:'Start transit'},
  'DRV-07': {state:'in_transit',verb:'deliver',label:'Confirm delivery'},
}
const lines = (value: FormDataEntryValue | null) =>
  String(value ?? '').split(/\r?\n/).map(line=>line.trim()).filter(Boolean)

export default function Driver({title,screen,tripId}:{title:string;screen:string;tripId:string}){
  const {token, account, leave}=useContext(Auth)
  const [trips,setTrips]=useState<Trip[]>([])
  const [trip,setTrip]=useState<Trip>()
  const [cursor,setCursor]=useState('')
  const [next,setNext]=useState('')
  const [reload,setReload]=useState(0)
  const [loading,setLoading]=useState(true)
  const [busy,setBusy]=useState(false)
  const [error,setError]=useState('')
  const pending=useRef<{signature:string; key:string; body:object}|undefined>(undefined)
  const ready=!!account?.roles.includes('driver')
  useEffect(()=>{
    if(!ready)return
    let active=true
    setLoading(true)
    setError('')
    async function fetchRecords(){
      if(screen==='DRV-02'){
        const page=await api<{items:Trip[];next_cursor:string|null}>(token,'trips'+(cursor?'?cursor='+cursor:''))
        if(active){setTrips(page.items);setNext(page.next_cursor??'')}
      }else if(tripId){
        const detail=await api<Trip>(token,'trips/'+tripId)
        if(active)setTrip(detail)
      }
    }
    fetchRecords().catch(err=>{
      if(active){setTrip(undefined);setTrips([]);setNext('');setError(err.message)}
    }).finally(()=>{if(active)setLoading(false)})
    return ()=>{active=false}
  },[ready,token,screen,tripId,cursor,reload])

  const action=commands[screen]
  async function submit(event:FormEvent<HTMLFormElement>){
    event.preventDefault()
    if(!trip?.assignment_id || !action || busy || loading)return
    const data=new FormData(event.currentTarget)
    const fields=action.verb==='pickup' ? {checklist:lines(data.get('checklist')),evidence_id:String(data.get('evidence')).trim()}
      :action.verb==='deliver' ? {recipient:String(data.get('recipient')).trim(),exceptions:lines(data.get('exceptions'))} : {}
    if(('checklist' in fields && fields.checklist?.length===0) || ('recipient' in fields && !fields.recipient)){
      setError('Enter the required details before confirming.')
      return
    }
    const body={...fields,assignment_id:trip.assignment_id,expected_revision:trip.revision}
    const signature=JSON.stringify(body)
    if(pending.current?.signature!==signature){
      pending.current={signature,key:crypto.randomUUID(),body:{...body,event_key:crypto.randomUUID(),occurred_at:new Date().toISOString()}}
    }
    setBusy(true)
    setError('')
    try{
      const receipt=await api<{state:string;revision:number}>(token,'trips/'+trip.id+'/'+action.verb,pending.current)
      pending.current=undefined
      setTrip({...trip,...receipt})
      setReload(value=>value+1)
    }catch(err){
      setError(err instanceof Error ? err.message : 'Unable to confirm. Retry with the same details.')
    }finally{setBusy(false)}
  }

  const nextScreen=trip && Object.keys(commands).find(id=>commands[id].state===trip.state)
  return <section className="workspace">
    <div className="line"><Link href={listPath}>Assigned trips</Link>{ready&&<button onClick={leave}>Disconnect</button>}</div>
    <h1>{title}</h1>
    {!ready ? <Connection role="driver"/> : <>
      {loading&&<p role="status">Loading trips…</p>}
      {error&&<p role="alert">{error}</p>}
      <button className="plain" disabled={loading||busy} onClick={()=>setReload(value=>value+1)}>Refresh</button>
      {screen==='DRV-02'&&<div className="panel">
        {!loading&&!error&&!trips.length&&<p>No trips on this page.</p>}
        {trips.map(row=><p key={row.id}><Link href={tripPath('DRV-03',row.id)}>{labels[row.state]??row.state} · {row.id}</Link></p>)}
        {cursor&&<button onClick={()=>setCursor('')}>First page</button>}
        {next&&<button onClick={()=>setCursor(next)}>Next page</button>}
      </div>}
      {trip&&<div className="panel">
        <p role="status">{labels[trip.state]??trip.state}</p>
        {trip.milestones?.map((item,index)=><p key={index}>{labels[item.kind]??item.kind} · {new Date(item.occurred_at).toLocaleString('en-IN',{timeZone:'Asia/Kolkata'})} IST</p>)}
        {nextScreen&&nextScreen!==screen&&trip.assignment_id&&<Link href={tripPath(nextScreen,trip.id)}>{commands[nextScreen].label} →</Link>}
        {action&&trip.assignment_id&&trip.state===action.state&&<form onSubmit={submit}>
          <p>Complete this step while safely stopped.</p>
          {action.verb==='pickup'&&<>
            <label>Completed checks, one per line<textarea name="checklist" required maxLength={4000}/></label>
            <label>Scanned pickup evidence ID<input name="evidence" required pattern="[0-9a-fA-F-]{36}"/></label>
          </>}
          {action.verb==='deliver'&&<>
            <label>Recipient<input name="recipient" required maxLength={512}/></label>
            <label>Exceptions, one per line (optional)<textarea name="exceptions" maxLength={4000}/></label>
          </>}
          <button disabled={busy||loading}>{busy?'Saving…':action.label}</button>
        </form>}
        {trip.state==='delivered'&&<p>Delivery recorded. Proof of delivery is reviewed separately.</p>}
      </div>}
    </>}
  </section>
}
