"""登录、刷新令牌、删除账户。"""
import re

from fastapi import APIRouter, HTTPException
from pydantic import Field

from app import auth, records
from app import schemas as s
from app.api.deps import CurrentUser, Db, OptionalUser, State
from app.db import models as m
from app.providers.identity import IdentityError

router = APIRouter()

_EMAIL = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")


class GuestRequest(s.ApiModel):
    # App 第一次启动时在本机生成的随机标识。
    device_id: str = Field(min_length=16, max_length=128)


class IdentityTokenRequest(s.ApiModel):
    identity_token: str = Field(min_length=20, max_length=8192)


class EmailStartRequest(s.ApiModel):
    email: str = Field(max_length=320)


class EmailVerifyRequest(s.ApiModel):
    email: str = Field(max_length=320)
    code: str = Field(min_length=4, max_length=12)


class RefreshRequest(s.ApiModel):
    refresh_token: str = Field(min_length=20, max_length=512)


class TokenResponse(s.ApiModel):
    access_token: str
    refresh_token: str
    # 访问令牌的有效期，秒。
    expires_in: int
    user_id: str
    plan: str
    is_guest: bool


def _response(pair: auth.TokenPair) -> TokenResponse:
    return TokenResponse(access_token=pair.access_token, refresh_token=pair.refresh_token,
                         expires_in=pair.expires_in, user_id=pair.user.id, plan=pair.user.plan,
                         is_guest=pair.user.plan == "guest")


def _email(value: str) -> str:
    email = value.strip().lower()
    if not _EMAIL.match(email):
        raise HTTPException(422, "邮箱格式不对")
    return email


def _finish_login(state: State, db: Db, provider: str, subject: str, email: str | None,
                  guest: m.User | None) -> TokenResponse:
    user = auth.sign_in(db, state.settings, provider, subject, email)
    if guest is not None and guest.plan == "guest" and guest.id != user.id:
        # 游客期间的数据都在手机里，登录后由 App 上传到账户；云端的游客数据不再需要。
        records.delete_user(db, guest.id)
    pair = auth.issue_tokens(db, state.settings, user)
    db.commit()
    return _response(pair)


@router.post("/auth/guest")
def guest(body: GuestRequest, state: State, db: Db) -> TokenResponse:
    if not state.settings.allow_guest:
        raise HTTPException(403, "没有开放游客模式")
    user = auth.sign_in(db, state.settings, "guest", body.device_id, None)
    pair = auth.issue_tokens(db, state.settings, user)
    db.commit()
    return _response(pair)


@router.post("/auth/apple")
def apple(body: IdentityTokenRequest, state: State, db: Db, guest_user: OptionalUser) -> TokenResponse:
    try:
        identity = state.apple.verify(body.identity_token)
    except IdentityError as error:
        raise HTTPException(401, f"Apple 登录没有通过：{error}") from error
    return _finish_login(state, db, "apple", identity.subject, identity.email, guest_user)


@router.post("/auth/google")
def google(body: IdentityTokenRequest, state: State, db: Db, guest_user: OptionalUser) -> TokenResponse:
    if state.settings.region == "cn":
        raise HTTPException(404, "这个区域没有 Google 登录")
    try:
        identity = state.google.verify(body.identity_token)
    except IdentityError as error:
        raise HTTPException(401, f"Google 登录没有通过：{error}") from error
    return _finish_login(state, db, "google", identity.subject, identity.email, guest_user)


@router.post("/auth/email/start", status_code=202)
def email_start(body: EmailStartRequest, state: State, db: Db) -> dict:
    if state.email is None:
        raise HTTPException(404, "这个服务没有开放邮箱登录")
    email = _email(body.email)
    code = auth.start_email_code(db, state.settings, email)
    db.commit()
    if code is not None:
        state.email.send_code(email, code, state.settings.email_code_minutes)
    # 一分钟内重复请求时不再发送，但回应相同。
    return {"sent": True, "expiresInMinutes": state.settings.email_code_minutes}


@router.post("/auth/email/verify")
def email_verify(body: EmailVerifyRequest, state: State, db: Db, guest_user: OptionalUser) -> TokenResponse:
    if state.email is None:
        raise HTTPException(404, "这个服务没有开放邮箱登录")
    email = _email(body.email)
    try:
        auth.verify_email_code(db, state.settings, email, body.code.strip())
    except auth.AuthError as error:
        raise HTTPException(error.status, str(error)) from error
    return _finish_login(state, db, "email", email, email, guest_user)


@router.post("/auth/refresh")
def refresh(body: RefreshRequest, state: State, db: Db) -> TokenResponse:
    try:
        pair = auth.rotate_refresh_token(db, state.settings, body.refresh_token)
    except auth.AuthError as error:
        raise HTTPException(error.status, str(error)) from error
    db.commit()
    return _response(pair)


@router.post("/auth/logout", status_code=204)
def logout(user: CurrentUser, db: Db) -> None:
    auth.revoke_all(db, user.id)
    db.commit()


@router.delete("/account", status_code=204)
def delete_account(user: CurrentUser, db: Db) -> None:
    """删除账户，同时清除云端的全部数据。"""
    records.delete_user(db, user.id)
    db.commit()
