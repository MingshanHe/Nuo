"""模型网关：路由、备用模型、输出校验、限额、用量记录、各家接口的请求格式。"""
import pytest
from sqlalchemy import select

from app.agent.cook import CookAnswer
from app.agent.decide import DecideOutput
from app.db import models as m
from app.db.session import Database
from app.gateway import gateway as gw
from app.gateway.adapters import anthropic_adapter
from app.gateway.adapters.mock import MockAdapter
from app.gateway.adapters.openai_compat import OpenAICompatAdapter
from app.gateway.types import (
    ImagePart, Message, ModelError, ModelRequest, QuotaExceeded, TaskUnavailable, ToolCall, ToolResult, ToolSpec,
)

from .conftest import make_settings

QUESTION = [Message(role="user", text="可以用橄榄油代替吗？")]


@pytest.fixture
def env(tmp_path):
    settings = make_settings(tmp_path, "gateway", daily_limits={"guest": 1, "free": 3, "paid": 5},
                             model_prices={"mock:default": [1.0, 2.0]})
    database = Database(settings.database_url)
    database.create_all()
    mock = MockAdapter()
    gateway = gw.Gateway(settings, {"mock": mock})
    with database.sessions() as db:
        user = m.User(region="global", plan="free")
        db.add(user)
        db.commit()
        yield gateway, db, user, mock


def route(db, task: str, primary: str, fallback: str | None = None, plan: str = "free", enabled: bool = True):
    db.merge(m.ModelRoute(task=task, plan=plan, primary=primary, fallback=fallback, params={}, enabled=enabled))
    db.commit()


def calls(db) -> list[m.ModelCall]:
    return list(db.scalars(select(m.ModelCall).order_by(m.ModelCall.id)))


def ask(gateway, db, user, **extra):
    return gateway.call(db, task="cook_qa", user=user, system="系统提示词", messages=QUESTION,
                        output_model=CookAnswer, **extra)


def test_calls_the_routed_model_and_logs_usage(env):
    gateway, db, user, _ = env
    route(db, "cook_qa", "mock:default")
    result = ask(gateway, db, user)
    assert result.model == "mock:default" and result.provider == "mock"
    assert isinstance(result.parsed, CookAnswer) and result.parsed.answer
    [call] = calls(db)
    assert call.ok and call.task == "cook_qa" and call.user_id == user.id
    assert call.input_tokens > 0 and call.output_tokens > 0
    # 登记了价格的模型会算出成本。
    assert call.cost_usd == pytest.approx((call.input_tokens * 1.0 + call.output_tokens * 2.0) / 1_000_000)


def test_falls_back_when_the_primary_model_fails(env):
    gateway, db, user, _ = env
    route(db, "cook_qa", "mock:broken", "mock:default")
    result = ask(gateway, db, user)
    assert result.model == "mock:default"
    assert [(call.model, call.ok) for call in calls(db)] == [("mock:broken", False), ("mock:default", True)]


def test_fails_when_there_is_no_fallback(env):
    gateway, db, user, _ = env
    route(db, "cook_qa", "mock:broken")
    with pytest.raises(ModelError):
        ask(gateway, db, user)
    assert [call.ok for call in calls(db)] == [False]


def test_invalid_output_is_retried_once(env):
    gateway, db, user, mock = env
    route(db, "cook_qa", "mock:badjson")
    with pytest.raises(ModelError) as error:
        ask(gateway, db, user)
    assert error.value.kind == "invalid_output"
    assert len(mock.requests) == 2
    # 第二次请求里带着上一次的输出和纠正的要求。
    assert [message.role for message in mock.requests[1].messages] == ["user", "assistant", "user"]


def test_invalid_output_then_fallback(env):
    gateway, db, user, _ = env
    route(db, "cook_qa", "mock:badjson", "mock:default")
    assert ask(gateway, db, user).model == "mock:default"
    assert len(calls(db)) == 3


def test_unrouted_or_disabled_task_is_unavailable(env):
    gateway, db, user, _ = env
    with pytest.raises(TaskUnavailable):
        ask(gateway, db, user)
    route(db, "cook_qa", "mock:default", enabled=False)
    assert not gateway.available(db, "cook_qa", "free")
    with pytest.raises(TaskUnavailable):
        ask(gateway, db, user)


def test_plan_without_its_own_route_uses_the_free_route(env):
    gateway, db, user, _ = env
    route(db, "cook_qa", "mock:default")
    user.plan = "paid"
    db.commit()
    assert ask(gateway, db, user).model == "mock:default"


def test_route_changes_apply_to_the_next_call(env):
    gateway, db, user, _ = env
    route(db, "cook_qa", "mock:broken")
    with pytest.raises(ModelError):
        ask(gateway, db, user)
    route(db, "cook_qa", "mock:default")
    assert ask(gateway, db, user).model == "mock:default"


def test_daily_limit(env):
    gateway, db, user, _ = env
    for _ in range(3):
        gateway.charge(db, user)
    with pytest.raises(QuotaExceeded):
        gateway.charge(db, user)
    [row] = db.scalars(select(m.UsageDay)).all()
    assert row.requests == 3


def test_model_names_are_validated(env):
    gateway, _, _, _ = env
    gateway.validate_model("mock:anything")
    with pytest.raises(ValueError):
        gateway.validate_model("anthropic:claude-opus-5-5")  # 这个测试环境没有配置 Claude
    with pytest.raises(ValueError):
        gateway.validate_model("没有冒号")


def test_strict_schema_has_no_refs_and_requires_every_field():
    schema = gw.strict_schema(DecideOutput)
    assert schema["additionalProperties"] is False and schema["required"] == ["candidates"]
    item = schema["properties"]["candidates"]["items"]
    assert item["required"] == ["recipeID", "reason"] and item["additionalProperties"] is False
    assert "$ref" not in str(schema) and "$defs" not in schema


# ---------- 区域隔离与默认路由 ----------

def test_claude_is_only_registered_outside_china(tmp_path, monkeypatch):
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test-key-not-real")
    adapters = gw.default_adapters(make_settings(tmp_path, region="global"))
    assert "anthropic" in adapters
    assert "anthropic" not in gw.default_adapters(make_settings(tmp_path, region="cn"))

    routes = {(row["task"], row["plan"]): row for row in gw.default_routes(adapters)}
    paid = routes[("decide", "paid")]
    assert paid["primary"] == "anthropic:claude-opus-5-5" and paid["fallback"] == "anthropic:claude-haiku-5-5"
    assert routes[("decide", "free")]["primary"] == "anthropic:claude-haiku-5-5"
    # 每周回顾对登录用户开放，游客看规则版本。
    assert routes[("weekly_review", "paid")]["enabled"] and routes[("weekly_review", "free")]["enabled"]
    assert not routes[("weekly_review", "guest")]["enabled"]


def test_regional_providers_and_no_guessing(tmp_path, monkeypatch):
    monkeypatch.delenv("ANTHROPIC_API_KEY", raising=False)
    monkeypatch.delenv("ANTHROPIC_AUTH_TOKEN", raising=False)
    providers = {
        "deepseek": {"base_url": "https://example.invalid/v1", "api_key_env": "DEEPSEEK_API_KEY", "regions": ["cn"]},
    }
    cn = gw.default_adapters(make_settings(tmp_path, region="cn", allow_mock_models=False,
                                           openai_compat_providers=providers))
    assert set(cn) == {"deepseek"}
    # 只配置了兼容接口的平台时不猜模型名，路由表留给运营填写。
    assert gw.default_routes(cn) == []
    assert gw.default_adapters(make_settings(tmp_path, region="global", allow_mock_models=False,
                                             openai_compat_providers=providers)) == {}


# ---------- 请求格式 ----------

def conversation() -> ModelRequest:
    return ModelRequest(
        task="decide", model="some-model", system="固定的系统提示词",
        messages=[
            Message(role="user", text="识别这张照片", images=[ImagePart("image/jpeg", b"\xff\xd8\xff\x00")]),
            Message(role="assistant", text="", tool_calls=[ToolCall("call_1", "search_recipes", {"keyword": "鸡"})]),
            Message(role="tool", tool_results=[ToolResult("call_1", '{"recipes": []}')]),
        ],
        tools=[ToolSpec("search_recipes", "查找食谱", {"type": "object", "properties": {}})],
        output_schema={"type": "object", "properties": {}, "additionalProperties": False},
        params={"effort": "low"},
    )


def test_anthropic_request_format():
    kwargs = anthropic_adapter.build_kwargs(conversation())
    assert kwargs["model"] == "some-model"
    # 系统提示词固定并标记缓存；不传采样参数，也不指定思考预算。
    assert kwargs["system"] == [{"type": "text", "text": "固定的系统提示词", "cache_control": {"type": "ephemeral"}}]
    assert not {"temperature", "top_p", "thinking", "tool_choice"} & set(kwargs)
    assert kwargs["output_config"] == {
        "format": {"type": "json_schema", "schema": {"type": "object", "properties": {},
                                                     "additionalProperties": False}},
        "effort": "low",
    }
    user, assistant, tool = kwargs["messages"]
    assert [m["role"] for m in kwargs["messages"]] == ["user", "assistant", "user"]
    assert user["content"][0]["source"] == {"type": "base64", "media_type": "image/jpeg", "data": "/9j/AA=="}
    assert assistant["content"] == [{"type": "tool_use", "id": "call_1", "name": "search_recipes",
                                     "input": {"keyword": "鸡"}}]
    assert tool["content"][0]["type"] == "tool_result" and tool["content"][0]["tool_use_id"] == "call_1"
    assert kwargs["tools"][0]["input_schema"] == {"type": "object", "properties": {}}


def test_anthropic_passes_provider_content_back_untouched():
    raw = [{"type": "thinking", "thinking": "", "signature": "sig"}, {"type": "text", "text": "好"}]
    request = ModelRequest(task="decide", model="some-model", system="", messages=[
        Message(role="user", text="你好"),
        Message(role="assistant", text="好", raw=raw, raw_provider="anthropic"),
    ])
    kwargs = anthropic_adapter.build_kwargs(request)
    assert kwargs["messages"][1]["content"] is raw
    assert "system" not in kwargs and "output_config" not in kwargs


def test_openai_compatible_request_format():
    adapter = OpenAICompatAdapter("deepseek", "https://example.invalid/v1/", "DEEPSEEK_API_KEY")
    body = adapter.build_body(conversation())
    assert adapter.base_url == "https://example.invalid/v1"
    assert body["model"] == "some-model" and body["response_format"] == {"type": "json_object"}
    roles = [message["role"] for message in body["messages"]]
    assert roles == ["system", "user", "assistant", "tool"]
    # 平台不支持按结构约束输出时，把结构写进系统提示词。
    assert "JSON Schema" in body["messages"][0]["content"]
    assert body["messages"][1]["content"][0]["image_url"]["url"].startswith("data:image/jpeg;base64,")
    assert body["messages"][2]["tool_calls"][0]["function"]["name"] == "search_recipes"
    assert body["tools"][0]["function"]["parameters"] == {"type": "object", "properties": {}}

    strict = OpenAICompatAdapter("ark", "https://example.invalid/v3", "ARK_API_KEY", json_mode="json_schema")
    assert strict.build_body(conversation())["response_format"]["type"] == "json_schema"


def test_openai_compatible_needs_its_key(monkeypatch):
    monkeypatch.delenv("DEEPSEEK_API_KEY", raising=False)
    adapter = OpenAICompatAdapter("deepseek", "https://example.invalid/v1", "DEEPSEEK_API_KEY")
    with pytest.raises(ModelError) as error:
        adapter.complete(conversation())
    assert error.value.kind == "not_configured"


def test_database_url_accepts_hosted_postgres_connection_strings():
    from app.db.session import normalize_url

    assert normalize_url(" postgresql://u:p@host/db?sslmode=require\n") == "postgresql+psycopg://u:p@host/db?sslmode=require"
    assert normalize_url("postgres://u:p@host/db") == "postgresql+psycopg://u:p@host/db"
    assert normalize_url("postgresql+psycopg://u:p@host/db") == "postgresql+psycopg://u:p@host/db"
    assert normalize_url("sqlite:///./nuo.db") == "sqlite:///./nuo.db"
