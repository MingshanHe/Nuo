"""拍照识别。

模型只负责认出食物和估计克数；热量和营养素由代码按成分表算出，并给出区间。
匹配不上成分表的食物交给用户选择。
"""
from functools import lru_cache

from sqlalchemy.orm import Session

from app import schemas as s
from app.agent import prompts
from app.agent.loop import run_agent
from app.config import TASK_VISION_FOOD
from app.db import models as m
from app.gateway.gateway import Gateway
from app.gateway.types import ImagePart
from app.rules.catalog import Catalog
from app.rules.constraints import violations_for_foods
from app.rules.nutrition import items_nutrients, kcal_range

# 名称对得上到这个程度才自动匹配，否则让用户选。
MATCH_THRESHOLD = 0.85
SUGGEST_THRESHOLD = 0.3
MAX_ITEMS = 12


class VisionItem(s.ApiModel):
    name: str
    grams: float
    method: s.CookingMethod
    confidence: float
    hidden_oil: bool


class VisionOutput(s.ApiModel):
    is_food: bool
    items: list[VisionItem]


class FoodOption(s.ApiModel):
    food_id: str
    name: str


class DraftItem(s.ApiModel):
    # 模型给出的名称。
    name: str
    # 对到成分表上的食物；对不上时为空，由用户从 alternatives 里选或自己搜索。
    food_id: str | None
    food_name: str | None
    grams: float
    method: s.CookingMethod
    oil_level: s.OilLevel = "normal"
    confidence: float
    alternatives: list[FoodOption] = []
    # 这样食物违反了用户的忌口时给出提示。
    warning: str | None = None


class PhotoDraft(s.ApiModel):
    """待确认的记录卡片。用户确认或修改后再写入记录。"""

    is_food: bool
    items: list[DraftItem]
    # 已匹配的食物合计，含默认计入的烹调用油。
    nutrients: s.Nutrients
    kcal_low: int
    kcal_high: int
    engine: str
    ai_generated: bool = True


@lru_cache
def system_prompt(catalog: Catalog) -> str:
    return prompts.VISION_FOOD_HEAD + "、".join(food.name for food in catalog.foods)


def detect_image(data: bytes) -> str | None:
    """按文件头判断图片类型。只接受 JPEG、PNG、WebP。"""
    if data[:3] == b"\xff\xd8\xff":
        return "image/jpeg"
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return "image/png"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "image/webp"
    return None


def build_draft(output: VisionOutput, profile: s.Profile, catalog: Catalog, engine: str) -> PhotoDraft:
    items: list[DraftItem] = []
    matched: list[s.MealItem] = []
    for index, raw in enumerate(output.items[:MAX_ITEMS] if output.is_food else []):
        grams = min(max(raw.grams, 1.0), 2000.0)
        confidence = min(max(raw.confidence, 0.0), 1.0)
        # 炒、煎、炸默认计入看不见的油，不按零计算；用户可以在卡片上改。
        method = raw.method
        matches = catalog.match_foods(raw.name)
        best = matches[0] if matches and matches[0].score >= MATCH_THRESHOLD else None
        alternatives = [FoodOption(food_id=match.food.id, name=match.food.name)
                        for match in matches if match.score >= SUGGEST_THRESHOLD and match is not best]
        warning = None
        if best is not None:
            found = violations_for_foods([best.food.id], profile.constraints, catalog)
            warning = found[0].reason if found else None
            matched.append(s.MealItem(id=f"00000000-0000-4000-8000-{index:012d}", food_id=best.food.id,
                                      name=best.food.name, grams=grams, method=method, confidence=confidence))
        items.append(DraftItem(
            name=raw.name.strip()[:60], food_id=best.food.id if best else None,
            food_name=best.food.name if best else None, grams=grams, method=method, confidence=confidence,
            alternatives=alternatives, warning=warning,
        ))
    nutrients = items_nutrients(matched, catalog)
    low, high = kcal_range(nutrients.kcal)
    return PhotoDraft(is_food=output.is_food and bool(items), items=items, nutrients=nutrients, kcal_low=low,
                      kcal_high=high, engine=engine)


def run_photo(gateway: Gateway, db: Session, user: m.User, image: ImagePart, profile: s.Profile,
              catalog: Catalog) -> PhotoDraft:
    result = run_agent(gateway, db, task=TASK_VISION_FOOD, user=user, system=system_prompt(catalog),
                       prompt="识别这张照片里的食物。", images=[image], output_model=VisionOutput)
    output = result.parsed if isinstance(result.parsed, VisionOutput) else VisionOutput(is_food=False, items=[])
    return build_draft(output, profile, catalog, result.model)

