"""账户服务：验证身份后签发自己的访问令牌和刷新令牌。"""
import hashlib
import hmac
import secrets
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone

import jwt
from sqlalchemy import select, update
from sqlalchemy.orm import Session

from app.config import Settings
from app.db import models as m


class AuthError(Exception):
    def __init__(self, message: str, status: int = 401):
        super().__init__(message)
        self.status = status


@dataclass
class TokenPair:
    access_token: str
    refresh_token: str
    expires_in: int
    user: m.User


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _hash(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def code_hash(settings: Settings, email: str, code: str) -> str:
    return hmac.new(settings.resolved_jwt_secret().encode(), f"{email}:{code}".encode(), hashlib.sha256).hexdigest()


def issue_tokens(db: Session, settings: Settings, user: m.User) -> TokenPair:
    lifetime = settings.access_token_minutes * 60
    now = _now()
    access = jwt.encode(
        {"sub": user.id, "typ": "access", "iat": int(now.timestamp()), "exp": int(now.timestamp()) + lifetime},
        settings.resolved_jwt_secret(), algorithm="HS256",
    )
    refresh = secrets.token_urlsafe(48)
    db.add(m.RefreshToken(user_id=user.id, token_hash=_hash(refresh),
                          expires_at=now + timedelta(days=settings.refresh_token_days)))
    return TokenPair(access, refresh, lifetime, user)


def user_from_access_token(db: Session, settings: Settings, token: str) -> m.User:
    try:
        claims = jwt.decode(token, settings.resolved_jwt_secret(), algorithms=["HS256"],
                            options={"require": ["exp", "sub"]})
    except jwt.PyJWTError as error:
        raise AuthError("访问令牌无效或已过期") from error
    if claims.get("typ") != "access":
        raise AuthError("访问令牌无效")
    user = db.get(m.User, claims["sub"])
    if user is None:
        raise AuthError("账户不存在")
    return user


def rotate_refresh_token(db: Session, settings: Settings, refresh_token: str) -> TokenPair:
    """刷新令牌一次一换。用过的令牌再次出现，说明可能泄露了，把这个用户的全部令牌作废。"""
    row = db.scalars(select(m.RefreshToken).where(m.RefreshToken.token_hash == _hash(refresh_token))).first()
    if row is None:
        raise AuthError("刷新令牌无效")
    if row.revoked_at is not None:
        db.execute(update(m.RefreshToken).where(m.RefreshToken.user_id == row.user_id,
                                                m.RefreshToken.revoked_at.is_(None)).values(revoked_at=_now()))
        db.commit()
        raise AuthError("刷新令牌已经用过，请重新登录")
    if row.expires_at <= _now():
        raise AuthError("刷新令牌已过期，请重新登录")
    user = db.get(m.User, row.user_id)
    if user is None:
        raise AuthError("账户不存在")
    row.revoked_at = _now()
    return issue_tokens(db, settings, user)


def revoke_all(db: Session, user_id: str) -> None:
    db.execute(update(m.RefreshToken).where(m.RefreshToken.user_id == user_id,
                                            m.RefreshToken.revoked_at.is_(None)).values(revoked_at=_now()))


def has_identity(db: Session, provider: str, subject: str) -> bool:
    return db.scalars(select(m.Identity.id).where(m.Identity.provider == provider,
                                                  m.Identity.subject == subject)).first() is not None


def sign_in(db: Session, settings: Settings, provider: str, subject: str, email: str | None) -> m.User:
    """按登录身份找到用户；第一次登录时建账户。同一个已验证邮箱的不同登录方式归到同一个账户。"""
    identity = db.scalars(select(m.Identity).where(m.Identity.provider == provider,
                                                   m.Identity.subject == subject)).first()
    if identity is not None:
        if email and identity.email != email:
            identity.email = email
        return db.get(m.User, identity.user_id)

    user = None
    if email and provider != "guest":
        linked = db.scalars(select(m.Identity).where(m.Identity.email == email,
                                                     m.Identity.provider != "guest")).first()
        if linked is not None:
            user = db.get(m.User, linked.user_id)
    if user is None:
        user = m.User(region=settings.region, plan="guest" if provider == "guest" else "free")
        db.add(user)
        db.flush()
    db.add(m.Identity(user_id=user.id, provider=provider, subject=subject, email=email))
    return user


def start_email_code(db: Session, settings: Settings, email: str) -> str | None:
    """生成验证码并存下哈希。一分钟内重复请求时不再生成，返回 None。"""
    now = _now()
    row = db.get(m.EmailCode, email)
    if row is not None and (now - row.created_at) < timedelta(seconds=60):
        return None
    code = f"{secrets.randbelow(1_000_000):06d}"
    if row is None:
        row = m.EmailCode(email=email, code_hash="", expires_at=now)
        db.add(row)
    row.code_hash = code_hash(settings, email, code)
    row.created_at = now
    row.expires_at = now + timedelta(minutes=settings.email_code_minutes)
    row.attempts = 0
    return code


def verify_email_code(db: Session, settings: Settings, email: str, code: str) -> None:
    row = db.get(m.EmailCode, email)
    if row is None or row.expires_at <= _now():
        raise AuthError("验证码已过期，请重新获取")
    if row.attempts >= 5:
        raise AuthError("尝试次数太多，请重新获取验证码", status=429)
    if not hmac.compare_digest(row.code_hash, code_hash(settings, email, code)):
        row.attempts += 1
        db.commit()
        raise AuthError("验证码不对")
    db.delete(row)
