"""登录、令牌、游客并入账户、删除账户。"""
from .conftest import apple, bearer, guest, meal, sync


def test_health_and_config_need_no_login(client):
    assert client.get("/health").json() == {"ok": True}
    config = client.get("/config").json()
    assert config["region"] == "global" and config["plan"] == "guest"
    assert config["authProviders"] == ["apple", "email", "google", "guest"]
    # 测试环境用的是内置的演示模型，接口要如实说明。
    assert config["demoModels"] is True
    assert config["features"] == {"decide": True, "cookQA": True, "photo": True, "weeklyReview": True,
                                  "googlePlaces": False, "subscriptions": True}
    assert config["healthConsentItem"] == "health_data"


def test_everything_else_needs_a_token(client):
    for method, path in [("get", "/profile"), ("post", "/sync"), ("post", "/decide"), ("get", "/timeline"),
                         ("get", "/insights/weekly"), ("delete", "/account"), ("post", "/meals")]:
        assert getattr(client, method)(path).status_code == 401, path
    assert client.get("/profile", headers={"Authorization": "Bearer not-a-token"}).status_code == 401


def test_guest_gets_a_limited_account(client):
    first = client.post("/auth/guest", json={"deviceID": "device-0000-0000-0001"}).json()
    again = client.post("/auth/guest", json={"deviceID": "device-0000-0000-0001"}).json()
    other = client.post("/auth/guest", json={"deviceID": "device-0000-0000-0002"}).json()
    assert first["isGuest"] and first["plan"] == "guest"
    assert first["userID"] == again["userID"] != other["userID"]
    config = client.get("/config", headers=bearer(first)).json()
    assert config["plan"] == "guest" and config["dailyLimit"] == 5
    assert client.post("/auth/guest", json={"deviceID": "short"}).status_code == 422


def test_guest_mode_can_be_turned_off(make_client):
    client = make_client(allow_guest=False)
    assert client.post("/auth/guest", json={"deviceID": "device-0000-0000-0001"}).status_code == 403
    assert "guest" not in client.get("/config").json()["authProviders"]


def test_apple_sign_in(client):
    tokens = apple(client, "apple-user-0001")
    assert tokens["plan"] == "free" and not tokens["isGuest"]
    assert apple(client, "apple-user-0001")["userID"] == tokens["userID"]
    assert apple(client, "apple-user-0002")["userID"] != tokens["userID"]
    bad = client.post("/auth/apple", json={"identityToken": "forged-token-forged-token"})
    assert bad.status_code == 401


def test_google_sign_in_is_not_offered_in_china(make_client):
    body = {"identityToken": "google-valid-token|google-user-0001"}
    assert make_client().post("/auth/google", json=body).status_code == 200
    cn = make_client(region="cn")
    assert cn.post("/auth/google", json=body).status_code == 404
    assert "google" not in cn.get("/config").json()["authProviders"]


def test_email_code_sign_in(client):
    assert client.post("/auth/email/start", json={"email": "Someone@Example.com"}).status_code == 202
    code = client.email.codes["someone@example.com"]
    assert len(code) == 6 and code.isdigit()
    # 一分钟内重复请求不会再发一封。
    client.post("/auth/email/start", json={"email": "someone@example.com"})
    assert client.email.sent == 1

    wrong = "000000" if code != "000000" else "111111"
    assert client.post("/auth/email/verify", json={"email": "someone@example.com", "code": wrong}).status_code == 401
    response = client.post("/auth/email/verify", json={"email": "someone@example.com", "code": code})
    assert response.status_code == 200 and response.json()["plan"] == "free"
    # 验证码只能用一次。
    assert client.post("/auth/email/verify", json={"email": "someone@example.com", "code": code}).status_code == 401
    assert client.post("/auth/email/start", json={"email": "not-an-email"}).status_code == 422


def test_email_code_locks_after_too_many_attempts(client):
    client.post("/auth/email/start", json={"email": "someone@example.com"})
    code = client.email.codes["someone@example.com"]
    wrong = "000000" if code != "000000" else "111111"
    for _ in range(5):
        assert client.post("/auth/email/verify", json={"email": "someone@example.com", "code": wrong}).status_code == 401
    assert client.post("/auth/email/verify", json={"email": "someone@example.com", "code": code}).status_code == 429


def test_same_verified_email_is_one_account(client):
    by_apple = apple(client, "apple-user-0001", "someone@example.com")
    client.post("/auth/email/start", json={"email": "someone@example.com"})
    code = client.email.codes["someone@example.com"]
    by_email = client.post("/auth/email/verify", json={"email": "someone@example.com", "code": code}).json()
    assert by_email["userID"] == by_apple["userID"]


def test_refresh_tokens_rotate_and_reuse_is_detected(client):
    tokens = apple(client)
    renewed = client.post("/auth/refresh", json={"refreshToken": tokens["refreshToken"]})
    assert renewed.status_code == 200
    renewed = renewed.json()
    assert renewed["refreshToken"] != tokens["refreshToken"]
    assert client.get("/profile", headers=bearer(renewed)).status_code == 200
    # 旧的刷新令牌再次出现：可能泄露了，这个账户的刷新令牌全部作废。
    assert client.post("/auth/refresh", json={"refreshToken": tokens["refreshToken"]}).status_code == 401
    assert client.post("/auth/refresh", json={"refreshToken": renewed["refreshToken"]}).status_code == 401
    assert client.post("/auth/refresh", json={"refreshToken": "x" * 40}).status_code == 401


def test_logout_revokes_refresh_tokens(client):
    tokens = apple(client)
    assert client.post("/auth/logout", headers=bearer(tokens)).status_code == 204
    assert client.post("/auth/refresh", json={"refreshToken": tokens["refreshToken"]}).status_code == 401


def test_signing_in_replaces_the_guest_account(client):
    guest_headers = guest(client)
    value = meal()
    sync(client, guest_headers, meals=[{"id": value["id"], "updatedAt": "2026-12-08T05:00:00Z", "value": value}])

    tokens = apple(client, headers=guest_headers)
    # 云端的游客数据已经清掉，游客令牌不再有效。
    assert client.get("/profile", headers=guest_headers).status_code == 401
    # 手机上的数据由 App 在登录后上传到账户。
    pulled = sync(client, bearer(tokens))
    assert pulled["changes"]["meals"] == []
    pushed = sync(client, bearer(tokens),
                  meals=[{"id": value["id"], "updatedAt": "2026-12-08T05:00:00Z", "value": value}])
    assert pushed["cursor"] > 0
    assert [c["id"] for c in sync(client, bearer(tokens))["changes"]["meals"]] == [value["id"]]


def test_deleting_the_account_clears_cloud_data(client):
    tokens = apple(client)
    headers = bearer(tokens)
    value = meal()
    sync(client, headers, meals=[{"id": value["id"], "updatedAt": "2026-12-08T05:00:00Z", "value": value}])
    client.post("/decide", json={}, headers={**headers, "Accept": "application/json"})

    assert client.delete("/account", headers=headers).status_code == 204
    assert client.get("/profile", headers=headers).status_code == 401
    assert client.post("/auth/refresh", json={"refreshToken": tokens["refreshToken"]}).status_code == 401
    # 同一个 Apple 账号再登录，得到的是一个全新的空账户。
    fresh = apple(client)
    assert fresh["userID"] != tokens["userID"]
    assert sync(client, bearer(fresh))["changes"]["meals"] == []
    # 用量记录还在，但已经对应不到人。
    usage = client.get("/admin/usage", headers={"X-Admin-Token": "admin-token-for-tests"}).json()
    assert usage["totalCalls"] > 0 and usage["activeUsers"] == 0


def test_email_sign_in_is_closed_in_production_without_a_mail_service(tmp_path):
    from fastapi.testclient import TestClient

    from app.gateway.adapters.mock import MockAdapter
    from app.main import create_app
    from .conftest import FakeVerifier, make_settings

    settings = make_settings(tmp_path, "prod-no-mail", environment="prod")
    app = create_app(settings, adapters={"mock": MockAdapter()}, apple=FakeVerifier("apple"),
                     google=FakeVerifier("google"))
    with TestClient(app) as prod:
        providers = prod.get("/config").json()["authProviders"]
        assert "email" not in providers and "apple" in providers
        assert prod.post("/auth/email/start", json={"email": "someone@example.com"}).status_code == 404
        assert prod.post("/auth/email/verify", json={"email": "someone@example.com", "code": "123456"}).status_code == 404
        # 其他登录方式不受影响。
        assert prod.post("/auth/apple", json={"identityToken": "apple-valid-token|apple-user-0009"}).status_code == 200
