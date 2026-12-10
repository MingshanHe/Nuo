"""数据库结构的版本：升级到最新后要和模型完全一致；没有版本记录的旧库要能接上。"""
from alembic import command
from sqlalchemy import inspect, text

from app.db import migrate
from app.db.models import Base
from app.db.session import make_engine


def describe(engine) -> dict:
    """把库的结构整理成可以比较的样子：列、主键、索引、唯一约束、外键。"""
    inspector = inspect(engine)
    result = {}
    for table in inspector.get_table_names():
        if table == "alembic_version":
            continue
        result[table] = {
            "columns": {c["name"]: (str(c["type"]), bool(c["nullable"])) for c in inspector.get_columns(table)},
            "primary_key": tuple(inspector.get_pk_constraint(table)["constrained_columns"]),
            "indexes": sorted((i["name"], tuple(i["column_names"]), bool(i["unique"]))
                              for i in inspector.get_indexes(table)),
            "unique": sorted(tuple(u["column_names"]) for u in inspector.get_unique_constraints(table)),
            "foreign_keys": sorted((tuple(f["constrained_columns"]), f["referred_table"],
                                    tuple(f["referred_columns"]), f.get("options", {}).get("ondelete"))
                                   for f in inspector.get_foreign_keys(table)),
        }
    return result


def from_models(tmp_path) -> dict:
    engine = make_engine(f"sqlite:///{tmp_path}/models.db")
    Base.metadata.create_all(engine)
    return describe(engine)


def test_upgraded_schema_matches_the_models(tmp_path):
    engine = make_engine(f"sqlite:///{tmp_path}/migrated.db")
    migrate.upgrade(engine)
    assert describe(engine) == from_models(tmp_path)
    assert migrate.current(engine) == "0005"


def test_baseline_matches_the_schema_before_versioning(tmp_path):
    """0001 必须和接入版本管理之前按模型建出来的库一样，线上的库才能直接登记为 0001。"""
    engine = make_engine(f"sqlite:///{tmp_path}/baseline.db")
    with engine.begin() as connection:
        command.upgrade(migrate.config(connection), "0001")
    expected = from_models(tmp_path)
    # 去掉 0002 加的东西。
    del expected["activity_days"], expected["rate_buckets"]
    # 以及 0003 的。
    del expected["place_ratings"], expected["place_reports"]
    # 以及 0004 的。
    del expected["subscriptions"], expected["users"]["columns"]["paid_until"]
    del expected["identities"]["columns"]["apple_refresh_token"]
    # 以及 0005 的。
    del expected["app_feedback"]
    assert describe(engine) == expected


def test_a_database_without_versions_is_stamped_and_upgraded(tmp_path):
    engine = make_engine(f"sqlite:///{tmp_path}/legacy.db")
    with engine.begin() as connection:
        command.upgrade(migrate.config(connection), "0001")
        connection.execute(text("DROP TABLE alembic_version"))
        connection.execute(text(
            'INSERT INTO model_routes (task, plan, "primary", fallback, params, enabled, updated_at) VALUES '
            "('weekly_review', 'free', 'anthropic:claude-haiku-5-5', NULL, '{}', 0, '2026-12-01 00:00:00'), "
            "('weekly_review', 'guest', 'anthropic:claude-haiku-5-5', NULL, '{}', 0, '2026-12-01 00:00:00')"))
    assert migrate.current(engine) is None

    migrate.upgrade(engine)
    assert migrate.current(engine) == "0005"
    assert describe(engine) == from_models(tmp_path)
    with engine.connect() as connection:
        enabled = dict(connection.execute(text(
            "SELECT plan, enabled FROM model_routes WHERE task = 'weekly_review'")).all())
    # 每周回顾对登录用户开放，游客不变。
    assert enabled == {"free": 1, "guest": 0}

    # 再启动一次什么都不变。
    migrate.upgrade(engine)
    assert migrate.current(engine) == "0005"


def test_downgrade_to_the_baseline_works(tmp_path):
    engine = make_engine(f"sqlite:///{tmp_path}/down.db")
    migrate.upgrade(engine)
    with engine.begin() as connection:
        command.downgrade(migrate.config(connection), "0001")
    assert "activity_days" not in inspect(engine).get_table_names()
    assert migrate.current(engine) == "0001"
