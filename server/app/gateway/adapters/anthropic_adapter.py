"""Claude：用 Anthropic 官方 SDK。

密钥从环境变量读取（ANTHROPIC_API_KEY），只在服务端，不进 App。
"""
import base64
import os

import anthropic

from app.gateway.types import Message, ModelError, ModelRequest, ModelResponse, ToolCall

PROVIDER = "anthropic"
# 非流式请求的默认上限。给够空间，避免输出被截断后重试。
DEFAULT_MAX_TOKENS = 16000
FALLBACK_BETA = "server-side-fallback-2026-07-01"


def is_configured() -> bool:
    # 从密钥管理服务里读出来的值可能带着换行，带着它发请求会被拒绝。
    for name in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"):
        value = os.environ.get(name)
        if value is not None and value != value.strip():
            os.environ[name] = value.strip()
    return bool(os.environ.get("ANTHROPIC_API_KEY") or os.environ.get("ANTHROPIC_AUTH_TOKEN"))


def _content(message: Message):
    if message.role == "assistant":
        if message.raw_provider == PROVIDER and message.raw is not None:
            # 原样回传，思考内容块不能改动。
            return message.raw
        blocks: list[dict] = []
        if message.text:
            blocks.append({"type": "text", "text": message.text})
        for call in message.tool_calls:
            blocks.append({"type": "tool_use", "id": call.id, "name": call.name, "input": call.arguments})
        return blocks
    if message.role == "tool":
        # 同一轮的所有工具结果放在一条消息里。
        return [
            {"type": "tool_result", "tool_use_id": result.call_id, "content": result.content,
             "is_error": result.is_error}
            for result in message.tool_results
        ]
    blocks = [
        {"type": "image", "source": {"type": "base64", "media_type": image.media_type,
                                     "data": base64.standard_b64encode(image.data).decode("ascii")}}
        for image in message.images
    ]
    blocks.append({"type": "text", "text": message.text})
    return blocks


def build_kwargs(request: ModelRequest) -> dict:
    """把网关的请求转成 messages.create 的参数。单独成函数，便于测试。"""
    params = request.params
    kwargs: dict = {
        "model": request.model,
        "max_tokens": int(params.get("max_tokens", DEFAULT_MAX_TOKENS)),
        "messages": [
            {"role": "assistant" if m.role == "assistant" else "user", "content": _content(m)}
            for m in request.messages
        ],
    }
    if request.system:
        # 工具定义和系统提示词固定不变、排在最前面，在这里设缓存断点；每次不同的内容都在它之后。
        kwargs["system"] = [{"type": "text", "text": request.system, "cache_control": {"type": "ephemeral"}}]
    if request.tools:
        kwargs["tools"] = [
            {"name": tool.name, "description": tool.description, "input_schema": tool.input_schema}
            for tool in request.tools
        ]
    output_config: dict = {}
    if request.output_schema is not None:
        output_config["format"] = {"type": "json_schema", "schema": request.output_schema}
    if params.get("effort"):
        output_config["effort"] = params["effort"]
    if output_config:
        kwargs["output_config"] = output_config
    return kwargs


class AnthropicAdapter:
    provider = PROVIDER

    def __init__(self, client: anthropic.Anthropic | None = None):
        # 失败后由网关改用备用模型，这里只让 SDK 自己重试一次。
        self.client = client or anthropic.Anthropic(max_retries=1)

    def complete(self, request: ModelRequest) -> ModelResponse:
        kwargs = build_kwargs(request)
        client = self.client.with_options(timeout=request.timeout)
        fallbacks = request.params.get("fallbacks")
        try:
            if fallbacks:
                # 模型因安全策略拒答时，由服务端在同一次调用里改用别的模型。
                response = client.beta.messages.create(betas=[FALLBACK_BETA], fallbacks=fallbacks, **kwargs)
            else:
                response = client.messages.create(**kwargs)
        except anthropic.RateLimitError as error:
            raise ModelError("rate_limited", str(error)) from error
        except anthropic.APITimeoutError as error:
            raise ModelError("timeout", str(error)) from error
        except anthropic.APIStatusError as error:
            raise ModelError(f"http_{error.status_code}", str(error)) from error
        except anthropic.APIConnectionError as error:
            raise ModelError("connection", str(error)) from error

        if response.stop_reason == "refusal":
            raise ModelError("refusal")
        if response.stop_reason == "max_tokens":
            raise ModelError("truncated")

        text = "".join(block.text for block in response.content if block.type == "text")
        calls = [
            ToolCall(id=block.id, name=block.name, arguments=dict(block.input or {}))
            for block in response.content if block.type == "tool_use"
        ]
        usage = response.usage
        input_tokens = (
            (usage.input_tokens or 0)
            + (getattr(usage, "cache_read_input_tokens", 0) or 0)
            + (getattr(usage, "cache_creation_input_tokens", 0) or 0)
        )
        return ModelResponse(text=text, tool_calls=calls, input_tokens=input_tokens,
                             output_tokens=usage.output_tokens or 0, raw=response.content)
