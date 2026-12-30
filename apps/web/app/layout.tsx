import './globals.css'
import Link from 'next/link'
import { Session } from './session'

export const metadata = { title:'CG Transports · CG Group', description:'Request a quotation for goods transport with the CG Group fleet.' }

export default function Layout({children}:{children:React.ReactNode}) {
  return <html lang="en"><body>
    <a href="#main" className="skip">Skip to content</a>
    <Session>
      <header><div className="wrap top">
        <Link className="brand" href="/"><b>CG</b><span>CG GROUP<strong>TRANSPORTS</strong></span></Link>
        <nav aria-label="Customer"><Link href="/screens/CUS-09">Enquiries</Link><Link href="/screens/CUS-11">Quotations</Link><Link href="/screens/CUS-14">Bookings</Link></nav>
        <Link className="button" href="/screens/CUS-02">New request</Link>
      </div></header>
      <main id="main">{children}</main>
      <footer><div className="wrap top"><span>CG Group · Local development</span><Link href="/screens">Screen directory</Link></div></footer>
    </Session>
  </body></html>
}
