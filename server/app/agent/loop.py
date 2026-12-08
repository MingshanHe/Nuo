"""Agent 循环：直接用模型的工具调用，不引入框架。"""
from dataclasses import dataclass

from pydantic import BaseModel
from sqlalchemy.orm import Session

from app.agent.tools import Tool, run_tool
from app.db import models as m
from app.gateway.gateway import Gateway
from app.gateway.types import ImagePart, Message, ModelError, ToolResult

MAX_STEPS = 6


@dataclass
class AgentResult:
    parsed: BaseModel | None
    text: str
    # 最后作答的模型，“提供方:模型名”。
    model: str
    steps: int
    messages: list[Message]


def run_agent(
    gateway: Gateway,
    db: Session,
    *,
    task: str,
    user: m.User | None,
    system: str,
    prompt: str,
    tools: list[Tool] | None = None,
    output_model: type[BaseModel] | None = None,
    images: list[ImagePart] | None = None,
    history: list[Message] | None = None,
) -> AgentResult:
    """让模型调用工具直到给出最终回答。history 用来在上一轮的基础上追问。"""
    tools = tools or []
    messages = [*(history or []), Message(role="user", text=prompt, images=images or [])]
    prefer: str | None = None
    for step in range(1, MAX_STEPS + 1):
        result = gateway.call(db, task=task, user=user, system=system, messages=messages,
                              tools=[tool.spec for tool in tools], output_model=output_model, prefer=prefer)
        # 同一次请求里沿用已经成功的模型，不在每一步都回头试主模型。
        prefer = result.model
        response = result.response
        messages.append(Message(role="assistant", text=response.text, tool_calls=response.tool_calls,
                                raw=response.raw, raw_provider=result.provider))
        if not response.tool_calls:
            return AgentResult(result.parsed, response.text, result.model, step, messages)
        # 同一轮的工具调用全部执行完，结果放在一条消息里返回。
        outcomes = []
        for call in response.tool_calls:
            content, is_error = run_tool(tools, call.name, call.arguments)
            outcomes.append(ToolResult(call_id=call.id, content=content, is_error=is_error))
        messages.append(Message(role="tool", tool_results=outcomes))
    raise ModelError("too_many_steps", f"{MAX_STEPS} 步之内没有给出回答")
