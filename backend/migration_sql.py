"""Execute reviewed SQL without nesting its standalone transaction."""
import re
from pathlib import Path

from alembic import op


def apply_sql(name: str):
    sql = (Path(__file__).parent / "migrations" / name).read_text(encoding="utf-8-sig")
    body = re.fullmatch(r"(?:\s*--[^\n]*\n)*\s*BEGIN;\s*(.*)\s*COMMIT;\s*", sql, re.S | re.I)
    if not body:
        raise ValueError("Expected one standalone transaction")
    op.get_bind().connection.driver_connection.execute(body.group(1), prepare=False)
