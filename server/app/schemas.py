"""接口上的数据结构。

字段名与 iOS 端 NutritionCore 里的属性名一一对应（例如 foodID、heightCM），
这样 App 可以直接用自己的 Codable 类型收发，不需要再写一层转换。
"""
import re
from datetime import datetime, timezone
from typing import Annotated, Generic, Literal, TypeVar
from uuid import UUID

from pydantic import AfterValidator, BaseModel, ConfigDict, Field, PlainSerializer
from pydantic.alias_generators import to_camel

_SUFFIXES = (("Ids", "IDs"), ("Id", "ID"), ("Cm", "CM"), ("Kg", "KG"), ("Ml", "ML"), ("Ms", "MS"), ("Usd", "USD"),
             ("Qa", "QA"), ("Url", "URL"))


def swift_name(name: str) -> str:
    """snake_case → Swift 属性名：food_id → foodID，height_cm → heightCM。"""
    camel = to_camel(name)
    for suffix, replacement in _SUFFIXES:
        if camel.endswith(suffix) and len(camel) > len(suffix):
            return camel[: -len(suffix)] + replacement
    return camel


def iso_seconds(value: datetime) -> str:
    """iOS 的 ISO8601 解码不接受小数秒，统一输出到秒、带 Z。"""
    if value.tzinfo is None:
        value = value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def _aware(value: datetime) -> datetime:
    return value.replace(tzinfo=timezone.utc) if value.tzinfo is None else value


Timestamp = Annotated[
    datetime,
    AfterValidator(_aware),
    PlainSerializer(iso_seconds, return_type=str, when_used="json"),
]


class ApiModel(BaseModel):
    model_config = ConfigDict(alias_generator=swift_name, populate_by_name=True, extra="ignore")


# ---------- 枚举，取值与 iOS 端一致 ----------

FoodTag = Literal[
    "peanut", "treeNut", "shellfish", "fish", "egg", "dairy", "gluten", "soy", "sesame",
    "pork", "beef", "lamb", "poultry", "offal", "alcohol", "cilantro", "spicy",
]
Allergen = Literal["peanut", "treeNut", "shellfish", "fish", "egg", "dairy", "gluten", "soy", "sesame"]
DietRule = Literal["vegetarian", "vegan", "noPorkNoAlcohol", "noPork", "noBeef", "noLamb", "noAlcohol"]
Cuisine = Literal["home", "sichuan", "cantonese", "northern", "western", "japanese"]
GoalKind = Literal["loseFat", "gainMuscle", "maintain", "eatHealthy"]
Sex = Literal["male", "female"]
ActivityLevel = Literal["sedentary", "light", "moderate", "active"]
Equipment = Literal["wok", "pot", "steamer", "riceCooker", "oven", "airFryer", "microwave"]
MealType = Literal["breakfast", "lunch", "dinner", "snack"]
MealSource = Literal["photo", "manual", "recipe"]
CookingMethod = Literal["asIs", "boiled", "stirFried", "panFried", "braised", "deepFried"]
OilLevel = Literal["light", "normal", "heavy"]
DrinkType = Literal["water", "tea", "coffee", "sugary"]
BodyState = Literal["tired", "postWorkout", "upsetStomach", "cold", "lateNight", "afterDrinking", "noAppetite", "treat"]
FeedbackAction = Literal["adopted", "skipped", "disliked", "liked"]


# ---------- 画像 ----------

class HardConstraints(ApiModel):
    allergens: list[Allergen] = []
    diet_rules: list[DietRule] = []
    avoided_tags: list[FoodTag] = []
    avoided_food_ids: list[str] = []

    @property
    def is_empty(self) -> bool:
        return not (self.allergens or self.diet_rules or self.avoided_tags or self.avoided_food_ids)


class TastePreferences(ApiModel):
    spicy: int = Field(default=1, ge=0, le=3)
    richness: int = Field(default=1, ge=0, le=2)
    liked_cuisines: list[Cuisine] = []
    liked_recipe_ids: list[str] = []
    disliked_recipe_ids: list[str] = []


class Goals(ApiModel):
    goal: GoalKind = "eatHealthy"
    kcal_target: int = Field(default=2000, ge=500, le=10000)
    protein_target: int = Field(default=65, ge=5, le=600)
    water_target_ml: int = Field(default=1500, ge=100, le=10000)
    is_custom: bool = False


class BodyInfo(ApiModel):
    sex: Sex | None = None
    age: int | None = Field(default=None, ge=1, le=150)
    height_cm: float | None = Field(default=None, ge=30, le=300)
    weight_kg: float | None = Field(default=None, ge=1, le=1000)
    activity: ActivityLevel = "light"


class Kitchen(ApiModel):
    # 1 新手，2 会做家常菜，3 熟练。与 iOS 端一致。
    skill: int = Field(default=1, ge=1, le=3)
    equipment: list[Equipment] = []


class Profile(ApiModel):
    constraints: HardConstraints = HardConstraints()
    taste: TastePreferences = TastePreferences()
    goals: Goals = Goals()
    body: BodyInfo = BodyInfo()
    kitchen: Kitchen = Kitchen()
    onboarding_done: bool = False


# ---------- 营养 ----------

class Nutrients(ApiModel):
    kcal: float = 0
    protein: float = 0
    fat: float = 0
    carbs: float = 0

    def plus(self, other: "Nutrients") -> "Nutrients":
        return Nutrients(kcal=self.kcal + other.kcal, protein=self.protein + other.protein,
                         fat=self.fat + other.fat, carbs=self.carbs + other.carbs)

    def scaled(self, k: float) -> "Nutrients":
        return Nutrients(kcal=self.kcal * k, protein=self.protein * k, fat=self.fat * k, carbs=self.carbs * k)


# ---------- 记录 ----------

class MealItem(ApiModel):
    id: UUID
    food_id: str = Field(max_length=64)
    name: str = Field(max_length=255)
    # 范围放得宽：一条写错的记录不应该卡住整个同步。
    grams: float = Field(ge=0, le=100_000)
    method: CookingMethod = "asIs"
    oil_level: OilLevel = "normal"
    confidence: float | None = None
    user_edited: bool = False


class Meal(ApiModel):
    id: UUID
    date: Timestamp
    meal_type: MealType
    source: MealSource
    photo_file: str | None = Field(default=None, max_length=255)
    recipe_id: str | None = Field(default=None, max_length=64)
    title: str = Field(default="", max_length=255)
    items: list[MealItem] = Field(default=[], max_length=60)


class Water(ApiModel):
    id: UUID
    date: Timestamp
    ml: int = Field(ge=1, le=20_000)
    drink: DrinkType = "water"


class Weight(ApiModel):
    id: UUID
    date: Timestamp
    kg: float = Field(gt=0, le=1000)
    from_health: bool = False


class StateRecord(ApiModel):
    id: UUID
    date: Timestamp
    states: list[BodyState] = []


class Candidate(ApiModel):
    recipe_id: str
    name: str
    reason: str
    nutrients: Nutrients
    minutes: int
    score: float = 0


class RecommendationRecord(ApiModel):
    id: UUID
    date: Timestamp
    meal_type: MealType
    candidates: list[Candidate] = Field(default=[], max_length=12)
    engine: str = Field(max_length=128)


class FeedbackRecord(ApiModel):
    id: UUID
    date: Timestamp
    recommendation_id: UUID | None = None
    recipe_id: str = Field(max_length=64)
    action: FeedbackAction
    reason: str | None = Field(default=None, max_length=255)


class ConsentRecord(ApiModel):
    id: UUID
    date: Timestamp
    item: str = Field(max_length=64)
    version: str = Field(max_length=32)
    granted: bool


# ---------- 同步 ----------

T = TypeVar("T")


class Change(ApiModel, Generic[T]):
    """一条变更。deleted 为真时 value 可以为空。"""

    id: UUID
    updated_at: Timestamp
    deleted: bool = False
    value: T | None = None


class ChangeSet(ApiModel):
    meals: list[Change[Meal]] = Field(default=[], max_length=1000)
    waters: list[Change[Water]] = Field(default=[], max_length=2000)
    weights: list[Change[Weight]] = Field(default=[], max_length=1000)
    states: list[Change[StateRecord]] = Field(default=[], max_length=1000)
    recommendations: list[Change[RecommendationRecord]] = Field(default=[], max_length=500)
    feedback: list[Change[FeedbackRecord]] = Field(default=[], max_length=1000)
    consents: list[Change[ConsentRecord]] = Field(default=[], max_length=200)


class ProfileEnvelope(ApiModel):
    value: Profile
    updated_at: Timestamp


class SyncRequest(ApiModel):
    since: int = Field(default=0, ge=0)
    changes: ChangeSet = ChangeSet()
    profile: ProfileEnvelope | None = None


class SyncResponse(ApiModel):
    cursor: int
    changes: ChangeSet
    profile: ProfileEnvelope | None = None
    # 还有没取完的变更时为真，客户端带着新的 cursor 再取一次。
    more: bool = False


_SENTENCE_END = re.compile(r"[。！？!?]")


def sentence_count(text: str) -> int:
    return len([part for part in _SENTENCE_END.split(text) if part.strip()])
