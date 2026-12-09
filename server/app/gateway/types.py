"""模型网关对内的数据结构。与具体的模型提供方无关。"""
from dataclasses import dataclass, field
from typing import Any, Literal, Protocol


@dataclass
class ImagePart:
    media_type: str
    data: bytes


@dataclass
class ToolCall:
    id: str
    name: str
    arguments: dict


@dataclass
class ToolResult:
    call_id: str
    content: str
    is_error: bool = False


@dataclass
class Message:
    # tool：对上一条 assistant 消息里各个工具调用的结果。
    role: Literal["user", "assistant", "tool"]
    text: str = ""
    images: list[ImagePart] = field(default_factory=list)
    tool_calls: list[ToolCall] = field(default_factory=list)
    tool_results: list[ToolResult] = field(default_factory=list)
    # 提供方原样返回的内容。回传给同一家时原样带上（例如思考内容块不能改动）。
    raw: Any = None
    raw_provider: str | None = None


@dataclass
class ToolSpec:
    name: str
    description: str
    input_schema: dict


@dataclass
class ModelRequest:
    task: str
    # 不带提供方前缀的模型名。
    model: str
    # 固定不变的系统提示词，放在最前面以便命中缓存折扣。
    system: str
    messages: list[Message]
    tools: list[ToolSpec] = field(default_factory=list)
    # 要求输出符合的 JSON 结构。
    output_schema: dict | None = None
    timeout: float = 40.0
    # 路由表里这一行的参数，例如 max_tokens、effort。
    params: dict = field(default_factory=dict)


@dataclass
class ModelResponse:
    text: str
    tool_calls: list[ToolCall] = field(default_factory=list)
    input_tokens: int = 0
    output_tokens: int = 0
    raw: Any = None


class ModelError(Exception):
    """模型调用失败：超时、限流、拒答、输出不合格等。网关据此改用备用模型。"""

    def __init__(self, kind: str, message: str = ""):
        super().__init__(f"{kind}: {message}" if message else kind)
        self.kind = kind


class TaskUnavailable(Exception):
    """这个任务对当前套餐没有开放，或者路由表里没有配置。"""


class QuotaExceeded(Exception):
    """超过了每日限额。"""


class BudgetExceeded(QuotaExceeded):
    """全体用户当天的模型费用到了上限。和个人限额用完一样处理：改用规则版本。"""


class Adapter(Protocol):
    # 提供方的名字，路由表里“提供方:模型名”的前半段。
    provider: str

    def complete(self, request: ModelRequest) -> ModelResponse: ...
