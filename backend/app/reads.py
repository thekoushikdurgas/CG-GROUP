"""Fixed projections only. All reads run as cg_runtime under row policies."""
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Query

from .auth import session

router = APIRouter()
Database = Depends(session, scope="function")

# Only these static identifiers and explicit fields reach SQL.
RESOURCES = {
    "vehicle-categories": "id,name,body_type",
    "enquiries": "id,state,revision,reference,pickup_at,delivery_at",
    "quotation-versions": "id,state,revision,enquiry_id,version,total_paise,expires_at",
    "bookings": "id,state,revision,enquiry_id,confirmed_at",
    "trips": "id,state,revision,booking_id",
    "invoices": "id,number,booking_id,total_paise,issued_at",
    "payments": "id,state,revision,intended_invoice_id,amount_paise,method",
    "notifications": "id,kind,body,read_at",
}
DETAIL = {
    "enquiries": "pickup,delivery,category_id,requirements",
    "bookings": "cancellation_requested_at,cancellation_reason",
    "payments": "verified_at",
    "trips": None, "invoices": None, "quotation-versions": None,
}


@router.get("/me")
def me(db=Database):
    profile = db.execute("""
        SELECT user_id AS id,display_name,
          ARRAY(SELECT r FROM unnest(ARRAY['customer','owner','driver','staff']) r
                WHERE cg.has_role(r)) AS roles
        FROM cg.profiles WHERE user_id=cg.actor()
    """).fetchone()
    if not profile:
        raise HTTPException(404, "Missing profile")
    return profile


def register(resource, fields):
    table = resource.replace("-", "_")
    condition = "recipient_id=cg.actor() AND " if resource == "notifications" else ""
    base = f"SELECT {fields} FROM cg.{table} WHERE {condition}"

    @router.get("/" + resource, name="list_" + table)
    def collection(cursor: UUID | None = None, limit: int = Query(25, ge=1, le=100), db=Database):
        query = base + "(%s::uuid IS NULL OR id>%s) ORDER BY id LIMIT %s"
        rows = db.execute(query, (cursor, cursor, limit + 1)).fetchall()
        return {"items": rows[:limit], "next_cursor": rows[limit - 1]["id"] if len(rows) > limit else None}

    if resource not in DETAIL:
        return
    projection = ",".join(filter(None, (fields, DETAIL[resource])))

    @router.get("/" + resource + "/{id}", name="detail_" + table)
    def detail(id: UUID, db=Database):
        row = db.execute(f"SELECT {projection} FROM cg.{table} WHERE id=%s", (id,)).fetchone()
        if not row:
            raise HTTPException(404, "Record unavailable")
        if resource == "enquiries":
            row["cargo_items"] = db.execute("""
                SELECT jsonb_strip_nulls(jsonb_build_object('goods',goods,'packages',packages,
                'weight_g',weight_g,'handling',handling)||dimensions_mm) AS cargo
                FROM cg.cargo_items WHERE enquiry_id=%s ORDER BY id
            """, (id,)).fetchall()
            row["cargo_items"] = [item["cargo"] for item in row["cargo_items"]]
        elif resource == "quotation-versions":
            row["items"] = db.execute("""
                SELECT description,amount_paise FROM cg.quotation_items
                WHERE quotation_id=%s ORDER BY id
            """, (id,)).fetchall()
        elif resource == "invoices":
            row["items"] = db.execute("""
                SELECT description,amount_paise FROM cg.invoice_items
                WHERE invoice_id=%s ORDER BY id
            """, (id,)).fetchall()
            row.update(db.execute("""
                SELECT total_paise + coalesce((SELECT sum(delta_paise) FROM cg.adjustments
                   WHERE invoice_id=i.id),0)::bigint - coalesce((SELECT sum(amount_paise) FROM cg.allocations
                   WHERE invoice_id=i.id),0)::bigint AS outstanding_paise FROM cg.invoices i WHERE id=%s
            """, (id,)).fetchone())
        elif resource == "trips":
            row["milestones"] = db.execute(
                "SELECT * FROM cg.trip_milestones(%s)", (id,)
            ).fetchall()
            if db.execute("SELECT cg.has_role('driver') AS allowed").fetchone()["allowed"]:
                assignment = db.execute("""
                    SELECT id FROM cg.assignments
                    WHERE trip_id=%s AND driver_id=cg.actor() AND revoked_at IS NULL
                """, (id,)).fetchone()
                if assignment:
                    row["assignment_id"] = assignment["id"]
        return {k: v for k, v in row.items() if v is not None or k in fields.split(",")}


for resource, fields in RESOURCES.items():
    register(resource, fields)
