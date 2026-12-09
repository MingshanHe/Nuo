"""数据库结构的版本管理（Alembic）。

服务启动时自动升级到最新版本。最早的数据库是直接按模型建表的，没有版本记录：
这样的库先登记为 0001（当时的结构），再往上升级。

改了 app/db/models.py 之后，要在 migrations/versions 里加一个新版本：
    python -m app.db.migrate revision "说明"      # 按模型和当前数据库的差别生成草稿，生成后要人工检查
    python -m app.db.migrate upgrade              # 升级 NUO_DATABASE_URL 指向的库
tests/test_migrations.py 会检查升级后的结构和模型是否一致。
"""
import logging
import sys
from pathlib import Path

from alembic import command
from alembic.config import Config
from sqlalchemy import inspect, text
from sqlalchemy.engine import Connection, Engine

BASELINE = "0001"
# 多个实例同时启动时，只让一个去升级。
_LOCK_ID = 7_321_001

log = logging.getLogger("nuo.db")


def config(connection: Connection | None = None) -> Config:
    result = Config()
    result.set_main_option("script_location", str(Path(__file__).parent / "migrations"))
    if connection is not None:
        result.attributes["connection"] = connection
    return result


def upgrade(engine: Engine, revision: str = "head") -> None:
    with engine.begin() as connection:
        if connection.dialect.name == "postgresql":
            # 事务结束时自动释放。
            connection.execute(text("SELECT pg_advisory_xact_lock(:id)"), {"id": _LOCK_ID})
        tables = set(inspect(connection).get_table_names())
        settings = config(connection)
        if "alembic_version" not in tables and "users" in tables:
            log.warning("数据库没有版本记录，先登记为 %s 再升级。", BASELINE)
            command.stamp(settings, BASELINE)
        command.upgrade(settings, revision)


def current(engine: Engine) -> str | None:
    with engine.connect() as connection:
        if "alembic_version" not in inspect(connection).get_table_names():
            return None
        return connection.scalar(text("SELECT version_num FROM alembic_version"))


def main(argv: list[str]) -> None:
    from app.config import get_settings
    from app.db.session import make_engine

    if argv[:1] == ["upgrade"]:
        upgrade(make_engine(get_settings().database_url))
    elif argv[:1] == ["revision"] and len(argv) == 2:
        command.revision(config(), message=argv[1], autogenerate=True)
    else:
        raise SystemExit('用法：python -m app.db.migrate upgrade | revision "说明"')


if __name__ == "__main__":
    main(sys.argv[1:])
