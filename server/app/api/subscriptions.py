"""订阅：App 买完或恢复购买后发来凭证；App Store 在续期、到期、退款时发来通知。

付费与否只看 users.paid_until，它由这个账户名下有效订阅的最晚到期时间算出来。
"""
import logging
from datetime import datetime

from fastapi import APIRouter, HTTPException
from pydantic import Field
from sqlalchemy import select
from sqlalchemy.orm import Session

from app import schemas as s
from app.api.deps import CurrentUser, Db, State
from app.db import models as m
from app.providers.app_store import PurchaseError, PurchaseRetry, VerifiedTransaction

router = APIRouter()
log = logging.getLogger("nuo.subscriptions")


class VerifyBody(s.ApiModel):
    # StoreKit 2 的 Transaction.jwsRepresentation
    signed_transaction: str = Field(min_length=20, max_length=20000)


class SubscriptionStatus(s.ApiModel):
    plan: str
    paid_until: s.Timestamp | None = None
    product_id: str | None = None
    daily_limit: int


class NotificationBody(s.ApiModel):
    signed_payload: str = Field(alias="signedPayload", min_length=20, max_length=100000)


def refresh_paid_until(db: Session, user_id: str) -> None:
    """按名下的订阅重新算账户的到期时间。"""
    user = db.get(m.User, user_id)
    if user is None:
        return
    rows = db.scalars(select(m.Subscription).where(m.Subscription.user_id == user_id,
                                                   m.Subscription.revoked.is_(False))).all()
    dates = [row.expires_at for row in rows if row.expires_at is not None]
    user.paid_until = max(dates) if dates else None


def apply(db: Session, transaction: VerifiedTransaction, user_id: str | None) -> m.Subscription | None:
    """记下一笔订阅交易。user_id 为空时只更新已知的订阅（通知里的交易）。"""
    row = db.get(m.Subscription, transaction.original_transaction_id)
    previous_owner = row.user_id if row is not None else None
    if row is None:
        if user_id is None:
            return None
        row = m.Subscription(original_transaction_id=transaction.original_transaction_id, user_id=user_id,
                             product_id=transaction.product_id, environment=transaction.environment,
                             expires_at=transaction.expires_at, revoked=transaction.revoked)
        db.add(row)
    else:
        if user_id is not None:
            # 恢复购买：同一个 Apple ID 的订阅转到现在登录的账户。
            row.user_id = user_id
        newer = (transaction.expires_at is not None
                 and (row.expires_at is None or transaction.expires_at >= row.expires_at))
        # 通知可能乱序到达：只接受更晚的到期时间；退款撤销总是生效。
        if newer or transaction.revoked:
            row.product_id = transaction.product_id
            row.expires_at = transaction.expires_at
            row.revoked = transaction.revoked
            row.environment = transaction.environment
    row.updated_at = m.utcnow()
    db.flush()
    for owner in {row.user_id, previous_owner} - {None}:
        refresh_paid_until(db, owner)
    return row


def transfer(db: Session, from_user_id: str, to_user_id: str) -> None:
    """游客登录后并入账户：游客期间买的订阅跟着走。"""
    rows = db.scalars(select(m.Subscription).where(m.Subscription.user_id == from_user_id)).all()
    if not rows:
        return
    for row in rows:
        row.user_id = to_user_id
    db.flush()
    refresh_paid_until(db, from_user_id)
    refresh_paid_until(db, to_user_id)


def status(state, db: Session, user: m.User) -> SubscriptionStatus:
    tier = user.tier
    product = None
    if tier == "paid":
        product = db.scalar(select(m.Subscription.product_id).where(
            m.Subscription.user_id == user.id, m.Subscription.revoked.is_(False))
            .order_by(m.Subscription.expires_at.desc()).limit(1))
    paid_until: datetime | None = user.paid_until if tier == "paid" else None
    return SubscriptionStatus(plan=tier, paid_until=paid_until, product_id=product,
                              daily_limit=state.settings.daily_limits.get(tier, 0))


@router.post("/subscriptions/verify")
def verify(body: VerifyBody, state: State, db: Db, user: CurrentUser) -> SubscriptionStatus:
    if state.purchases is None:
        raise HTTPException(503, "现在还不能订阅")
    try:
        transaction = state.purchases.transaction(body.signed_transaction)
    except PurchaseRetry as error:
        raise HTTPException(503, "暂时没法确认购买，请稍后再试") from error
    except PurchaseError as error:
        raise HTTPException(400, "购买凭证没有通过验证") from error
    if transaction.product_id not in state.settings.iap_products:
        raise HTTPException(400, "不认识这个商品")
    apply(db, transaction, user.id)
    db.commit()
    db.refresh(user)
    log.info("订阅已确认：%s 到期 %s", transaction.product_id, transaction.expires_at)
    return status(state, db, user)


@router.get("/subscriptions")
def current(state: State, db: Db, user: CurrentUser) -> SubscriptionStatus:
    return status(state, db, user)


@router.post("/appstore/notifications", status_code=200)
def notification(body: NotificationBody, state: State, db: Db) -> dict:
    """App Store 服务器通知（第 2 版）。地址要在 App Store Connect 的 App 信息里填写。"""
    if state.purchases is None:
        raise HTTPException(404, "Not Found")
    try:
        event = state.purchases.notification(body.signed_payload)
    except PurchaseRetry as error:
        # 返回出错，App Store 会稍后重发。
        raise HTTPException(503, "稍后再试") from error
    except PurchaseError as error:
        raise HTTPException(400, "通知没有通过验证") from error
    transaction = event.transaction
    if transaction is not None and transaction.product_id in state.settings.iap_products:
        owner = None
        # 还不认识的订阅：如果购买时带了账户编号，并且账户存在，就记到这个账户下。
        if db.get(m.Subscription, transaction.original_transaction_id) is None and transaction.app_account_token:
            user = db.get(m.User, transaction.app_account_token.lower())
            owner = user.id if user is not None else None
        apply(db, transaction, owner)
        db.commit()
    log.info("App Store 通知：%s %s", event.type, event.subtype or "")
    return {"ok": True}
