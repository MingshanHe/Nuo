"""演示模型：不调用任何外部服务，按固定规则作答。

用途：没有配置模型密钥时跑通全流程；自动化测试；评测时故意出错，检验服务端的校验。
模型名决定行为：
  default      正常作答
  adversarial  故意给出不存在或违反忌口的方案
  broken       每次都报错（检验切换备用模型）
  badjson      输出不是 JSON（检验重试）
"""
import json
import re

from app.config import TASK_COOK_QA, TASK_DECIDE, TASK_VISION_FOOD, TASK_WEEKLY_REVIEW
from app.gateway.types import ModelError, ModelRequest, ModelResponse, ToolCall
from app.rules.catalog import get_catalog

PROVIDER = "mock"
MOCK_PHOTO_ITEMS = [
    {"name": "米饭", "grams": 150, "method": "asIs", "confidence": 0.9, "hiddenOil": False},
    {"name": "番茄炒蛋", "grams": 200, "method": "stirFried", "confidence": 0.7, "hiddenOil": True},
    {"name": "鸡胸肉", "grams": 120, "method": "panFried", "confidence": 0.6, "hiddenOil": True},
]


def _estimate_tokens(request: ModelRequest) -> int:
    size = len(request.system) + sum(len(m.text) + sum(len(r.content) for r in m.tool_results) for m in request.messages)
    return max(1, size // 2)


class MockAdapter:
    provider = PROVIDER

    def __init__(self):
        self.requests: list[ModelRequest] = []

    def complete(self, request: ModelRequest) -> ModelResponse:
        self.requests.append(request)
        if request.model == "broken":
            raise ModelError("http_500", "演示模型：故意出错")
        if request.model == "badjson":
            return self._reply(request, "这不是 JSON")
        if request.task == TASK_DECIDE and "出去吃" in request.system:
            return self._eat_out(request)
        if request.task == TASK_DECIDE:
            return self._decide(request)
        if request.task == TASK_VISION_FOOD:
            return self._reply(request, json.dumps({"isFood": True, "items": MOCK_PHOTO_ITEMS}, ensure_ascii=False))
        if request.task == TASK_COOK_QA:
            if request.model == "adversarial":
                return self._reply(request, json.dumps({"answer": "可以加一把花生碎和虾仁提鲜。"}, ensure_ascii=False))
            return self._reply(request, json.dumps(
                {"answer": "（演示回答）火候以中火为准，食材变色、断生就可以进行下一步。拿不准时宁可多煮一分钟。"},
                ensure_ascii=False))
        if request.task == TASK_WEEKLY_REVIEW:
            facts = request.messages[-1].text
            sentences = [line[2:] for line in facts.splitlines() if line.startswith("- ")]
            return self._reply(request, json.dumps({"sentences": sentences[:5]}, ensure_ascii=False))
        return self._reply(request, "{}")

    def _reply(self, request: ModelRequest, text: str, calls: list[ToolCall] | None = None) -> ModelResponse:
        return ModelResponse(text=text, tool_calls=calls or [], input_tokens=_estimate_tokens(request),
                             output_tokens=max(1, len(text) // 2))

    def _eat_out(self, request: ModelRequest) -> ModelResponse:
        keys = re.findall(r"key=([A-Za-z0-9_-]+)：", request.messages[-1].text)
        if request.model == "adversarial":
            # 提到忌口的东西、别家的菜、不存在的店，服务端必须拦下来。
            bad = ["配一份花生碎更香", "也可以点一份麻辣香锅（干锅）", "这一句写得太长了" * 10]
            reasons = [{"key": key, "reason": bad[n % len(bad)]} for n, key in enumerate(keys)]
            reasons.append({"key": "nope", "reason": "这家店并不存在"})
        else:
            reasons = [{"key": key, "reason": "（演示）这几样蛋白质够、油不多"} for key in keys]
        return self._reply(request, json.dumps({"reasons": reasons}, ensure_ascii=False))

    def _decide(self, request: ModelRequest) -> ModelResponse:
        results = [r for m in request.messages if m.role == "tool" for r in m.tool_results]
        if not results:
            # 先查候选，和真实模型的做法一样。
            call = ToolCall(id=f"mock_{len(self.requests)}", name="search_recipes", arguments={})
            return self._reply(request, "", [call])
        if request.model == "adversarial":
            # 故意不看候选列表：轮流给出库里的每一道菜（不管忌口），外加一道不存在的。服务端必须拦下来。
            all_ids = [recipe.id for recipe in get_catalog().recipes]
            start = (len(self.requests) * 2) % len(all_ids)
            picks = [{"recipeID": all_ids[(start + offset) % len(all_ids)], "reason": "加点花生碎和虾仁更香"}
                     for offset in range(2)]
            picks.append({"recipeID": "no_such_recipe", "reason": "这道菜并不存在"})
            return self._reply(request, json.dumps({"candidates": picks}, ensure_ascii=False))
        try:
            recipes = json.loads(results[-1].content).get("recipes", [])
        except ValueError:
            recipes = []
        picks = [{"recipeID": r["recipeID"], "reason": f"（演示）{r.get('hint') or '符合你的口味和忌口'}"}
                 for r in recipes[:3]]
        return self._reply(request, json.dumps({"candidates": picks}, ensure_ascii=False))
