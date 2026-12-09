"""接口共用的依赖：应用状态、数据库会话、当前用户、后台权限。"""
import hmac
from collections.abc import Iterator
from dataclasses import dataclass, field
from typing import Annotated

from fastapi import Depends, Header, HTTPException, Query, Request
from sqlalchemy.orm import Session

from app import auth
from app.activity import ActivityTracker
from app.config import Settings
from app.db import models as m
from app.db.session import Database
from app.gateway.gateway import Gateway
from app.providers.apple_tokens import AppleTokenClient
from app.providers.email import EmailSender
from app.providers.app_store import PurchaseVerifier
from app.providers.google_places import PlacesClient
from app.providers.identity import IdentityVerifier
from app.rules.catalog import Catalog


@dataclass
class AppState:
    settings: Settings
    database: Database
    gateway: Gateway
    catalog: Catalog
    apple: IdentityVerifier
    google: IdentityVerifier
    # 为空表示没有发信服务，邮箱登录不开放。
    email: EmailSender | None
    # 为空表示没有配置通过 Apple 登录的密钥，不换取也不撤销 Apple 的授权。
    apple_tokens: AppleTokenClient | None = None
    # 为空表示没有配置 Google 地图的密钥，只能用苹果地图找店。
    places: PlacesClient | None = None
    # 为空表示不开放订阅（没有配置包名）。
    purchases: PurchaseVerifier | None = None
    activity: ActivityTracker = field(default_factory=ActivityTracker)


def get_state(request: Request) -> AppState:
    return request.app.state.nuo


State = Annotated[AppState, Depends(get_state)]


def get_db(state: State) -> Iterator[Session]:
    with state.database.sessions() as db:
        yield db


Db = Annotated[Session, Depends(get_db)]


def _bearer(authorization: str | None) -> str | None:
    if not authorization:
        return None
    scheme, _, token = authorization.partition(" ")
    return token.strip() if scheme.lower() == "bearer" and token.strip() else None


def optional_user(state: State, db: Db, authorization: Annotated[str | None, Header()] = None) -> m.User | None:
    token = _bearer(authorization)
    if token is None:
        return None
    try:
        user = auth.user_from_access_token(db, state.settings, token)
    except auth.AuthError:
        return None
    state.activity.touch(db, user.id)
    return user


def current_user(state: State, db: Db, authorization: Annotated[str | None, Header()] = None) -> m.User:
    token = _bearer(authorization)
    if token is None:
        raise HTTPException(401, "需要登录", headers={"WWW-Authenticate": "Bearer"})
    try:
        user = auth.user_from_access_token(db, state.settings, token)
    except auth.AuthError as error:
        raise HTTPException(401, str(error), headers={"WWW-Authenticate": "Bearer"}) from error
    # 留存统计：记下这个账户今天用过。
    state.activity.touch(db, user.id)
    return user


CurrentUser = Annotated[m.User, Depends(current_user)]
OptionalUser = Annotated[m.User | None, Depends(optional_user)]


def require_admin(state: State, x_admin_token: Annotated[str | None, Header()] = None) -> None:
    expected = state.settings.admin_token
    if not expected:
        # 没有配置后台令牌时，后台接口不存在。
        raise HTTPException(404, "Not Found")
    if not x_admin_token or not hmac.compare_digest(x_admin_token.encode(), expected.encode()):
        raise HTTPException(403, "后台令牌不对")


# 用户所在时区相对 UTC 的分钟数（东八区是 480）。“今天”按用户的本地日期算。
TzOffset = Annotated[int, Query(alias="tzOffsetMinutes", ge=-720, le=840)]
