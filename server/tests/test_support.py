"""隐私政策、使用条款、支持页面，以及意见反馈。"""
from .conftest import ADMIN, guest


def test_pages_are_public_html(client):
    for path, phrase in (("/privacy", "Anthropic"), ("/terms", "不是医疗建议"), ("/support", "常见问题")):
        response = client.get(path)
        assert response.status_code == 200, path
        assert response.headers["content-type"].startswith("text/html")
        assert phrase in response.text
        # 没有配置联系邮箱时只写 App 内的反馈入口。
        assert "意见反馈" in response.text and "mailto:" not in response.text


def test_pages_show_the_support_email(make_client):
    client = make_client(support_email="help@example.com")
    for path in ("/privacy", "/terms", "/support"):
        assert 'href="mailto:help@example.com"' in client.get(path).text


def test_support_email_is_escaped(make_client):
    client = make_client(support_email='a"<b>@example.com')
    assert "<b>@" not in client.get("/support").text


def test_privacy_lists_every_third_party(client):
    text = client.get("/privacy").text
    for name in ("Anthropic", "Google", "Apple", "Neon", "Google Cloud"):
        assert name in text


def test_feedback_is_stored_and_listed(make_client):
    client = make_client(feedback_per_user_day=2)
    headers = guest(client)
    assert client.post("/app-feedback", json={"text": "推荐的菜太辣了", "appVersion": "1.0.0"}).status_code == 401
    assert client.post("/app-feedback", json={"text": "推荐的菜太辣了", "appVersion": "1.0.0"}, headers=headers).status_code == 204
    assert client.post("/app-feedback", json={"text": "   "}, headers=headers).status_code == 422
    assert client.post("/app-feedback", json={"text": "第二条"}, headers=headers).status_code == 204
    assert client.post("/app-feedback", json={"text": "第三条"}, headers=headers).status_code == 429
    assert client.post("/app-feedback", json={"text": "长" * 2001}, headers=headers).status_code == 422

    assert client.get("/admin/app-feedback").status_code in (401, 403)
    rows = client.get("/admin/app-feedback", headers=ADMIN).json()
    assert [row["text"] for row in rows] == ["第二条", "推荐的菜太辣了"]
    assert rows[1]["appVersion"] == "1.0.0"


def test_feedback_is_deleted_with_the_account(client):
    headers = guest(client)
    assert client.post("/app-feedback", json={"text": "你好"}, headers=headers).status_code == 204
    assert client.delete("/account", headers=headers).status_code == 204
    assert client.get("/admin/app-feedback", headers=ADMIN).json() == []
