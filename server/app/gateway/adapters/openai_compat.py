"""兼容 OpenAI 聊天补全接口的平台：DeepSeek、阿里云百炼、火山方舟、OpenRouter 等。

改调用地址和模型名就能切换。这里直接发 HTTP 请求，不依赖任何一家的 SDK。
"""
import base64
import json
import os

import httpx

from app.gateway.types import Message, ModelError, ModelRequest, ModelResponse, ToolCall

DEFAULT_MAX_TOKENS = 4096


class OpenAICompatAdapter:
    def __init__(self, provider: str, base_url: str, api_key_env: str, json_mode: str = "json_object",
                 client: httpx.Client | None = None):
        self.provider = provider
        self.base_url = base_url.rstrip("/")
        self.api_key_env = api_key_env
        # json_schema：平台支持按结构约束输出；json_object：只保证是 JSON；none：都不支持。
        self.json_mode = json_mode
        self.client = client or httpx.Client()

    def _messages(self, request: ModelRequest) -> list[dict]:
        system = request.system
        if request.output_schema is not None and self.json_mode != "json_schema":
            system += "\n\n最终回答只输出一个 JSON 对象，符合下面的 JSON Schema，不要输出其他内容：\n" + json.dumps(
                request.output_schema, ensure_ascii=False)
        result: list[dict] = [{"role": "system", "content": system}] if system else []
        for message in request.messages:
            result.extend(self._convert(message))
        return result

    @staticmethod
    def _convert(message: Message) -> list[dict]:
        if message.role == "tool":
            return [{"role": "tool", "tool_call_id": r.call_id, "content": r.content} for r in message.tool_results]
        if message.role == "assistant":
            item: dict = {"role": "assistant", "content": message.text or None}
            if message.tool_calls:
                item["tool_calls"] = [
                    {"id": call.id, "type": "function",
                     "function": {"name": call.name, "arguments": json.dumps(call.arguments, ensure_ascii=False)}}
                    for call in message.tool_calls
                ]
            return [item]
        if not message.images:
            return [{"role": "user", "content": message.text}]
        parts: list[dict] = [
            {"type": "image_url", "image_url": {
                "url": f"data:{image.media_type};base64,{base64.standard_b64encode(image.data).decode('ascii')}"}}
            for image in message.images
        ]
        parts.append({"type": "text", "text": message.text})
        return [{"role": "user", "content": parts}]

    def build_body(self, request: ModelRequest) -> dict:
        body: dict = {
            "model": request.model,
            "messages": self._messages(request),
            "max_tokens": int(request.params.get("max_tokens", DEFAULT_MAX_TOKENS)),
        }
        if request.tools:
            body["tools"] = [
                {"type": "function",
                 "function": {"name": t.name, "description": t.description, "parameters": t.input_schema}}
                for t in request.tools
            ]
        if request.output_schema is not None:
            if self.json_mode == "json_schema":
                body["response_format"] = {"type": "json_schema", "json_schema": {
                    "name": "output", "strict": True, "schema": request.output_schema}}
            elif self.json_mode == "json_object":
                body["response_format"] = {"type": "json_object"}
        return body

    def complete(self, request: ModelRequest) -> ModelResponse:
        api_key = os.environ.get(self.api_key_env, "")
        if not api_key:
            raise ModelError("not_configured", f"没有设置 {self.api_key_env}")
        try:
            response = self.client.post(
                f"{self.base_url}/chat/completions",
                headers={"Authorization": f"Bearer {api_key}"},
                json=self.build_body(request),
                timeout=request.timeout,
            )
        except httpx.TimeoutException as error:
            raise ModelError("timeout", str(error)) from error
        except httpx.HTTPError as error:
            raise ModelError("connection", str(error)) from error
        if response.status_code == 429:
            raise ModelError("rate_limited", response.text[:300])
        if response.status_code >= 400:
            raise ModelError(f"http_{response.status_code}", response.text[:300])

        try:
            data = response.json()
            choice = data["choices"][0]
            message = choice["message"]
            calls = [
                ToolCall(id=call["id"], name=call["function"]["name"],
                         arguments=json.loads(call["function"].get("arguments") or "{}"))
                for call in (message.get("tool_calls") or [])
            ]
        except (KeyError, IndexError, TypeError, ValueError) as error:
            raise ModelError("bad_response", str(error)) from error
        if choice.get("finish_reason") == "length":
            raise ModelError("truncated")
        if choice.get("finish_reason") == "content_filter":
            raise ModelError("refusal")
        usage = data.get("usage") or {}
        return ModelResponse(text=message.get("content") or "", tool_calls=calls,
                             input_tokens=int(usage.get("prompt_tokens") or 0),
                             output_tokens=int(usage.get("completion_tokens") or 0), raw=message)
