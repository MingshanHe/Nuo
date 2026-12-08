#!/usr/bin/env python3
"""把 iOS 端内置的食物表和食谱库导出成 JSON，供服务端使用。

iOS 的 NutritionCore 包是这两份数据的唯一来源。改了 Swift 里的数据之后运行：

    python3 server/scripts/export_seed.py

加 --check 时只比较、不写文件；GitHub Actions 用它确认两边没有走样。
只用标准库。
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SWIFT = ROOT / "ios/Packages/NutritionCore/Sources/NutritionCore"
OUT = ROOT / "server/app/data"

STRING = r'"((?:[^"\\]|\\.)*)"'


def split_args(text: str) -> list[str]:
    """按顶层逗号切分参数，字符串和括号里的逗号不算。"""
    parts, depth, quoted, escaped, current = [], 0, False, False, ""
    for ch in text:
        if quoted:
            current += ch
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                quoted = False
            continue
        if ch == '"':
            quoted = True
            current += ch
        elif ch in "([":
            depth += 1
            current += ch
        elif ch in ")]":
            depth -= 1
            current += ch
        elif ch == "," and depth == 0:
            parts.append(current.strip())
            current = ""
        else:
            current += ch
    if current.strip():
        parts.append(current.strip())
    return parts


def unquote(token: str) -> str:
    match = re.fullmatch(STRING, token.strip())
    if not match:
        raise ValueError(f"不是字符串字面量：{token!r}")
    return match.group(1).replace('\\"', '"').replace("\\\\", "\\")


def number(token: str) -> float | int:
    value = float(token)
    return int(value) if value.is_integer() else value


def enum_list(token: str) -> list[str]:
    """[.a, .b] → ["a", "b"]"""
    token = token.strip()
    if not (token.startswith("[") and token.endswith("]")):
        raise ValueError(f"不是数组：{token!r}")
    inner = token[1:-1].strip()
    return [part.strip().lstrip(".") for part in split_args(inner)] if inner else []


def string_list(token: str) -> list[str]:
    token = token.strip()
    inner = token[1:-1].strip()
    return [unquote(part) for part in split_args(inner)] if inner else []


def matching(text: str, start: int, open_ch: str, close_ch: str) -> int:
    """返回与 text[start] 配对的右括号位置。"""
    depth, quoted, escaped = 0, False, False
    for index in range(start, len(text)):
        ch = text[index]
        if quoted:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                quoted = False
            continue
        if ch == '"':
            quoted = True
        elif ch == open_ch:
            depth += 1
        elif ch == close_ch:
            depth -= 1
            if depth == 0:
                return index
    raise ValueError("括号不配对")


def parse_foods() -> list[dict]:
    text = (SWIFT / "Foods.swift").read_text(encoding="utf-8")
    source = re.search(r'source: "([^"]+)"\)', text).group(1)
    foods = []
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith('f("'):
            continue
        end = matching(line, 1, "(", ")")
        args = split_args(line[2:end])
        foods.append({
            "id": unquote(args[0]),
            "name": unquote(args[1]),
            "category": args[2].lstrip("."),
            "kcal": number(args[3]),
            "protein": number(args[4]),
            "fat": number(args[5]),
            "carbs": number(args[6]),
            "tags": sorted(enum_list(args[7])) if len(args) > 7 else [],
            "aliases": string_list(args[8]) if len(args) > 8 else [],
            "source": source,
        })
    return foods


def labelled(block: str, label: str) -> str:
    """取出 `label: value` 里的 value（到下一个顶层逗号为止）。"""
    match = re.search(rf"\b{label}:\s*", block)
    if not match:
        raise ValueError(f"缺少字段 {label}")
    rest = block[match.end():]
    return split_args(rest)[0]


def parse_recipes() -> tuple[list[dict], dict[str, str]]:
    text = (SWIFT / "Recipes.swift").read_text(encoding="utf-8")
    main_meals = enum_list(re.search(r"mainMeals: Set<MealType> = (\[[^\]]*\])", text).group(1))

    hints_block = text[text.index("private static let hints"):]
    opening = hints_block.index("= [") + 2
    hints_block = hints_block[opening + 1: matching(hints_block, opening, "[", "]")]
    hints = {m.group(1): m.group(2) for m in re.finditer(rf"{STRING}:\s*{STRING}", hints_block)}

    recipes = []
    seed = text[text.index("public static let seed"):]
    for match in re.finditer(r"\bRecipe\(", seed):
        start = match.end() - 1
        block = seed[start + 1: matching(seed, start, "(", ")")]
        meal_types = labelled(block, "mealTypes")
        tip = labelled(block, "tip")
        ingredients = []
        for call in split_args(labelled(block, "ingredients")[1:-1]):
            args = split_args(call[call.index("(") + 1: -1])
            ingredients.append({
                "food_id": unquote(args[0]),
                "grams": number(args[1]),
                "note": unquote(args[2]) if len(args) > 2 else None,
            })
        steps = []
        for call in split_args(labelled(block, "steps")[1:-1]):
            args = split_args(call[call.index("(") + 1: -1])
            steps.append({"text": unquote(args[0]), "timer_seconds": int(args[1]) if len(args) > 1 else None})
        recipes.append({
            "id": unquote(labelled(block, "id")),
            "name": unquote(labelled(block, "name")),
            "emoji": unquote(labelled(block, "emoji")),
            "summary": unquote(labelled(block, "summary")),
            "cuisine": labelled(block, "cuisine").lstrip("."),
            "spicy": int(labelled(block, "spicy")),
            "richness": int(labelled(block, "richness")),
            "minutes": int(labelled(block, "minutes")),
            "difficulty": int(labelled(block, "difficulty")),
            "equipment": sorted(enum_list(labelled(block, "equipment"))),
            "meal_types": sorted(main_meals if meal_types == "mainMeals" else enum_list(meal_types)),
            "tags": sorted(enum_list(labelled(block, "tags"))),
            "ingredients": ingredients,
            "seasonings": unquote(labelled(block, "seasonings")),
            "steps": steps,
            "tip": None if tip == "nil" else unquote(tip),
        })
    return recipes, hints


def render(value) -> str:
    return json.dumps(value, ensure_ascii=False, indent=1, sort_keys=False) + "\n"


def main() -> int:
    foods = parse_foods()
    recipes, hints = parse_recipes()

    food_ids = {food["id"] for food in foods}
    problems = []
    if len(food_ids) != len(foods):
        problems.append("食物编号有重复")
    for recipe in recipes:
        for ingredient in recipe["ingredients"]:
            if ingredient["food_id"] not in food_ids:
                problems.append(f"食谱 {recipe['id']} 用到了成分表里没有的 {ingredient['food_id']}")
    if not foods or not recipes:
        problems.append("没有解析出数据")
    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 1

    files = {
        "foods.json": render(foods),
        "recipes.json": render(recipes),
        "substitutions.json": render(hints),
    }
    if "--check" in sys.argv:
        stale = [name for name, body in files.items()
                 if not (OUT / name).exists() or (OUT / name).read_text(encoding="utf-8") != body]
        if stale:
            print("以下文件和 iOS 端的数据不一致，请重新运行 export_seed.py：" + "、".join(stale), file=sys.stderr)
            return 1
        print(f"一致：{len(foods)} 种食物，{len(recipes)} 道食谱")
        return 0

    OUT.mkdir(parents=True, exist_ok=True)
    for name, body in files.items():
        (OUT / name).write_text(body, encoding="utf-8")
    print(f"已导出 {len(foods)} 种食物、{len(recipes)} 道食谱、{len(hints)} 条替换建议到 {OUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
