"""留存统计用的活跃记录，以及按小时、按天计数的限流。"""
import hashlib
import hmac
import threading
from datetime import datetime, timedelta, timezone

from sqlalchemy import delete
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.config import Settings
from app.db import models as m


def utc_day(now: datetime | None = None) -> str:
    return (now or datetime.now(timezone.utc)).strftime("%Y-%m-%d")


def _hour(now: datetime) -> str:
    return now.strftime("%Y-%m-%dT%H")


class ActivityTracker:
    """记下“这个账户今天用过 App”。同一个账户一天只写一次；本实例写过的不再查数据库。"""

    def __init__(self):
        self._lock = threading.Lock()
        self._day: str | None = None
        self._seen: set[str] = set()

    def touch(self, db: Session, user_id: str) -> None:
        day = utc_day()
        with self._lock:
            if self._day != day:
                self._day, self._seen = day, set()
            if user_id in self._seen:
                return
        if db.get(m.ActivityDay, (user_id, day)) is None:
            db.add(m.ActivityDay(user_id=user_id, day=day))
            try:
                db.commit()
            except IntegrityError:
                # 另一个请求刚写过。
                db.rollback()
        with self._lock:
            if self._day == day:
                self._seen.add(user_id)


def address_key(settings: Settings, kind: str, address: str) -> str:
    """限流用的键。网络地址只存带密钥的哈希。"""
    digest = hmac.new(settings.resolved_jwt_secret().encode(), address.encode(), hashlib.sha256).hexdigest()
    return f"{kind}:{digest[:32]}"


def _day_period(now: datetime) -> str:
    # 以 D 开头，和按小时的时间段（以年份开头）分开，清理时互不影响。
    return "D" + utc_day(now)


def allow(db: Session, bucket: str, limit: int, now: datetime | None = None, daily: bool = False) -> bool:
    """这一小时（daily 为真时是这一天，UTC）内这个键再计一次数。已经到上限时返回 False，不计数。
    调用方负责提交。"""
    now = now or datetime.now(timezone.utc)
    period = _day_period(now) if daily else _hour(now)
    row = db.get(m.RateBucket, (bucket, period))
    if row is None:
        # 每个键每个时间段第一次出现时，顺便清掉过期的计数。
        if daily:
            stale = (m.RateBucket.period.like("D%")) & (m.RateBucket.period < _day_period(now - timedelta(days=2)))
        else:
            stale = (~m.RateBucket.period.like("D%")) & (m.RateBucket.period < _hour(now - timedelta(hours=2)))
        db.execute(delete(m.RateBucket).where(stale))
        row = m.RateBucket(bucket=bucket, period=period, hits=0)
        db.add(row)
        try:
            db.flush()
        except IntegrityError:
            db.rollback()
            row = db.get(m.RateBucket, (bucket, period))
            if row is None:
                return True
    if row.hits >= limit:
        return False
    row.hits += 1
    return True


def remaining(db: Session, bucket: str, limit: int, now: datetime | None = None, daily: bool = False) -> int:
    now = now or datetime.now(timezone.utc)
    row = db.get(m.RateBucket, (bucket, _day_period(now) if daily else _hour(now)))
    return max(limit - (row.hits if row else 0), 0)
