"""Run with the local Compose database. All rows are rolled back together."""
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
import os
from unittest.mock import patch
from uuid import uuid4

from fastapi.testclient import TestClient
from psycopg.rows import dict_row
import psycopg

from app.main import app
from local import configuration, customer


def check():
    admin, runtime, _ = configuration()
    with psycopg.connect(admin, row_factory=dict_row) as conn, conn.transaction(force_rollback=True):
        @contextmanager
        def shared(dsn, **kwargs):
            assert dsn in (admin, runtime)
            with conn.transaction():
                conn.row_factory = dict_row if dsn == runtime else psycopg.rows.tuple_row
                yield conn
                conn.execute("RESET ROLE")

        with patch("psycopg.connect", shared), patch.dict(os.environ, CG_DATABASE_URL=runtime):
            headers = [{"Authorization": "Bearer " + customer(admin)} for _ in range(2)]
            category = str(uuid4())
            conn.execute("INSERT INTO cg.vehicle_categories VALUES (%s,%s,'test')", (category, category))
            with TestClient(app) as client:
                def request(path, code, body=None, actor=0, key=None):
                    h = dict(headers[actor])
                    if body is None:
                        response = client.get("/v1/" + path, headers=h)
                    else:
                        h["Idempotency-Key"] = key or str(uuid4())
                        response = client.post("/v1/" + path, headers=h, json=body)
                    assert response.status_code == code, (path, response.status_code, response.text)
                    return response.json()

                assert request("me", 200)["roles"] == ["customer"]
                assert request("vehicle-categories", 200)["items"]
                key = str(uuid4())
                result = request("enquiries", 201, {}, key=key)
                assert request("enquiries", 201, {}, key=key) == result
                request("enquiries", 409, {"requirements": "different"}, key=key)
                path = "enquiries/" + result["id"]
                request(path, 404, actor=1)
                assert request("enquiries", 200, actor=1)["items"] == []
                stop = dict(contact_name="Synthetic", phone="0000000000", address_line="Test only")
                now = datetime.now(timezone.utc)
                data = dict(expected_revision=result["revision"], pickup=stop, delivery=stop,
                            pickup_at=(now + timedelta(days=2)).isoformat(),
                            delivery_at=(now + timedelta(days=3)).isoformat(), category_id=category,
                            cargo_items=[dict(goods="test", packages=1, weight_g=500,
                                              length_mm=20, width_mm=10, height_mm=30)])
                saved = request(path+"/save", 200, data)
                request(path+"/save", 409, data)
                assert request(path, 200)["cargo_items"] == data["cargo_items"]
                submitted = request(path+"/submit", 200, dict(expected_revision=saved["revision"], consent="accepted"))
                assert submitted["state"] == "submitted"
                assert request(path, 200)["state"] == "submitted"
    print("PASS: two customers, authentication, scoped reads, replay, conflict, save and submit. Rolled back.")


if __name__ == "__main__":
    check()
