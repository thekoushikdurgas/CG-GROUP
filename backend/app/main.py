"""Run locally from backend with uvicorn app.main:app --host 127.0.0.1."""
from uuid import uuid4

import psycopg
from fastapi import FastAPI
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from starlette.exceptions import HTTPException

from . import commands, reads

app = FastAPI(title="CG Transports", debug=False)
app.include_router(reads.router, prefix="/v1")
app.include_router(commands.router, prefix="/v1")


@app.middleware("http")
async def private_response(request, call_next):
    response = await call_next(request)
    response.headers["Cache-Control"] = "no-store"
    return response


def problem(status):
    messages = {401: "Authentication required", 403: "Access denied", 404: "Record unavailable",
                409: "State changed or conflicting request", 422: "Check submitted fields",
                503: "Service unavailable"}
    return JSONResponse({"code": f"HTTP_{status}", "message": messages.get(status, "Request rejected"),
                         "request_id": str(uuid4())}, status_code=status)


@app.exception_handler(HTTPException)
async def http_error(request, exc):
    return problem(exc.status_code)


@app.exception_handler(RequestValidationError)
async def validation_error(request, exc):
    return problem(422)


@app.exception_handler(psycopg.Error)
async def database_error(request, exc):
    code = exc.sqlstate or ""
    status = {"42501": 403, "P0002": 404, "CG409": 409, "CG422": 422,
              "23505": 409, "23P01": 409, "40001": 409, "40P01": 409}.get(code)
    return problem(status or (422 if code.startswith(("22", "23")) else 503))


@app.get("/health")
def health():
    return {"status": "alive"}
