"""服务端配置。全部来自环境变量（前缀 NUO_），不写在代码里。"""
import secrets
from functools import lru_cache
from typing import Literal

from pydantic_settings import BaseSettings, SettingsConfigDict

# 任务类型。业务代码只用这些名字，具体模型只出现在路由表里。
TASK_DECIDE = "decide"
TASK_COOK_QA = "cook_qa"
TASK_VISION_FOOD = "vision_food"
TASK_WEEKLY_REVIEW = "weekly_review"
TASKS = (TASK_DECIDE, TASK_COOK_QA, TASK_VISION_FOOD, TASK_WEEKLY_REVIEW)

PLANS = ("guest", "free", "paid")
CONSENT_VERSION = "2026-12"
CONSENT_HEALTH = "health_data"


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="NUO_", env_file=".env", extra="ignore")

    # global 或 cn。国内区域不注册海外模型，海外区域不调用国内接口。
    region: Literal["global", "cn"] = "global"
    environment: Literal["dev", "prod"] = "dev"
    database_url: str = "sqlite:///./nuo.db"

    # 签发访问令牌的密钥。生产环境必须设置；开发环境留空时每次启动随机生成。
    jwt_secret: str = ""
    access_token_minutes: int = 30
    refresh_token_days: int = 60

    # 游客：本机匿名标识换取受限的令牌，登录后并入账户。
    allow_guest: bool = True
    # Apple 登录的受众是 App 的包名；Google 登录的受众是 OAuth 客户端编号。
    apple_audiences: list[str] = []
    google_audiences: list[str] = []

    # 后台接口的令牌。留空时后台接口不开放。
    admin_token: str = ""

    # 每个账户每天可以发起的模型请求数，所有任务合并计数。paid 是订阅中的账户。
    daily_limits: dict[str, int] = {"guest": 1, "free": 1, "paid": 50}
    # 全体用户每天（UTC）的模型费用上限，美元。到了之后所有人改用规则版本，直到第二天。0 表示不设上限。
    daily_budget_usd: float = 0
    # 同一个网络地址每小时最多新建多少个游客账号。0 表示不限。
    guest_signups_per_ip_hour: int = 30

    # App 的最低可用版本，例如 "1.0.0"。低于它的 App 会提示更新；留空表示不检查。
    min_app_version: str = ""
    # 提示更新时打开的商店地址。
    app_store_url: str = ""

    # 通过 Apple 登录的密钥，JSON：{"team_id": "...", "key_id": "...", "private_key": "-----BEGIN PRIVATE KEY-----..."}。
    # 配置后，登录时用授权码换取刷新令牌，删除账户时向 Apple 撤销授权。没有配置时跳过这两步。
    apple_signin: dict[str, str] = {}

    # Google 地图找店（Places API）的密钥，只放在服务端。留空时只能用苹果地图。
    google_maps_key: str = ""
    # 每个账户每天、全体用户每天最多用 Google 找几次店。超过时 App 改用苹果地图。
    google_places_per_user_day: int = 3
    google_places_per_day: int = 100
    # 支持页面和隐私政策上公布的联系邮箱。留空时只写“在 App 里反馈”。
    support_email: str = ""
    # 每个账户每天最多提交几条意见反馈。
    feedback_per_user_day: int = 10

    # 每个账户每天最多给几家店评分（修改已有的评分不算）、举报几次。
    place_ratings_per_user_day: int = 20
    place_reports_per_user_day: int = 20
    # 一家店有这么多个 Apple 登录用户评过分，才公开平均分。
    place_rating_min_count: int = 5

    # App Store 订阅。包名留空时用 apple_audiences 的第一个；两者都没有时不开放订阅。
    iap_bundle_id: str = ""
    # App 在 App Store Connect 里的 Apple ID（一串数字）。正式上架后的购买要核对它；留空时只接受沙盒购买。
    apple_app_id: int = 0
    # 可以订阅的商品编号。
    iap_products: list[str] = ["app.nutritionagent.global.pro.monthly", "app.nutritionagent.global.pro.yearly"]
    # 验证凭证时联网查询 Apple 证书的吊销状态。
    iap_online_checks: bool = True

    # 没有配置任何模型密钥时，用内置的演示模型跑通流程。生产环境应关闭。
    allow_mock_models: bool = True
    # 兼容 OpenAI 接口的平台，例如 {"deepseek": {"base_url": "...", "api_key_env": "DEEPSEEK_API_KEY"}}
    openai_compat_providers: dict[str, dict] = {}
    # 每百万 token 的价格（美元），{"提供方:模型名": [输入, 输出]}，用于成本统计。
    model_prices: dict[str, list[float]] = {}
    model_timeout_seconds: float = 40

    max_photo_bytes: int = 5_000_000

    smtp_host: str = ""
    smtp_port: int = 587
    smtp_user: str = ""
    smtp_password: str = ""
    email_from: str = ""
    email_code_minutes: int = 10

    def resolved_jwt_secret(self) -> str:
        if self.jwt_secret:
            return self.jwt_secret
        if self.environment == "prod":
            raise RuntimeError("生产环境必须设置 NUO_JWT_SECRET")
        return _dev_secret()


@lru_cache
def _dev_secret() -> str:
    return secrets.token_urlsafe(48)


@lru_cache
def get_settings() -> Settings:
    return Settings()
