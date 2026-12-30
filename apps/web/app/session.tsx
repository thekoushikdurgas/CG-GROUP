'use client'
import {createContext, useContext, useState, type ReactNode} from 'react'

type Account={display_name:string;roles:string[]}
type SessionValue={token:string; account?:Account; leave:()=>void; connect:(t:string, role:string)=>Promise<void>}
export const Auth=createContext<SessionValue>({token:'',leave:()=>{},connect:async()=>{}})

export async function api<T>(token:string,path:string,command?:{key:string;body:object}):Promise<T>{
  const headers:Record<string,string>={Authorization:'Bearer '+token}
  if(command){
    headers['Idempotency-Key']=command.key
    headers['Content-Type']='application/json'
  }
  const response=await fetch('/v1/'+path,{headers,method:command?'POST':'GET',body:command?JSON.stringify(command.body):undefined,cache:'no-store',redirect:'error',signal:AbortSignal.timeout(15000)})
  if(!response.ok){
    const messages:Record<number,string>={
      401:'Session missing or expired. Disconnect and sign in again.',
      403:'Your account does not have permission for this action.',
      404:'Record or service unavailable.',
      409:'The record changed. Reload the latest details before continuing.',
      422:'Check the entered values and try again.'
    }
    throw new Error(messages[response.status] || 'The local service is unavailable. Please retry.')
  }
  return response.json()
}

export function Session({children}:{children:ReactNode}){
  const [user,setUser]=useState<{token:string;account?:Account}>({token:''})
  return <Auth.Provider value={{...user,leave:()=>setUser({token:''}), connect:async (token,role)=>{
    const account=await api<Account>(token,'me')
    if(!account.roles.includes(role))throw new Error('Use a '+role+' session for this area.')
    setUser({account,token})
  }}}>{children}</Auth.Provider>
}

export function Connection({role='customer'}:{role?:'customer'|'driver'}){
  const {connect}=useContext(Auth)
  const [busy,setBusy]=useState(false)
  const [error,setError]=useState('')
  return <form className="panel" onSubmit={async e=>{
    e.preventDefault()
    const form=e.currentTarget
    const token=String(new FormData(form).get('token')).trim()
    setBusy(true)
    try{await connect(token,role)}catch(err){setError(err instanceof Error?err.message:'Could not connect.')}
    finally{form.reset();setBusy(false)}
  }}>
    <h2>Connect a local {role} session</h2>
    <p>Use a temporary token issued by your local operator. Refreshing the page clears it. Use synthetic data only.</p>
    <label>Session token<input name="token" type="password" required autoComplete="off"/></label>
    {error&&<p role="alert">{error}</p>}
    <button disabled={busy}>{busy?'Checking…':'Connect'}</button>
  </form>
}
