"""Add the shared list of tracks marked as censored."""
from alembic import op

from musik.db.migrations import CENSORED_TRACKS_DDL, migrate_connection


revision = "musik_15"
down_revision = "musik_14"
branch_labels = None
depends_on = None


def upgrade() -> None:
    connection = op.get_bind()
    if connection.dialect.name == "sqlite":
        migrate_connection(connection.connection.driver_connection)
    else:
        connection.exec_driver_sql(CENSORED_TRACKS_DDL)


def downgrade() -> None:
    raise RuntimeError("musik data migrations are forward-only; restore a verified backup to roll back")
