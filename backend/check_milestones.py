"""Exercise driver commands and ledger-independent delivery using local Docker PostgreSQL."""
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from hashlib import sha256
import os
from pathlib import Path
import re
from secrets import token_urlsafe
from unittest.mock import patch
from uuid import uuid4

from fastapi.testclient import TestClient
import psycopg
from psycopg.rows import dict_row

from app.main import app
from local import configuration


def check():
    admin, runtime, _ = configuration()
    paths = Path(__file__).resolve().parent / "migrations"
    with psycopg.connect(admin, row_factory=dict_row) as db, db.transaction(force_rollback=True):
        for name in ("002_access.sql", "003_access.sql"):
            fixture = (paths / name).read_text(encoding="utf-8-sig")
            fixture = re.sub(r"^(BEGIN|ROLLBACK);[ \t]*$", "", fixture, flags=re.M)
            db.execute(fixture)
        db.execute("RESET ROLE")
        trip = db.execute("SELECT id,booking_id,revision FROM cg.trips WHERE state='assigned'").fetchone()
        assignment = db.execute("SELECT id,driver_id FROM cg.assignments WHERE trip_id=%s", (trip["id"],)).fetchone()
        db.execute("""UPDATE cg.assignments SET slot=tstzrange(now()-interval '2 hours',
                   now()+interval '1 hour','[)') WHERE id=%s""", (assignment["id"],))
        other_driver = db.execute("""INSERT INTO cg.users(subject,active)
            VALUES('other local driver',true) RETURNING id""").fetchone()["id"]
        db.execute("INSERT INTO cg.user_roles(user_id,role_code) VALUES (%s,'driver')", (other_driver,))
        evidence = db.execute("""
            WITH a AS (INSERT INTO cg.media_assets(uploader_id,purpose) VALUES (%s,'proof') RETURNING id)
            INSERT INTO cg.media_versions(asset_id,version,object_key,mime,bytes,scan_state)
            SELECT id,1,'test/pickup','image/png',1,'clean' FROM a RETURNING id
        """, (assignment["driver_id"],)).fetchone()["id"]

        def bearer(uid):
            token = token_urlsafe(48)
            row = db.execute("""INSERT INTO cg.sessions(user_id,expires_at)
                VALUES(%s,now()+interval '1 hour') RETURNING id""", (uid,)).fetchone()
            db.execute("INSERT INTO cg.session_tokens VALUES (%s,%s)", (row["id"], sha256(token.encode()).digest()))
            return {"Authorization": "Bearer " + token}

        headers = bearer(assignment["driver_id"])
        outsider = bearer(other_driver)
        customer = bearer("a0000000-0000-4000-8000-000000000002")
        url = "/v1/trips/" + str(trip["id"])

        @contextmanager
        def use_test_transaction(dsn, **kwargs):
            assert dsn == runtime
            with db.transaction():
                yield db
                db.execute("RESET ROLE")

        with patch("psycopg.connect", use_test_transaction), patch.dict(os.environ, CG_DATABASE_URL=runtime):
            with TestClient(app) as client:
                def command(action, body, expected, auth=headers, key=None):
                    response = client.post(url+"/"+action, json=body, headers={
                        **auth, "Idempotency-Key": key or str(uuid4()),
                    })
                    assert response.status_code == expected, (action, response.status_code, response.text)
                    return response.json()

                assert client.get(url, headers=headers).json()["assignment_id"] == str(assignment["id"])
                assert "assignment_id" not in client.get(url, headers=customer).json()
                assert client.get(url, headers=outsider).status_code == 404
                now = datetime.now(timezone.utc)
                initial = dict(assignment_id=str(assignment["id"]), event_key=str(uuid4()),
                               occurred_at=(now-timedelta(minutes=5)).isoformat(), expected_revision=trip["revision"])
                pickup = dict(initial, checklist=["Cargo secured"], evidence_id=str(evidence))
                command("pickup", pickup, 404, outsider)
                command("pickup", pickup, 403, customer)
                command("pickup", dict(pickup, evidence_id=str(uuid4())), 422)
                command("pickup", dict(pickup, occurred_at=(now+timedelta(hours=1)).isoformat()), 422)
                command("deliver", dict(initial, recipient="Test recipient", exceptions=[]), 409)

                key = str(uuid4())
                picked = command("pickup", pickup, 200, key=key)
                assert picked["state"] == "picked_up"
                assert command("pickup", pickup, 200, key=key) == picked
                command("pickup", dict(pickup, checklist=["changed"]), 409, key=key)
                start = dict(initial, event_key=str(uuid4()), expected_revision=picked["revision"],
                             occurred_at=(now-timedelta(minutes=2)).isoformat())
                command("start", dict(start, event_key=initial["event_key"]), 409)
                command("start", dict(start, occurred_at=(now-timedelta(minutes=6)).isoformat()), 422)
                in_transit = command("start", start, 200)
                assert in_transit["state"] == "in_transit"

                delivery = dict(initial, event_key=str(uuid4()), expected_revision=in_transit["revision"],
                                occurred_at=now.isoformat(), recipient="Test recipient", exceptions=["Packaging dent"])
                command("deliver", dict(delivery, expected_revision=picked["revision"]), 409)
                delivery_key = str(uuid4())
                delivered = command("deliver", delivery, 200, key=delivery_key)
                assert delivered["state"] == "delivered"
                assert command("deliver", delivery, 200, key=delivery_key) == delivered
                timeline = client.get(url, headers=customer).json()["milestones"]
                assert [event["kind"] for event in timeline] == ["picked_up", "in_transit", "delivered"]
                assert all(set(event)=={"kind","occurred_at"} for event in timeline)
                db.execute("UPDATE cg.assignments SET revoked_at=now() WHERE id=%s", (assignment["id"],))
                command("deliver", delivery, 404, key=delivery_key)

        booking = db.execute("SELECT state FROM cg.bookings WHERE id=%s", (trip["booking_id"],)).fetchone()
        assert booking["state"] == "delivered"
        events = db.execute("SELECT kind,details,evidence_id FROM cg.trip_events WHERE assignment_id=%s ORDER BY occurred_at",
                            (assignment["id"],)).fetchall()
        assert len(events) == 3 and events[0]["evidence_id"] == evidence
        assert events[2]["details"] == {"recipient":"Test recipient","exceptions":["Packaging dent"]}
        audit = db.execute("SELECT count(*) AS n FROM cg.audit_events WHERE aggregate_id=%s", (str(trip["id"]),)).fetchone()
        outbox = db.execute("SELECT count(*) AS n FROM cg.outbox WHERE aggregate_key=%s", (str(trip["id"]),)).fetchone()
        assert audit["n"] == outbox["n"] == 3
        assert db.execute("SELECT count(*) AS n FROM cg.delivery_proofs").fetchone()["n"] == 0
        assert db.execute("SELECT count(*) AS n FROM cg.invoices").fetchone()["n"] == 0
    print("PASS: assigned-driver pickup, transit and delivery; denial, ordering, replay, audit and rollback")


if __name__ == "__main__":
    check()
