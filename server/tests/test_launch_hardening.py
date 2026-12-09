"""上架前的加固：游客防刷、每日费用上限、留存统计、最低版本、撤销 Apple 授权。"""
from datetime import datetime, timedelta, timezone

from app.db import models as m
from app.gateway.gateway import default_routes

from .conftest import ADMIN, apple, bearer, guest


def new_guest(client, device: str):
    return client.post("/auth/guest", json={"deviceID": device})


# ---------- 游客防刷 ----------

def test_one_network_can_only_create_a_few_guest_accounts_an_hour(make_client):
    client = make_client(guest_signups_per_ip_hour=2)
    assert new_guest(client, "device-0000-0000-0001").status_code == 200
    assert new_guest(client, "device-0000-0000-0002").status_code == 200
    blocked = new_guest(client, "device-0000-0000-0003")
    assert blocked.status_code == 429
    # 已经有账号的设备照常登录，不受影响。
    assert new_guest(client, "device-0000-0000-0001").status_code == 200
    # 存的是哈希，不是网络地址本身。
    with client.nuo.database.sessions() as db:
        buckets = db.query(m.RateBucket).all()
    assert len(buckets) == 1 and "testclient" not in buckets[0].bucket and buckets[0].hits == 2


def test_the_guest_limit_can_be_turned_off(make_client):
    client = make_client(guest_signups_per_ip_hour=0)
    for n in range(5):
        assert new_guest(client, f"device-0000-0000-000{n}").status_code == 200


# ---------- 每日费用上限 ----------

def test_the_daily_budget_switches_everyone_to_rules(make_client):
    # 给演示模型登记一个很高的价格，一次调用就用完预算。
    client = make_client(daily_budget_usd=0.01, model_prices={"mock:default": [1000.0, 1000.0]})
    headers = bearer(apple(client, "apple-user-budget"))
    first = client.post("/decide", json={"tzOffsetMinutes": 480}, headers={**headers, "Accept": "application/json"})
    assert first.status_code == 200 and first.json()["aiGenerated"] and not first.json()["limited"]

    # 另一个账户也一样：预算是全体共用的。
    other = bearer(apple(client, "apple-user-budget-2"))
    second = client.post("/decide", json={"tzOffsetMinutes": 480}, headers={**other, "Accept": "application/json"})
    assert second.status_code == 200
    assert second.json()["engine"] == "rules" and second.json()["limited"]

    ask = client.post("/cook/ask", json={"recipeID": "tomato_egg_rice", "question": "可以少放油吗"}, headers=other)
    assert ask.status_code == 429 and ask.json()["code"] == "budget_exceeded"
    weekly = client.get("/insights/weekly", headers=other)
    assert weekly.status_code == 200 and weekly.json()["engine"] == "rules"
    # 用户自己的次数没有被扣。
    assert client.get("/config", headers=other).json()["usedToday"] == 0


def test_no_budget_means_no_cap(make_client):
    client = make_client(model_prices={"mock:default": [1000.0, 1000.0]})
    headers = {**bearer(apple(client, "apple-user-nocap")), "Accept": "application/json"}
    for _ in range(3):
        assert client.post("/decide", json={}, headers=headers).json()["aiGenerated"]


# ---------- 每日限额与每周回顾 ----------

def test_default_limits_and_weekly_review_for_signed_in_users(client):
    assert client.get("/config", headers=guest(client)).json()["dailyLimit"] == 5
    assert client.get("/config", headers=bearer(apple(client))).json()["dailyLimit"] == 20
    routes = {(row["task"], row["plan"]): row for row in default_routes({"anthropic": object()})}
    assert routes[("weekly_review", "free")].get("enabled", True)
    assert routes[("weekly_review", "paid")].get("enabled", True)
    assert routes[("weekly_review", "guest")]["enabled"] is False


# ---------- 留存 ----------

def test_signed_in_requests_are_counted_once_a_day(client):
    tokens = apple(client, "apple-user-active")
    for _ in range(3):
        client.get("/profile", headers=bearer(tokens))
    with client.nuo.database.sessions() as db:
        days = db.query(m.ActivityDay).filter_by(user_id=tokens["userID"]).all()
    assert [row.day for row in days] == [datetime.now(timezone.utc).strftime("%Y-%m-%d")]


def test_retention_report(client):
    today = datetime.now(timezone.utc).replace(hour=12, minute=0, second=0, microsecond=0)
    start = today - timedelta(days=20)
    with client.nuo.database.sessions() as db:
        for n in range(4):
            db.add(m.User(id=f"user-{n}", region="global", plan="free" if n else "guest", created_at=start))
        db.flush()

        def active(user, offset):
            db.add(m.ActivityDay(user_id=user, day=(start + timedelta(days=offset)).strftime("%Y-%m-%d")))

        for n in range(4):
            active(f"user-{n}", 0)
        # 两个人第二天回来，一个人第 9 天回来，一个人第 20 天才回来（不算次周）。
        active("user-0", 1)
        active("user-1", 1)
        active("user-2", 9)
        active("user-3", 20)
        db.commit()

    report = client.get("/admin/retention?days=30", headers=ADMIN).json()
    row = next(r for r in report["rows"] if r["day"] == start.strftime("%Y-%m-%d"))
    assert (row["newUsers"], row["day1"], row["week2"]) == (4, 0.5, 0.25)
    assert report["day1"] == 0.5 and report["week2"] == 0.25 and report["week2Users"] == 4

    signed_in = client.get("/admin/retention?days=30&signedInOnly=true", headers=ADMIN).json()
    row = next(r for r in signed_in["rows"] if r["day"] == start.strftime("%Y-%m-%d"))
    assert row["newUsers"] == 3
    # 今天建的账户还没有结果。
    assert report["rows"][-1]["day1"] is None
    assert client.get("/admin/retention").status_code == 403


# ---------- 最低版本 ----------

def test_config_tells_old_apps_to_update(make_client):
    assert make_client().get("/config").json().get("minAppVersion") is None
    config = make_client(min_app_version="1.0.0", app_store_url="https://apps.apple.com/app/id0").get("/config").json()
    assert config["minAppVersion"] == "1.0.0" and config["appStoreURL"] == "https://apps.apple.com/app/id0"


# ---------- 撤销 Apple 授权 ----------

class FakeAppleTokens:
    def __init__(self, fail: bool = False):
        self.fail = fail
        self.exchanged: list[str] = []
        self.revoked: list[str] = []

    def exchange(self, code: str) -> str | None:
        self.exchanged.append(code)
        return None if self.fail else f"refresh-for-{code}"

    def revoke(self, token: str) -> bool:
        self.revoked.append(token)
        return not self.fail


def apple_with_code(client, subject: str, code: str | None):
    body = {"identityToken": f"apple-valid-token|{subject}"}
    if code is not None:
        body["authorizationCode"] = code
    response = client.post("/auth/apple", json=body)
    assert response.status_code == 200, response.text
    return response.json()


def test_deleting_an_account_revokes_apple_sign_in(make_client):
    tokens = FakeAppleTokens()
    client = make_client(apple_tokens=tokens)
    signed_in = apple_with_code(client, "apple-user-revoke", "code-0001")
    assert tokens.exchanged == ["code-0001"]
    assert client.delete("/account", headers=bearer(signed_in)).status_code == 204
    assert tokens.revoked == ["refresh-for-code-0001"]
    with client.nuo.database.sessions() as db:
        assert db.query(m.Identity).count() == 0


def test_apple_problems_never_block_sign_in_or_deletion(make_client):
    tokens = FakeAppleTokens(fail=True)
    client = make_client(apple_tokens=tokens)
    signed_in = apple_with_code(client, "apple-user-flaky", "code-0002")
    assert client.delete("/account", headers=bearer(signed_in)).status_code == 204
    # 没换到令牌，就没有可撤销的。
    assert tokens.revoked == []

    # 旧版 App 不传授权码，照常登录。
    old = FakeAppleTokens()
    client = make_client(apple_tokens=old)
    apple_with_code(client, "apple-user-old-app", None)
    assert old.exchanged == []


def test_apple_client_is_only_built_when_fully_configured():
    from app.providers.apple_tokens import AppleSignInClient, apple_token_client

    assert apple_token_client({}, ["app.nuo.tests"]) is None
    assert apple_token_client({"team_id": "T", "key_id": "K"}, ["app.nuo.tests"]) is None
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ec

    pem = ec.generate_private_key(ec.SECP256R1()).private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()).decode()
    client = apple_token_client({"team_id": "TEAM123456", "key_id": "KEY1234567",
                                 "private_key": pem.replace("\n", "\\n")}, ["app.nuo.tests"])
    assert isinstance(client, AppleSignInClient)
    import jwt

    secret = client.client_secret()
    assert jwt.get_unverified_header(secret)["kid"] == "KEY1234567"
    claims = jwt.decode(secret, options={"verify_signature": False})
    assert claims["iss"] == "TEAM123456" and claims["sub"] == "app.nuo.tests"
    assert claims["aud"] == "https://appleid.apple.com"
