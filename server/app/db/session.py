"""数据库连接。生产用 PostgreSQL，开发和测试用 SQLite。"""
from collections.abc import Iterator

from sqlalchemy import create_engine
from sqlalchemy.engine import Engine
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

from app.db.models import Base


def normalize_url(url: str) -> str:
    """托管数据库给出的连接串通常以 postgresql:// 或 postgres:// 开头，这里换成用 psycopg 驱动的写法。

    从密钥管理服务里读出来的值可能带着换行，一并去掉。
    """
    url = url.strip()
    for prefix in ("postgresql://", "postgres://"):
        if url.startswith(prefix):
            return "postgresql+psycopg://" + url[len(prefix):]
    return url


def make_engine(url: str) -> Engine:
    url = normalize_url(url)
    if url.startswith("sqlite"):
        kwargs: dict = {"connect_args": {"check_same_thread": False}}
        if ":memory:" in url or url in ("sqlite://", "sqlite:///"):
            # 内存库只有一个连接，所有会话共用。
            kwargs["poolclass"] = StaticPool
        return create_engine(url, **kwargs)
    return create_engine(url, pool_pre_ping=True)


class Database:
    def __init__(self, url: str):
        self.engine = make_engine(url)
        self.sessions = sessionmaker(self.engine, expire_on_commit=False)

    def create_all(self) -> None:
        """直接按模型建表，只给测试和评测用。正式启动走 migrate。"""
        Base.metadata.create_all(self.engine)

    def migrate(self) -> None:
        """把数据库结构升级到最新版本。"""
        from app.db import migrate

        migrate.upgrade(self.engine)

    def session(self) -> Iterator[Session]:
        with self.sessions() as db:
            yield db
