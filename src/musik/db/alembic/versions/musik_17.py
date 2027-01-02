"""Persist profile radio controls and explicit playback choices."""
from alembic import op

from musik.db.migrations import RADIO_COLUMNS, RADIO_INDEXES, migrate_connection

revision = "musik_17"
down_revision = "musik_16"
branch_labels = None
depends_on = None


def upgrade() -> None:
    connection = op.get_bind()
    if connection.dialect.name == "sqlite":
        migrate_connection(connection.connection.driver_connection)
        return
    for table, definition in RADIO_COLUMNS:
        connection.exec_driver_sql(f"ALTER TABLE {table} ADD COLUMN IF NOT EXISTS {definition}")
    for sql in RADIO_INDEXES:
        connection.exec_driver_sql(sql)


def downgrade() -> None:
    raise RuntimeError("musik data migrations are forward-only; restore a verified backup to roll back")
