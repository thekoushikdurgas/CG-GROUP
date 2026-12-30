"""Private API transactions. Clients never supply database identity settings."""
import hashlib
import os
import re
from typing import Annotated

import psycopg
from fastapi import Header, HTTPException
from psycopg.rows import dict_row


def session(authorization: Annotated[str | None, Header()] = None):
    match = re.fullmatch(r"(?i:Bearer) ([!-~]{32,512})", authorization or "")
    if not match:
        raise HTTPException(401, "Authentication required")
    dsn = os.getenv("CG_DATABASE_URL")
    if not dsn:
        raise HTTPException(503, "Database unavailable")
    digest = hashlib.sha256(match[1].encode("ascii")).digest()
    with psycopg.connect(dsn, row_factory=dict_row, connect_timeout=5) as db:
        db.execute("SET LOCAL ROLE cg_runtime")
        db.execute("SET LOCAL statement_timeout='8s'")
        actor = db.execute("SELECT * FROM cg.authenticate(%s)", (digest,)).fetchone()
        if not actor:
            raise HTTPException(401, "Authentication required")
        db.execute(
            "SELECT set_config('cg.user_id',%s,true),set_config('cg.session_id',%s,true)",
            (str(actor["user_id"]), str(actor["session_id"])),
        )
        if not db.execute("SELECT cg.actor() IS NOT NULL AS valid").fetchone()["valid"]:
            raise HTTPException(401, "Authentication required")
        yield db
