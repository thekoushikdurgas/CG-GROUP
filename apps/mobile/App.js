import React, { useEffect, useRef, useState } from 'react'
import { ActivityIndicator, BackHandler, KeyboardAvoidingView, Platform, Pressable, SafeAreaView, ScrollView, StatusBar, StyleSheet, Switch, Text, TextInput, View } from 'react-native'
import { randomUUID } from 'expo-crypto'
import screens from '../../packages/contracts/screens.json'
import { payload, restore } from './workflow'

const base = Platform.OS === 'android' ? 'http://10.0.2.2:8100/v1' : 'http://127.0.0.1:8100/v1'
const steps = ['My enquiries','Pickup','Delivery','Cargo','Vehicle','Review request','Request received','Enquiry details','Screen index']
const labels = {goods:'Goods and description',packages:'Package count',weight_g:'Total weight (g)',length_mm:'Length (mm)',width_mm:'Width (mm)',height_mm:'Height (mm)',handling:'Handling instructions (optional)'}
const stopFields = {address_line:'Full address',contact_name:'Contact name',phone:'Phone number',at:'Date and time in IST'}
const detailPath = id => '/enquiries/'+encodeURIComponent(id)

function Button({label, onPress, secondary, disabled}) {
  return <Pressable accessibilityRole="button" accessibilityState={{disabled:!!disabled}} disabled={disabled}
    style={({pressed})=>[s.button,secondary&&s.secondary,(pressed||disabled)&&{opacity:0.55}]} onPress={onPress}>
    <Text style={s.bold}>{label}</Text>
  </Pressable>
}

export default function App() {
  const [step,setStep]=useState(0), [token,setToken]=useState(''), [account,setAccount]=useState(null)
  const [form,setForm]=useState({}), [draft,setDraft]=useState(null), [detail,setDetail]=useState(null)
  const [categories,setCategories]=useState([]), [rows,setRows]=useState([]), [cursor,setCursor]=useState(null)
  const [search,setSearch]=useState(''), [consent,setConsent]=useState(false)
  const [error,setError]=useState(''), [busy,setBusy]=useState(false)
  const lock=useRef(false), retry=useRef(null), scroll=useRef(null)
  const go=n=>{setError('');setStep(n);scroll.current?.scrollTo({y:0,animated:false})}

  async function api(path, body) {
    const headers={Authorization:'Bearer '+token.trim()}
    const data=body && JSON.stringify(body)
    if(body){
      const signature=path+' '+data
      if(retry.current?.signature !== signature) retry.current={signature,key:randomUUID()}
      headers['Idempotency-Key']=retry.current.key
      headers['Content-Type']='application/json'
    }
    const abort=new AbortController()
    const timer=setTimeout(()=>abort.abort(),15000)
    let response
    try { response=await fetch(base+path,{headers,method:body?'POST':'GET',body:data,signal:abort.signal,redirect:'error'}) }
    catch { throw Error('Local service unavailable. Check the connection and retry the same action.') }
    finally { clearTimeout(timer) }
    if(!response.ok) throw Error(({401:'Session expired. Disconnect and reconnect.',403:'This action is unavailable to this account.',409:'Record changed. Refresh your enquiries and reopen the draft.',422:'Check the request details and try again.'})[response.status] || 'Could not complete the request. Retry or refresh your enquiries.')
    const result=await response.json()
    if(body && (!result.id || !result.state || !Number.isInteger(result.revision))) throw Error('Missing server confirmation. Refresh your enquiries.')
    if(body) retry.current=null
    return result
  }

  async function run(task){
    if(lock.current)return
    lock.current=true;setBusy(true);setError('')
    try{await task()}catch(e){setError(e.message)}
    finally{setBusy(false);lock.current=false}
  }
  async function load(next=null){
    const page=await api('/enquiries?limit=25'+(next?'&cursor='+encodeURIComponent(next):''))
    setRows(old=>next?[...old,...page.items]:page.items)
    setCursor(page.next_cursor)
  }
  function home(){ go(0); if(account)run(()=>load()) }
  function back(){ if(!busy){ if(step>=2 && step<=5)go(step-1); else home() } }
  useEffect(()=>{
    const sub=BackHandler.addEventListener('hardwareBackPress',()=>{if(!step&&!busy)return false;back();return true})
    return ()=>sub.remove()
  })
  function disconnect(){
    setToken('');setAccount(null);setDraft(null);setDetail(null);setForm({});setCategories([])
    setSearch('');setRows([]);setCursor(null);setConsent(false);retry.current=null;go(0)
  }
  async function connect(){
    const user=await api('/me')
    if(!user.roles.includes('customer'))throw Error('Connect a customer session to use this workspace.')
    setAccount(user);await load()
  }
  async function open(row){
    const record=await api(detailPath(row.id))
    if(record.state!=='draft'){setDetail(record);go(7);return}
    setForm(restore(record));setDraft(record);setConsent(false);go(1)
  }
  async function next(){
    const fields=payload(form,step)
    const receipt=draft?await api(detailPath(draft.id)+'/save',{...fields,expected_revision:draft.revision}):await api('/enquiries',fields)
    if(receipt.state!=='draft')throw Error('Draft status changed. Refresh enquiries.')
    setDraft(receipt);setConsent(false)
    if(step===3)setCategories((await api('/vehicle-categories?limit=100')).items)
    go(step+1)
  }
  async function submit(){
    payload(form,4)
    if(!consent || !draft)throw Error('Confirm the request details first.')
    const result=await api(detailPath(draft.id)+'/submit',{expected_revision:draft.revision,consent:'accepted'})
    if(result.state!=='submitted')throw Error('Submission is unconfirmed. Refresh enquiries.')
    setDraft(null);setDetail(result);setForm({});setConsent(false);go(6)
    const saved=await api(detailPath(result.id));setDetail(saved)
  }
  const field=(key,label,keyboardType='default')=><View key={key} style={s.group}>
    <Text style={s.bold}>{label}</Text>
    <TextInput style={s.input} accessibilityLabel={label} keyboardType={keyboardType} maxLength={512}
      placeholder={key.endsWith('_at')?'YYYY-MM-DD HH:mm':''} placeholderTextColor="#595959"
      value={form[key]||''} onChangeText={v=>{setForm(f=>({...f,[key]:v}));setConsent(false)}}/>
  </View>
  const stop=step===1?'pickup':'delivery'
  const visible=rows.filter(r=>(r.reference+' '+r.state).toLowerCase().includes(search.trim().toLowerCase()))
  const category=categories.find(c=>c.id===form.category_id)
  return <SafeAreaView style={s.safe}>
    <StatusBar barStyle="light-content" backgroundColor="#171717"/>
    <View style={s.header}>
      <Text style={s.brand}>CG  TRANSPORTS</Text>
      {step>0?<Button secondary label="Back" onPress={back} disabled={busy}/>:account?<Button secondary label="Disconnect" onPress={disconnect} disabled={busy}/>:null}
    </View>
    <KeyboardAvoidingView style={s.page} behavior={Platform.OS==='ios'?'padding':undefined}>
      <ScrollView ref={scroll} contentContainerStyle={s.body} keyboardShouldPersistTaps="handled">
        <View pointerEvents={busy?'none':'auto'} style={s.stack}>
          <Text style={s.eyebrow}>{step>=1&&step<=5?'TRANSPORT REQUEST   /   '+step+' OF 5':account?.display_name || 'CUSTOMER WORKSPACE'}</Text>
          <Text accessibilityRole="header" style={s.title}>{steps[step]}</Text>
          {step>=1&&step<=5&&<View style={s.row}>{[1,2,3,4,5].map(i=><View key={i} style={{flex:1,height:4,backgroundColor:i<=step?'#785B13':'#D5D5D0'}}/>)}</View>}
          {step===0 && !account && <>
            <Text style={s.copy}>Connect your locally provisioned customer session to create a request or resume a saved draft. Use synthetic data only.</Text>
            <Text style={s.bold}>Local session token</Text>
            <TextInput style={s.input} secureTextEntry autoCapitalize="none" autoCorrect={false} accessibilityLabel="Local session token" value={token} onChangeText={setToken}/>
            <Button label="Connect" disabled={!token.trim()} onPress={()=>run(connect)}/>
            <Button secondary label="Explore screen index" onPress={()=>go(8)}/>
          </>}
          {step===0 && account && <>
            <Button label="New transport request" onPress={()=>{setDraft(null);setForm({});setConsent(false);retry.current=null;go(1)}}/>
            <Text style={s.bold}>Search loaded requests</Text>
            <TextInput style={s.input} accessibilityLabel="Search by reference or status" placeholder="Reference or status" value={search} onChangeText={setSearch}/>
            <Button secondary label="Refresh enquiries" onPress={()=>run(()=>load())}/>
            {!visible.length && !busy && !error && <Text style={s.copy}>{search?'No matching records on loaded pages.':'No enquiries yet.'}</Text>}
            {visible.map(r=><Pressable key={r.id} accessibilityRole="button" style={s.card} onPress={()=>run(()=>open(r))}>
              <Text style={s.eyebrow}>{r.state.toUpperCase()}</Text><Text style={s.bold}>{r.reference}</Text>
              <Text style={s.copy}>{r.state==='draft'?'Resume draft →':'View details →'}</Text>
            </Pressable>)}
            {cursor && <Button secondary label="Load more" onPress={()=>run(()=>load(cursor))}/>}
          </>}
          {(step===1||step===2)&&Object.entries(stopFields).map(([key,label])=>field(stop+'_'+key,label,key==='phone'?'phone-pad':'default'))}
          {step===3&&Object.entries(labels).map(([key,label])=>field(key,label,['goods','handling'].includes(key)?'default':'number-pad'))}
          {step===4&&<>
            <Text style={s.copy}>Select a category for review. Dispatch will confirm capacity and availability.</Text>
            {!categories.length&&<Text style={s.copy}>No categories available. Your cargo details have been saved.</Text>}
            {categories.map(c=><Button secondary={category?.id!==c.id} key={c.id} label={(category?.id===c.id?'Selected · ':'')+c.name+' · '+c.body_type} onPress={()=>setForm({...form,category_id:c.id})}/>)}
            {field('requirements','Special requirements (optional)')}
          </>}
          {step>0&&step<5&&<>
            <Text style={s.copy}>Only completed steps are saved. Going back discards unsaved changes when you leave this request.</Text>
            <Button label="Save and continue" disabled={step===4&&!category} onPress={()=>run(next)}/>
          </>}
          {step===5&&<>
            {['pickup','delivery','cargo','vehicle'].map((key,i)=><Pressable accessibilityRole="button" style={s.card} key={key} onPress={()=>go(i+1)}>
              <Text style={s.eyebrow}>{steps[i+1]}   ·   Edit</Text>
              <Text style={s.copy}>{i<2?Object.keys(stopFields).map(k=>form[key+'_'+k]).join('\n')+' IST':i===2?Object.entries(labels).filter(([k])=>form[k]).map(([k,l])=>l+' · '+form[k]).join('\n'):[category?.name,category?.body_type,form.requirements].filter(Boolean).join('\n')}</Text>
            </Pressable>)}
            <Text style={s.bold}>This is a request for a quotation. Booking requires owner confirmation.</Text>
            <View style={s.row}><Switch accessibilityLabel="Confirm details" value={consent} onValueChange={setConsent}/><Text style={[s.copy,{flex:1}]}>I confirm these details and consent to sending this request.</Text></View>
            <Button label="Submit request" disabled={!consent} onPress={()=>run(submit)}/>
          </>}
          {(step===6||step===7)&&detail&&<>
            <View style={s.card}>
              <Text style={s.eyebrow}>{detail.state.toUpperCase()}</Text>
              <Text selectable style={s.bold}>{detail.reference||detail.id}</Text>
              {['pickup','delivery'].map(k=>detail[k]&&<Text key={k} style={s.copy}>{k==='pickup'?'From':'To'} · {detail[k].address_line}</Text>)}
              {detail.cargo_items?.map((c,i)=><Text key={i} style={s.copy}>{c.goods} · {c.packages} packages · {c.weight_g} g</Text>)}
            </View>
            {step===6&&<Text style={s.copy}>Your request is awaiting review. Check your enquiries for updates.</Text>}
            <Button label="My enquiries" onPress={home}/>
          </>}
          {step===8&&<>
            <Text style={s.copy}>Reference index only. Connect a customer session to use the enquiry workflow.</Text>
            {screens.map(r=><View style={s.card} key={r.ID}><Text style={s.bold}>{r.ID} · {r.Screen}</Text><Text style={s.copy}>{r.Requirements}</Text></View>)}
          </>}
        </View>
      </ScrollView>
      {busy&&<ActivityIndicator accessibilityLabel="Working" color="#785B13" style={s.notice}/>}
      {!!error&&<Text accessibilityRole="alert" accessibilityLiveRegion="assertive" style={s.notice}>{error}</Text>}
    </KeyboardAvoidingView>
  </SafeAreaView>
}

const s=StyleSheet.create({
  safe:{flex:1,backgroundColor:'#171717',paddingTop:Platform.OS==='android'?StatusBar.currentHeight:0},
  header:{paddingHorizontal:18,minHeight:66,flexDirection:'row',alignItems:'center',justifyContent:'space-between',gap:8},
  brand:{color:'#D4AF37',fontSize:16,fontWeight:'800',letterSpacing:1,flexShrink:1},
  page:{flex:1,backgroundColor:'#F7F7F4'},
  body:{padding:20,paddingBottom:48,maxWidth:640,width:'100%',alignSelf:'center'},
  stack:{gap:16},group:{gap:7},row:{flexDirection:'row',gap:8,alignItems:'center'},
  title:{fontWeight:'800',fontSize:30,lineHeight:38,color:'#171717'},
  eyebrow:{fontSize:13,fontWeight:'700',letterSpacing:1,color:'#785B13'},
  bold:{color:'#171717',fontWeight:'600',fontSize:16,lineHeight:22},
  copy:{color:'#595959',fontSize:16,lineHeight:24},
  input:{padding:14,borderWidth:1,borderRadius:8,borderColor:'#93938D',color:'#171717',backgroundColor:'white',minHeight:52,fontSize:16},
  button:{minHeight:48,alignItems:'center',justifyContent:'center',backgroundColor:'#D4AF37',borderRadius:9,padding:12},
  secondary:{backgroundColor:'#FFFFFF',borderWidth:1,borderColor:'#D5D5D0'},
  card:{gap:8,padding:16,borderWidth:1,borderColor:'#D5D5D0',borderRadius:12,backgroundColor:'white'},
  notice:{padding:16,color:'#991B1B',backgroundColor:'#FEE2E2',fontSize:16}
})
