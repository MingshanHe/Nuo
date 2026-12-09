"""Alembic 的运行环境。由 app.db.migrate 调用，也可以用 python -m app.db.migrate 手动运行。"""
from alembic import context

from app.db.models import Base

config = context.config


def run(connection) -> None:
    context.configure(
        connection=connection,
        target_metadata=Base.metadata,
        # SQLite 改表要整表重建，交给 Alembic 的批量模式。
        render_as_batch=connection.dialect.name == "sqlite",
        compare_type=True,
    )
    with context.begin_transaction():
        context.run_migrations()


if context.is_offline_mode():
    raise SystemExit("只支持连着数据库运行")

shared = config.attributes.get("connection")
if shared is not None:
    run(shared)
else:
    from app.config import get_settings
    from app.db.session import make_engine

    with make_engine(get_settings().database_url).begin() as connection:
        run(connection)
