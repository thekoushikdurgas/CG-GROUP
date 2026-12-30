# CG GROUP · CG Transports

Local development snapshot of an own-fleet transport application. Next.js and Expo clients share a screen register and a FastAPI workflow contract. PostgreSQL owns the authorization and commercial state checks.

## Local startup

Use Python 3.12, Node 22 or 24, and Docker Compose. Run these commands from the repository root in PowerShell. For a new checkout only, create a private local environment file with two distinct credentials.

```powershell
if (!(Test-Path .env)) {
  @("CG_PG_PASSWORD=$([guid]::NewGuid().ToString('N'))","CG_RUNTIME_PASSWORD=$([guid]::NewGuid().ToString('N'))") | Set-Content .env -Encoding ascii
}
docker compose up -d postgres
docker compose ps
```

Wait for healthy status. The database binds to 127.0.0.1 on port 55432. Use a dedicated local cluster because the migrations create cluster roles.

```powershell
python -m venv backend/.venv
backend/.venv/Scripts/python.exe -m pip install -r backend/requirements.txt
backend/.venv/Scripts/python.exe backend/local.py migrate
backend/.venv/Scripts/python.exe backend/local.py serve
```

The API listens on 127.0.0.1 port 8100. In a second terminal run the following.

```powershell
npm install
npm run web
```

Visit http://127.0.0.1:3100. A local operator can issue an isolated synthetic customer session with `backend/.venv/Scripts/python.exe backend/local.py customer` from an interactive terminal. Keep this 30-minute credential private. This development tool cannot issue staff or owner credentials. Empty business configuration may prevent submission. Do not use real customer data.

## Scope

The customer enquiry flow and selected quote and booking operations are under construction. The screen register includes planned screens. The OpenAPI design is broader than the running API. Device tests, production identity and MFA enrollment, provider connections and remaining operational screens are incomplete. Domain tests alone do not establish end-to-end readiness. No deployment is supported.

Run `node --test apps/mobile/workflow.test.js` for native workflow tests. From backend, run `.venv/Scripts/python.exe -m pytest tests` for backend tests. Access SQL scripts are intended only for disposable databases at their matching migration revision. Down migrations remove data.
