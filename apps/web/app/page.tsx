import Link from 'next/link'

function FleetIllustration(){
  return <svg className="fleet" viewBox="0 0 560 338" aria-hidden="true" fill="none" stroke="#d4af37" strokeWidth="2" strokeLinejoin="round">
    <circle cx="292" cy="169" r="146" strokeOpacity=".15"/>
    <circle cx="292" cy="169" r="117" strokeOpacity=".25" strokeDasharray="4 8"/>
    <path strokeOpacity=".4" d="M10 248H546M42 262H408M90 276H180M120 80H368M32 134H111M12 151H78M62 168H91"/>
    <path d="M88 106H362V212H88z" fill="#29241b"/>
    {Array.from({length:24},(_,i)=><path key={i} d={`M${99+i*11} 110v98`} strokeOpacity=".26"/>)}
    <path d="M362 143V89Q413 90 445 143M369 212V142H443L472 183V212Z" fill="#D4AF37"/>
    <path d="M400 149H439L459 180H400ZM379 149H392V180H379Z" fill="#171717"/>
    <path d="M87 214H481V227H87z" fill="#29241b"/>
    <path d="M396 145V212M402 188H412M460 202H471" stroke="#171717"/>
    {[132,181,322,432].map(x=><g key={x}><circle cx={x} cy="226" r="22" fill="#111"/><circle cx={x} cy="226" r="11"/><circle cx={x} cy="226" r="4" fill="#d4af37"/></g>)}
    <path d="M178 106L157 212H268L289 106" fill="#171717" stroke="none"/>
    <text x="221" y="175" textAnchor="middle" fill="#d4af37" stroke="none" fontWeight="800" fontFamily="Georgia, serif" fontSize="48">CG</text>
  </svg>
}

export default function Home(){
  return <>
    <div className="hero"><div className="wrap split">
      <div><p className="eyebrow">CG Group · Own fleet</p>
      <h1>Goods transport,<br/><em>planned with you.</em></h1>
      <p>Share your pickup, delivery and cargo details. Review an itemised quotation before committing to a trip.</p>
      <div className="actions"><Link className="button" href="/screens/CUS-02">Request a quotation →</Link><Link href="/screens/CUS-14">View my bookings</Link></div>
      </div>
      <FleetIllustration/>
    </div></div>
    <section className="wrap process">
      <h2>From enquiry to dispatch</h2>
      <ol>{[
        ['Tell us what moves','Choose your stops, schedule and preferred vehicle. Save your request as you go.'],
        ['Review the price','Check charges and expiry. Accept, decline or request changes to the quotation.'],
        ['Get confirmation','After you accept, the owner confirms the booking and assigns a vehicle and driver.']
      ].map(([title,body],i)=><li key={title}><span>0{i+1}</span><h3>{title}</h3><p>{body}</p></li>)}</ol>
    </section>
  </>
}
