import Link from 'next/link'
import screens from '../../../../packages/contracts/screens.json'
export default function Directory(){
  return <div className="wrap process"><h1>Screen directory</h1>
    <p>Development catalogue. Some pages contain only their approved requirements.</p>
    {Array.from(new Set(screens.map(s=>s.Portal))).map(portal=><section key={portal}><h2>{portal}</h2>
      <div className="directory">{screens.filter(s=>s.Portal===portal).map(s=><Link key={s.ID} href={'/screens/'+s.ID}>{s.ID} · {s.Screen}</Link>)}</div>
    </section>)}
  </div>
}
