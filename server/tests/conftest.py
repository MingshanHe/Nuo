import uuid

import pytest
from fastapi.testclient import TestClient

from app.config import Settings
from app.gateway.adapters.mock import MockAdapter
from app.main import create_app
from app.providers.identity import IdentityError, VerifiedIdentity
from app.rules.catalog import get_catalog

ADMIN = {"X-Admin-Token": "admin-token-for-tests"}


class FakeVerifier:
    """测试用的身份验证：令牌形如 “apple-valid-token|用户标识|邮箱”。"""

    def __init__(self, prefix: str):
        self.prefix = prefix

    def verify(self, token: str) -> VerifiedIdentity:
        parts = token.split("|")
        if parts[0] != f"{self.prefix}-valid-token" or len(parts) < 2:
            raise IdentityError("签名不对")
        return VerifiedIdentity(subject=parts[1], email=parts[2] if len(parts) > 2 else None)


class FakeEmail:
    def __init__(self):
        self.codes: dict[str, str] = {}
        self.sent = 0

    def send_code(self, to: str, code: str, minutes: int) -> None:
        self.codes[to] = code
        self.sent += 1


def make_settings(tmp_path, name: str = "nuo", **overrides) -> Settings:
    values = dict(
        database_url=f"sqlite:///{tmp_path}/{name}.db",
        jwt_secret="test-secret-test-secret-test-secret-0123456789",
        admin_token=ADMIN["X-Admin-Token"],
        apple_audiences=["app.nuo.tests"],
        google_audiences=["google-client-for-tests"],
        # 测试按上架前的限额写的；订阅相关的测试自己设限额。
        daily_limits={"guest": 5, "free": 20, "paid": 200},
        iap_products=["app.nuo.tests.pro.monthly"],
    )
    values.update(overrides)
    return Settings(_env_file=None, **values)


@pytest.fixture
def make_client(tmp_path):
    opened: list[TestClient] = []

    def make(apple_tokens=None, places=None, purchases=None, **overrides) -> TestClient:
        settings = make_settings(tmp_path, f"nuo-{len(opened)}", **overrides)
        email = FakeEmail()
        app = create_app(settings, adapters={"mock": MockAdapter()}, apple=FakeVerifier("apple"),
                         google=FakeVerifier("google"), email=email, apple_tokens=apple_tokens,
                         places=places, purchases=purchases)
        client = TestClient(app)
        client.__enter__()
        client.email = email
        client.nuo = app.state.nuo
        opened.append(client)
        return client

    yield make
    for client in opened:
        client.__exit__(None, None, None)


@pytest.fixture
def client(make_client) -> TestClient:
    return make_client()


@pytest.fixture
def catalog():
    return get_catalog()


def guest(client: TestClient, device: str = "device-0000-0000-0001") -> dict:
    response = client.post("/auth/guest", json={"deviceID": device})
    assert response.status_code == 200, response.text
    return {"Authorization": f"Bearer {response.json()['accessToken']}"}


def apple(client: TestClient, subject: str = "apple-user-0001", email: str | None = None, headers=None) -> dict:
    token = f"apple-valid-token|{subject}" + (f"|{email}" if email else "")
    response = client.post("/auth/apple", json={"identityToken": token}, headers=headers or {})
    assert response.status_code == 200, response.text
    return response.json()


def bearer(tokens: dict) -> dict:
    return {"Authorization": f"Bearer {tokens['accessToken']}"}


def new_id() -> str:
    return str(uuid.uuid4())


def meal(food_id: str = "rice", grams: float = 200, *, meal_id: str | None = None, date: str = "2026-12-08T04:00:00Z",
         meal_type: str = "lunch", method: str = "asIs", name: str = "米饭", recipe_id: str | None = None) -> dict:
    return {
        "id": meal_id or new_id(), "date": date, "mealType": meal_type, "source": "manual", "title": "",
        "recipeID": recipe_id,
        "items": [{"id": new_id(), "foodID": food_id, "name": name, "grams": grams, "method": method,
                   "oilLevel": "normal", "confidence": None, "userEdited": False}],
    }


def change(value: dict, updated_at: str = "2026-12-08T05:00:00Z", deleted: bool = False) -> dict:
    return {"id": value["id"], "updatedAt": updated_at, "deleted": deleted, "value": None if deleted else value}


def consent(granted: bool, date: str = "2026-12-08T03:00:00Z") -> dict:
    return {"id": new_id(), "date": date, "item": "health_data", "version": "2026-12", "granted": granted}


def sync(client: TestClient, headers: dict, since: int = 0, profile: dict | None = None, **changes) -> dict:
    body: dict = {"since": since, "changes": changes}
    if profile is not None:
        body["profile"] = profile
    response = client.post("/sync", json=body, headers=headers)
    assert response.status_code == 200, response.text
    return response.json()


def set_routes(client: TestClient, primary: str, fallback: str | None = None, tasks=None, plans=None,
               enabled: bool = True) -> None:
    tasks = tasks or ["decide", "cook_qa", "vision_food", "weekly_review"]
    plans = plans or ["guest", "free", "paid"]
    routes = [{"task": task, "plan": plan, "primary": primary, "fallback": fallback, "params": {}, "enabled": enabled}
              for task in tasks for plan in plans]
    response = client.put("/admin/model-routes", json={"routes": routes}, headers=ADMIN)
    assert response.status_code == 200, response.text


def events(text: str) -> list[tuple[str, dict]]:
    """解析事件流。"""
    import json

    result = []
    for block in text.strip().split("\n\n"):
        name, data = "", ""
        for line in block.splitlines():
            if line.startswith("event: "):
                name = line[7:]
            elif line.startswith("data: "):
                data = line[6:]
        result.append((name, json.loads(data)))
    return result
