"""订阅：验证购买凭证、按订阅放开限额、恢复购买、游客订阅后登录、App Store 通知。"""
import pathlib
from datetime import datetime, timedelta, timezone

import pytest

from app.db import models as m
from app.providers.app_store import (ROOT_CERTIFICATES, AppStoreVerifier, PurchaseError, VerifiedNotification,
                                     VerifiedTransaction, to_transaction)

from .conftest import apple, bearer, guest

PRODUCT = "app.nuo.tests.pro.monthly"
LIMITS = {"guest": 1, "free": 1, "paid": 3}


def txn(original="2000000000000001", days=30, product=PRODUCT, revoked=False, token=None) -> VerifiedTransaction:
    return VerifiedTransaction(
        original_transaction_id=original, transaction_id=original + "-t", product_id=product,
        environment="Sandbox", expires_at=datetime.now(timezone.utc) + timedelta(days=days), revoked=revoked,
        app_account_token=token)


class FakePurchases:
    def __init__(self):
        self.signed: dict[str, VerifiedTransaction] = {}
        self.notifications: dict[str, VerifiedNotification] = {}

    def add(self, transaction: VerifiedTransaction, signed: str | None = None) -> str:
        signed = signed or f"signed-transaction-{len(self.signed):04d}"
        self.signed[signed] = transaction
        return signed

    def notify(self, kind: str, transaction: VerifiedTransaction | None) -> str:
        signed = f"signed-notification-{len(self.notifications):04d}"
        self.notifications[signed] = VerifiedNotification(type=kind, subtype=None, transaction=transaction)
        return signed

    def transaction(self, signed: str) -> VerifiedTransaction:
        if signed not in self.signed:
            raise PurchaseError("bad")
        return self.signed[signed]

    def notification(self, signed: str) -> VerifiedNotification:
        if signed not in self.notifications:
            raise PurchaseError("bad")
        return self.notifications[signed]


@pytest.fixture
def store():
    return FakePurchases()


def verify(client, headers, signed):
    return client.post("/subscriptions/verify", json={"signedTransaction": signed}, headers=headers)


def ask(client, headers):
    return client.post("/cook/ask", json={"recipeID": "tomato_egg_rice", "question": "怎么判断熟了？"},
                       headers=headers)


def test_free_accounts_get_one_ai_use_and_subscribers_get_more(make_client, store):
    client = make_client(purchases=store, daily_limits=LIMITS)
    headers = bearer(apple(client))
    config = client.get("/config", headers=headers).json()
    assert config["subscribed"] is False and config["dailyLimit"] == 1 and config["features"]["subscriptions"]
    assert ask(client, headers).status_code == 200
    assert ask(client, headers).json()["code"] == "quota_exceeded"

    response = verify(client, headers, store.add(txn()))
    assert response.status_code == 200, response.text
    body = response.json()
    assert body["plan"] == "paid" and body["productID"] == PRODUCT and body["dailyLimit"] == 3
    config = client.get("/config", headers=headers).json()
    assert config["subscribed"] is True and config["plan"] == "free" and config["paidUntil"]
    # 今天已经用掉的一次也算在内。
    assert ask(client, headers).status_code == 200
    assert ask(client, headers).status_code == 200
    assert ask(client, headers).status_code == 429


def test_bad_or_unknown_purchases_are_rejected(make_client, store):
    client = make_client(purchases=store)
    headers = bearer(apple(client))
    assert verify(client, headers, "forged-transaction-0000").status_code == 400
    assert verify(client, headers, store.add(txn(product="someone.else.product"))).status_code == 400
    assert verify(client, headers, store.add(txn(days=-1))).json()["plan"] == "free"
    assert client.get("/subscriptions", headers=headers).json()["plan"] == "free"


def test_without_a_verifier_subscriptions_are_closed(make_client):
    client = make_client(apple_audiences=[], iap_bundle_id="")
    headers = guest(client)
    assert client.get("/config", headers=headers).json()["features"]["subscriptions"] is False
    assert verify(client, headers, "signed-transaction-0000").status_code == 503


def test_restoring_moves_the_subscription_to_the_current_account(make_client, store):
    client = make_client(purchases=store)
    first = bearer(apple(client, "apple-user-a"))
    second = bearer(apple(client, "apple-user-b"))
    signed = store.add(txn())
    assert verify(client, first, signed).json()["plan"] == "paid"
    assert verify(client, second, signed).json()["plan"] == "paid"
    assert client.get("/subscriptions", headers=first).json()["plan"] == "free"


def test_a_guest_subscription_follows_the_guest_into_the_account(make_client, store):
    client = make_client(purchases=store)
    headers = guest(client)
    assert verify(client, headers, store.add(txn())).json()["plan"] == "paid"
    assert client.get("/config", headers=headers).json()["plan"] == "guest"
    account = bearer(apple(client, headers=headers))
    config = client.get("/config", headers=account).json()
    assert config["subscribed"] is True and config["plan"] == "free"


def test_notifications_renew_expire_and_refund(make_client, store):
    client = make_client(purchases=store)
    headers = bearer(apple(client))
    verify(client, headers, store.add(txn(days=1)))

    def notify(kind, transaction):
        response = client.post("/appstore/notifications", json={"signedPayload": store.notify(kind, transaction)})
        assert response.status_code == 200, response.text
        return client.get("/subscriptions", headers=headers).json()

    renewed = notify("DID_RENEW", txn(days=31))
    assert renewed["plan"] == "paid"
    # 迟到的旧通知不会把到期时间往回改。
    assert notify("DID_RENEW", txn(days=1))["paidUntil"] == renewed["paidUntil"]
    assert notify("REFUND", txn(days=31, revoked=True))["plan"] == "free"
    # 不认识的订阅、没有交易的通知都直接确认收到。
    notify("SUBSCRIBED", txn(original="9999"))
    notify("TEST", None)
    assert client.post("/appstore/notifications", json={"signedPayload": "forged-notification-0000"}).status_code == 400


def test_a_notification_for_a_new_subscription_uses_the_account_token(make_client, store):
    client = make_client(purchases=store)
    tokens = apple(client)
    headers = bearer(tokens)
    signed = store.notify("SUBSCRIBED", txn(token=tokens["userID"].upper()))
    assert client.post("/appstore/notifications", json={"signedPayload": signed}).status_code == 200
    assert client.get("/subscriptions", headers=headers).json()["plan"] == "paid"


def test_expired_subscriptions_fall_back_to_free(make_client, store):
    client = make_client(purchases=store)
    headers = bearer(apple(client))
    verify(client, headers, store.add(txn()))
    with client.nuo.database.sessions() as db:
        row = db.get(m.Subscription, "2000000000000001")
        row.expires_at = datetime.now(timezone.utc) - timedelta(minutes=1)
        user = db.get(m.User, row.user_id)
        user.paid_until = row.expires_at
        db.commit()
    assert client.get("/subscriptions", headers=headers).json()["plan"] == "free"


def test_deleting_the_account_removes_its_subscriptions(make_client, store):
    client = make_client(purchases=store)
    headers = bearer(apple(client))
    verify(client, headers, store.add(txn()))
    assert client.delete("/account", headers=headers).status_code == 204
    with client.nuo.database.sessions() as db:
        assert db.get(m.Subscription, "2000000000000001") is None


# ---------- 真实的验证库 ----------

def test_the_apple_root_certificate_is_bundled():
    files = sorted(pathlib.Path(ROOT_CERTIFICATES).glob("*.cer"))
    assert [f.name for f in files] == ["AppleRootCA-G3.cer"]
    from cryptography import x509
    certificate = x509.load_der_x509_certificate(files[0].read_bytes())
    assert "Apple Root CA - G3" in certificate.subject.rfc4514_string()


def test_the_real_verifier_rejects_forged_data():
    verifier = AppStoreVerifier("app.nuo.tests", None, online_checks=False)
    for forged in ("not-a-jws", "eyJhbGciOiJFUzI1NiJ9.eyJ4IjoxfQ.c2ln"):
        with pytest.raises(PurchaseError):
            verifier.transaction(forged)
        with pytest.raises(PurchaseError):
            verifier.notification(forged)


def test_decoded_transactions_are_converted():
    from appstoreserverlibrary.models.JWSTransactionDecodedPayload import JWSTransactionDecodedPayload

    payload = JWSTransactionDecodedPayload(originalTransactionId="42", transactionId="43", productId=PRODUCT,
                                           expiresDate=1_900_000_000_000, rawEnvironment="Sandbox",
                                           revocationDate=None)
    result = to_transaction(payload)
    assert (result.original_transaction_id, result.product_id, result.environment) == ("42", PRODUCT, "Sandbox")
    assert result.expires_at == datetime.fromtimestamp(1_900_000_000, tz=timezone.utc) and not result.revoked
    with pytest.raises(PurchaseError):
        to_transaction(JWSTransactionDecodedPayload(productId=PRODUCT))
