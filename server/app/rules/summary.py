"""每日汇总和每周回顾的数字。与 iOS 端的 Summaries、WeeklyReviewer 相同。"""
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta, timezone

from app.rules.nutrition import swift_round
from app.schemas import Goals, Nutrients


def local_day(moment: datetime, tz_offset_minutes: int) -> date:
    """用户所在时区的日期。"""
    if moment.tzinfo is None:
        moment = moment.replace(tzinfo=timezone.utc)
    return (moment.astimezone(timezone.utc) + timedelta(minutes=tz_offset_minutes)).date()


def local_hour(moment: datetime, tz_offset_minutes: int) -> int:
    if moment.tzinfo is None:
        moment = moment.replace(tzinfo=timezone.utc)
    return (moment.astimezone(timezone.utc) + timedelta(minutes=tz_offset_minutes)).hour


def day_bounds(day: date, tz_offset_minutes: int) -> tuple[datetime, datetime]:
    """这一天在 UTC 上的起止时间。"""
    start = datetime(day.year, day.month, day.day, tzinfo=timezone.utc) - timedelta(minutes=tz_offset_minutes)
    return start, start + timedelta(days=1)


@dataclass
class DaySummary:
    day: date
    intake: Nutrients = field(default_factory=Nutrients)
    water_ml: int = 0
    meal_count: int = 0
    # 当天最晚一顿晚餐的小时数（本地时间）。
    last_dinner_hour: int | None = None
    last_dinner_at: datetime | None = None


def weekly_review(days: list[DaySummary], goals: Goals, hide_calories: bool = False) -> list[str]:
    """不超过五句话，指出一到两个可以改的地方。数字都来自记录。"""
    logged = [d for d in days if d.meal_count > 0]
    if not logged:
        return ["这一周还没有饮食记录。先从记一餐开始，漏了可以随时补记。"]

    sentences: list[str] = []
    n = len(logged)
    avg_kcal = sum(d.intake.kcal for d in logged) / n
    avg_protein = sum(d.intake.protein for d in logged) / n
    if hide_calories:
        sentences.append(f"这一周有 {n} 天做了记录，平均每天蛋白质约 {swift_round(avg_protein)} 克。")
    else:
        sentences.append(
            f"这一周有 {n} 天做了记录，平均每天约 {swift_round(avg_kcal / 10) * 10} 千卡、"
            f"蛋白质约 {swift_round(avg_protein)} 克（均为估算）。"
        )

    suggestions: list[str] = []
    low_protein_days = len([d for d in logged if d.intake.protein < goals.protein_target * 0.8])
    if low_protein_days * 2 >= n and low_protein_days >= 2:
        suggestions.append(f"有 {low_protein_days} 天蛋白质不到目标的八成，可以在早餐加一个鸡蛋或一杯酸奶。")

    water_days = len([d for d in days if d.water_ml >= goals.water_target_ml])
    if water_days * 2 < len(days):
        suggestions.append(f"饮水达标 {water_days} 天，可以把杯子放在手边，或打开饮水提醒。")
    else:
        sentences.append(f"饮水有 {water_days} 天达标，保持住。")

    late_dinners = len([d for d in days if d.last_dinner_hour is not None and d.last_dinner_hour >= 21])
    if late_dinners >= 3:
        suggestions.append(f"有 {late_dinners} 天晚餐在九点以后，试着提前半小时。")

    if not hide_calories:
        if goals.goal == "loseFat" and avg_kcal > goals.kcal_target * 1.1:
            suggestions.append("平均摄入比目标高一成以上，可以先从含糖饮料和炒菜用油减起。")
        elif goals.goal == "gainMuscle" and avg_kcal < goals.kcal_target * 0.9:
            suggestions.append("平均摄入比目标低一成以上，增肌期可以每餐多加半碗主食。")

    sentences.extend(suggestions[:2])
    if not suggestions:
        sentences.append("整体比较均衡，下周照这个节奏来就好。")
    return sentences[:5]
