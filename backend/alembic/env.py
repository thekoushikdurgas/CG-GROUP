"""Local, online-only migrations. The application never receives this connection."""
import os
from alembic import context
from sqlalchemy import create_engine
from sqlalchemy.engine import make_url
from sqlalchemy.pool import NullPool

url = make_url(os.environ["CG_MIGRATION_URL"])
if url.host != "127.0.0.1" or url.query or url.drivername != "postgresql+psycopg":
    raise RuntimeError("Expected a dedicated loopback PostgreSQL URL")
engine = create_engine(url, poolclass=NullPool)
with engine.connect() as connection:
    context.configure(connection=connection, transaction_per_migration=True)
    with context.begin_transaction():
        context.run_migrations()
