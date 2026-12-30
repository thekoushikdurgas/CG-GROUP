'use client'
import Link from 'next/link'
import {useRouter} from 'next/navigation'
import {useContext,useEffect,useRef,useState,type FormEvent} from 'react'
import {api,Auth,Connection} from './session'

type Stop={address_line:string;contact_name:string;phone:string}
type Cargo={goods:string;weight_g:number;packages:number;length_mm:number;width_mm:number;height_mm:number;handling?:string}
type Row={id:string;state:string;revision:number;reference?:string;pickup?:Stop;delivery?:Stop;pickup_at?:string;delivery_at?:string;cargo_items?:Cargo[];category_id?:string;requirements?:string;version?:number;expires_at?:string;total_paise?:number;items?:{description:string;amount_paise:number}[];confirmed_at?:string;cancellation_reason?:string}
type Category={id:string;name:string;body_type:string}
type Page<T>={items:T[];next_cursor:string|null}
type Props={screen:number;title:string;record:string}
const href=(n:number,id='')=>'/screens/CUS-'+String(n).padStart(2,'0')+(id?'?record='+encodeURIComponent(id):'')
const date=(v?:string)=>v?new Date(v).toLocaleString('en-IN',{timeZone:'Asia/Kolkata',dateStyle:'medium',timeStyle:'short'})+' IST':'Unscheduled'
const local=(v?:string)=>v?new Date(Date.parse(v)+19800000).toISOString().slice(0,16):''
const money=(n:number)=>new Intl.NumberFormat('en-IN',{style:'currency',currency:'INR'}).format(n/100)
const names=['Pickup','Delivery','Cargo','Vehicle','Review']
const message=(e:unknown)=>e instanceof Error?e.message:'Unable to connect to the local API.'

export default function Customer(props:Props){
 const {account,leave}=useContext(Auth)
 return <section className="workspace">
   <div className="line"><span>Customer workspace</span>{account&&<button className="plain" onClick={leave}>{account.display_name} · Disconnect</button>}</div>
   <h1>{props.title}</h1>
   {account?.roles.includes('customer')?<Workflow {...props}/>:<Connection/>}
 </section>
}

function Workflow({screen:n,record:id}:Props){
 const {token}=useContext(Auth)
 const router=useRouter()
 const list=[2,9,11,14].includes(n)
 const resource=n>=14?'bookings':n>=11?'quotation-versions':'enquiries'
 const base=n>=14?14:n>=11?11:9
 const [data,setData]=useState<Row>()
 const [rows,setRows]=useState<Row[]>([])
 const [categories,setCategories]=useState<Category[]>([])
 const [cursor,setCursor]=useState('')
 const [next,setNext]=useState('')
 const [filter,setFilter]=useState('')
 const [query,setQuery]=useState('')
 const [reload,refresh]=useState(0)
 const [error,setError]=useState('')
 const [loading,load]=useState(true)
 const [busy,setBusy]=useState(false)
 const last=useRef({key:'',payload:''})
 useEffect(()=>{
   let alive=true
   load(true)
   setError('')
   async function read(){
    if(list){
      const page=await api<Page<Row>>(token,resource+(cursor?'?cursor='+encodeURIComponent(cursor):''))
      if(alive){setRows(page.items);setNext(page.next_cursor||'')}
    }else if(id){
      const item=await api<Row>(token,resource+'/'+id)
      if(alive)setData(item)
    }
    if(n===6||n===7){
      const options=await api<Page<Category>>(token,'vehicle-categories?limit=100')
      if(alive)setCategories(options.items)
    }
   }
   read().catch(e=>{if(alive)setError(message(e))}).finally(()=>{if(alive)load(false)})
   return ()=>{alive=false}
 },[token,resource,list,id,n,reload,cursor])
 const itemPath=resource+'/'+id
 async function send(path:string,body:object,destination:number){
   if(busy)return
   const payload=JSON.stringify([path,body])
   if(last.current.payload!==payload)last.current={key:crypto.randomUUID(),payload}
   setBusy(true);setError('')
   try{
     const receipt=await api<Row>(token,path,{body,key:last.current.key})
     if(!receipt.id||!receipt.state)throw new Error('No valid receipt. Retry to confirm the result.')
     router.push(href(destination,receipt.id))
   }catch(e){setBusy(false);setError(message(e))}
 }
 if(loading)return <p role="status">Loading…</p>
 const warning=error&&<div role="alert">{error} <button className="plain" onClick={()=>refresh(r=>r+1)}>Reload</button></div>
 if(list){
   const subset=rows.filter(r=>n!==2||r.state==='draft')
   const visible=subset.filter(r=>(!filter||r.state===filter)&&(r.reference||r.id).toLowerCase().includes(query.toLowerCase()))
   return <>
    {n===2&&<div className="panel"><h2>Plan your shipment</h2><p>Enter both stops, describe the goods and choose a vehicle. Each completed step saves a draft. Only submission sends it for pricing.</p><Link className="button" href={href(3)}>Start with pickup →</Link></div>}
    {n===9&&<Link className="button" href={href(2)}>New request</Link>}
    {n===2?<h2>Resume a draft</h2>:<div className="fields">
      <label>Search this page<input type="search" value={query} onChange={e=>setQuery(e.target.value)}/></label>
      <label>Status<select value={filter} onChange={e=>setFilter(e.target.value)}><option value="">All statuses</option>{Array.from(new Set(subset.map(r=>r.state))).map(s=><option key={s}>{s}</option>)}</select></label>
    </div>}
    {warning}
    {!error&&!visible.length&&<p>{filter||query?'No matching records.':'No records on this page.'}</p>}
    {visible.map(r=><Link key={r.id} className="panel row" href={href(n===2?3:base+1,r.id)}>
      <strong>{r.reference||r.id}</strong><span>{r.state.replaceAll('_',' ')}</span>
      <span>{r.total_paise!==undefined?money(r.total_paise)+' · Expires '+date(r.expires_at):date(r.confirmed_at||r.pickup_at)}</span>
    </Link>)}
    <div className="actions">{cursor&&<button onClick={()=>setCursor('')}>First page</button>}{next&&<button onClick={()=>setCursor(next)}>Next page</button>}</div>
   </>
 }
 if(!data&&(n!==3||id))return <>{warning}<Link href={href(base)}>Choose a record</Link></>
 if(n===8&&data?.state!=='submitted')return <Link href={href(10,id)}>Check enquiry status</Link>
 if(n===8)return <div className="panel"><h2>Enquiry received</h2><strong>{data?.reference||id}</strong><p>Your request is awaiting review. Booking requires an accepted quotation and owner confirmation.</p><Link href={href(10,id)}>View enquiry →</Link></div>
 if(n===15&&data)return <div className="panel"><h2>{data.state}</h2><p>Booking {id}</p><p>Confirmed {date(data.confirmed_at)}</p>{data.cancellation_reason&&<p>{data.cancellation_reason}</p>}<Link href={href(14)}>All bookings</Link></div>
 if((n===12||n===13)&&data){
  const live=data.state==='sent'&&Date.parse(data.expires_at||'')>Date.now()
  const decide=(verb:string,extra:object={})=>send(itemPath+'/'+verb,{version:data.version,expected_revision:data.revision,...extra},n===13?12:11)
  return <div className="panel"><h2>Version {data.version} · {data.state}</h2><p>{id}</p>
    {data.items?.map((x,i)=><p className="line" key={i}>{x.description}<strong>{money(x.amount_paise)}</strong></p>)}
    <h3>Total {money(data.total_paise!)}</h3><p>Expires {date(data.expires_at)}</p>
    {live&&n===13&&<form onSubmit={e=>{e.preventDefault();decide('request-revision',{reason:new FormData(e.currentTarget).get('reason')})}}>
     <label>Reason and changed requirements<textarea required maxLength={512} name="reason"/></label><button disabled={busy}>Request revision</button>
    </form>}
    {live&&n===12&&<><p>Acceptance still requires owner confirmation.</p><div className="actions"><button disabled={busy} onClick={()=>confirm('Accept this quotation?')&&decide('accept')}>Accept</button><button disabled={busy} className="plain" onClick={()=>confirm('Decline this quotation?')&&decide('decline')}>Decline</button><Link href={href(13,id)}>Request changes</Link></div></>}
    {warning}<Link href={href(11)}>All quotations</Link>
  </div>
 }
 const cargo=data?.cargo_items?.[0]
 if(n===10&&data)return <div className="panel"><h2>{data.reference} · {data.state}</h2><Summary data={data}/><Link href={data.state==='draft'?href(3,id):href(11)}>{data.state==='draft'?'Resume draft':'View quotations'}</Link></div>
 if(data&&data.state!=='draft')return <Link href={href(10,id)}>This request has left draft status. View enquiry →</Link>
 function submit(e:FormEvent<HTMLFormElement>){
   e.preventDefault()
   const form=new FormData(e.currentTarget)
   const value=(name:string)=>String(form.get(name)||'').trim()
   const body:Record<string,unknown>=data?{expected_revision:data.revision}:{}
   if(n<=4){
     const stop=n===3?'pickup':'delivery'
     body[stop]={address_line:value('address_line'),contact_name:value('contact_name'),phone:value('phone')}
     const time=value('time')+':00+05:30'
     if((n===4&&data?.pickup_at&&Date.parse(data.pickup_at)>=Date.parse(time))||(n===3&&data?.delivery_at&&Date.parse(data.delivery_at)<=Date.parse(time)))return setError('Delivery must be later than pickup.')
     body[stop+'_at']=time
   }else if(n===5){
     body.cargo_items=[{goods:value('goods'),packages:Number(value('packages')),weight_g:Math.round(Number(value('kg'))*1000),length_mm:Number(value('length_mm')),width_mm:Number(value('width_mm')),height_mm:Number(value('height_mm')),handling:value('handling')||undefined}]
   }else if(n===6){
     body.category_id=value('category_id')
     if(value('requirements'))body.requirements=value('requirements')
   }else body.consent='accepted'
   send(!id?'enquiries':itemPath+(n===7?'/submit':'/save'),body,n+1)
 }
 const stop=n===3?data?.pickup:data?.delivery
 return <><p>Step {n-2} of 5 · {names[n-3]}</p><progress max={5} value={n-2}/>
 <form className="panel" onSubmit={submit}>
  <fieldset disabled={busy}>
   {n<=4&&<>
     <label>Full address with PIN code<textarea required maxLength={512} name="address_line" defaultValue={stop?.address_line}/></label>
     <div className="fields"><label>{n===3?'Pickup contact':'Recipient'}<input required name="contact_name" maxLength={512} defaultValue={stop?.contact_name}/></label>
     <label>Phone number<input type="tel" name="phone" required minLength={7} maxLength={24} defaultValue={stop?.phone}/></label></div>
     <label>{names[n-3]} date and time (IST)<input type="datetime-local" required name="time" defaultValue={local(n===3?data?.pickup_at:data?.delivery_at)}/></label>
   </>}
   {n===5&&<>
     <label>Goods and description<input required maxLength={512} name="goods" defaultValue={cargo?.goods}/></label>
     <div className="fields"><label>Total weight (kg)<input required type="number" min=".001" step=".001" name="kg" defaultValue={cargo?cargo.weight_g/1000:''}/></label>
     {(['packages','length_mm','width_mm','height_mm'] as const).map((k,i)=><label key={k}>{['Packages','Length (mm)','Width (mm)','Height (mm)'][i]}<input type="number" name={k} min="1" max="2147483647" required defaultValue={cargo?.[k]}/></label>)}</div>
     <label>Handling instructions (optional)<textarea name="handling" maxLength={512} defaultValue={cargo?.handling}/></label>
   </>}
   {n===6&&<>
     <label>Vehicle category and body type<select required name="category_id" defaultValue={data?.category_id||''}><option value="">Choose a category</option>{categories.map(c=><option value={c.id} key={c.id}>{c.name} · {c.body_type}</option>)}</select></label>
     <p>{categories.length?'The owner checks capacity before dispatch.':'No categories available. Please retry later.'}</p>
     <label>Special requirements (optional)<textarea name="requirements" maxLength={512} defaultValue={data?.requirements}/></label>
   </>}
   {n===7&&data&&<><Summary data={data} categories={categories} edit/><label className="check"><input type="checkbox" required/>I confirm these details and consent to processing for a quotation. This request does not confirm a booking.</label></>}
   {warning}
   <div className="actions"><Link href={href(n-1,n===3?'':id)}>← Back</Link><button disabled={busy||(n===6&&!categories.length)||(n===5&&(data?.cargo_items?.length||0)>1)}>{busy?'Saving…':n===7?'Submit enquiry':'Save and continue →'}</button></div>
   {n===5&&(data?.cargo_items?.length||0)>1&&<p>Editing multiple cargo lines is unavailable.</p>}
  </fieldset>
 </form></>
}

function Summary({data:d,categories=[],edit=false}:{data:Row;categories?:Category[];edit?:boolean}){
 const stop=(s?:Stop,t?:string)=>s?[s.address_line,s.contact_name,s.phone,date(t)].join(' · '):'Missing'
 const fields=[stop(d.pickup,d.pickup_at),stop(d.delivery,d.delivery_at),d.cargo_items?.map(c=>[c.goods,c.packages+' packages',c.weight_g/1000+' kg',[c.length_mm,c.width_mm,c.height_mm].join(' × ')+' mm',c.handling].filter(Boolean).join(' · ')).join(', '),[categories.find(c=>c.id===d.category_id)?.name||d.category_id,d.requirements].filter(Boolean).join(' · ')]
 return <dl>{names.slice(0,4).map((name,i)=><div key={name}><dt className="line">{name}{edit&&<Link href={href(i+3,d.id)}>Edit {name.toLowerCase()}</Link>}</dt><dd>{fields[i]||'Missing'}</dd></div>)}</dl>
}
