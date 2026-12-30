"""Local operator utilities. Only synthetic customers can receive development tokens."""
import argparse
import hashlib
import os
from pathlib import Path
import secrets
import sys
import uuid

import psycopg
from psycopg import sql
from alembic.config import Config
from alembic import command

ROOT = Path(__file__).resolve().parent


def configuration():
    lines = (ROOT.parent / ".env").read_text(encoding="utf-8-sig").splitlines()
    conf = dict(line.split("=", 1) for line in lines if "=" in line and not line.startswith("#"))
    port = int(os.getenv("CG_PG_PORT", conf.get("CG_PG_PORT", "55432")))
    admin, runtime = (conf[k] for k in ("CG_PG_PASSWORD", "CG_RUNTIME_PASSWORD"))
    if admin == runtime or any(len(p) < 24 or not p.isalnum() for p in (admin, runtime)):
        raise ValueError("Use distinct random alphanumeric local passwords of at least 24 characters")
    suffix = f"@127.0.0.1:{port}/cg_transports"
    return "postgresql://cg_dev:" + admin + suffix, "postgresql://cg_api:" + runtime + suffix, runtime


def migrate(admin, password):
    os.environ["CG_MIGRATION_URL"] = admin.replace("postgresql:", "postgresql+psycopg:")
    command.upgrade(Config(str(ROOT / "alembic.ini")), "head")
    with psycopg.connect(admin) as db:
        if not db.execute("SELECT 1 FROM pg_roles WHERE rolname='cg_api'").fetchone():
            db.execute(sql.SQL("CREATE ROLE cg_api LOGIN NOINHERIT PASSWORD {}").format(sql.Literal(password)))
            db.execute("GRANT cg_runtime TO cg_api")
        else:
            flags = db.execute("""SELECT rolsuper OR rolcreatedb OR rolcreaterole OR rolbypassrls
                OR rolinherit OR NOT pg_has_role('cg_api','cg_runtime','MEMBER')
                FROM pg_roles WHERE rolname='cg_api'""").fetchone()
            if flags[0]:
                raise RuntimeError("Unexpected runtime privileges")


def customer(admin):
    token = secrets.token_urlsafe(48)
    with psycopg.connect(admin) as db:
        db.execute("INSERT INTO cg.roles VALUES ('customer') ON CONFLICT DO NOTHING")
        uid = db.execute("INSERT INTO cg.users(subject,active) VALUES (%s,true) RETURNING id",
                         ("local-synthetic-" + str(uuid.uuid4()),)).fetchone()[0]
        db.execute("INSERT INTO cg.user_roles(user_id,role_code) VALUES (%s,'customer')", (uid,))
        db.execute("INSERT INTO cg.profiles(user_id,display_name,locale) VALUES (%s,'Test customer','en')", (uid,))
        sid = db.execute("""INSERT INTO cg.sessions(user_id,expires_at)
            VALUES (%s,now()+interval '30 minutes') RETURNING id""", (uid,)).fetchone()[0]
        db.execute("INSERT INTO cg.session_tokens VALUES (%s,%s)", (sid, hashlib.sha256(token.encode()).digest()))
    return token


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["migrate", "customer", "serve"])
    args = parser.parse_args()
    admin, runtime, password = configuration()
    if args.action == "migrate":
        migrate(admin, password)
        with psycopg.connect(runtime) as db:
            db.execute("SET LOCAL ROLE cg_runtime")
            print("Runtime connection OK")
    elif args.action == "customer":
        if not sys.stdout.isatty():
            sys.exit("Issue temporary credentials only at an interactive local terminal")
        print(customer(admin))
    else:
        import uvicorn
        os.environ["CG_DATABASE_URL"] = runtime
        uvicorn.run("app.main:app", host="127.0.0.1", port=8100, access_log=False)
