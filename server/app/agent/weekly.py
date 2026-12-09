"""每周回顾。数字由代码从记录里算出；模型只负责把它们写成一段话，不能改动数字。"""
import re
from dataclasses import dataclass
from datetime import date, timedelta

from sqlalchemy.orm import Session

from app import records
from app import schemas as s
from app.agent import prompts
from app.agent.loop import run_agent
from app.config import TASK_WEEKLY_REVIEW
from app.db import models as m
from app.gateway.gateway import Gateway
from app.gateway.types import ModelError, TaskUnavailable
from app.rules.catalog import Catalog
from app.rules.constraints import violations_for_foods, violations_in_text
from app.rules.summary import weekly_review

# 蛋白质不够时建议加的东西；按顺序取用户可以吃的。
PROTEIN_ADDITIONS = (("egg", "一个鸡蛋"), ("yogurt", "一杯酸奶"), ("soy_milk", "一杯豆浆"), ("tofu_firm", "一块豆腐"))
_DEFAULT_ADDITION = "可以在早餐加一个鸡蛋或一杯酸奶"
_NUMBER = re.compile(r"\d+(?:\.\d+)?")


class WeeklyOutput(s.ApiModel):
    sentences: list[str]


@dataclass
class WeeklyOutcome:
    sentences: list[str]
    engine: str
    ai_generated: bool


def rule_sentences(db: Session, user_id: str, profile: s.Profile, today: date, tz_offset_minutes: int,
                   hide_calories: bool, catalog: Catalog) -> list[str]:
    days = records.day_summaries(db, user_id, today - timedelta(days=6), today, tz_offset_minutes)
    sentences = weekly_review(days, profile.goals, hide_calories)
    # 建议里的食物也要过忌口：对鸡蛋过敏的人不能建议加鸡蛋。
    options = [label for food_id, label in PROTEIN_ADDITIONS
               if not violations_for_foods([food_id], profile.constraints, catalog)]
    addition = "可以在早餐加" + "或".join(options[:2]) if options else "可以每餐多加一份你能吃的高蛋白食物"
    return [sentence.replace(_DEFAULT_ADDITION, addition) for sentence in sentences]


def run_weekly(gateway: Gateway, db: Session, user: m.User, profile: s.Profile, today: date,
               tz_offset_minutes: int, hide_calories: bool, catalog: Catalog) -> WeeklyOutcome:
    facts = rule_sentences(db, user.id, profile, today, tz_offset_minutes, hide_calories, catalog)
    fallback = WeeklyOutcome(facts, "rules", False)
    if len(facts) < 2 or not gateway.available(db, TASK_WEEKLY_REVIEW, user.tier):
        return fallback
    try:
        result = run_agent(gateway, db, task=TASK_WEEKLY_REVIEW, user=user, system=prompts.WEEKLY_REVIEW,
                           prompt="这一周的事实：\n" + "\n".join(f"- {fact}" for fact in facts),
                           output_model=WeeklyOutput)
    except (ModelError, TaskUnavailable):
        return fallback
    sentences = [text.strip() for text in (result.parsed.sentences if result.parsed else []) if text.strip()]
    text = "".join(sentences)
    allowed_numbers = set(_NUMBER.findall("".join(facts)))
    if (
        not sentences
        or len(sentences) > 5
        or s.sentence_count(text) > 5
        or not set(_NUMBER.findall(text)) <= allowed_numbers
        or violations_in_text(text, profile.constraints, catalog)
    ):
        # 超过五句、出现了记录里没有的数字、或提到了忌口的食物：用规则生成的版本。
        return fallback
    return WeeklyOutcome(sentences, result.model, True)
