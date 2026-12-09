# 后端服务

Python 3.12 + FastAPI。负责四件事：登录和多设备同步、调用模型的四个任务（今天吃什么、做菜问答、拍照识别、每周回顾）、模型网关、后台的路由表和用量报表。

模型只负责挑选和措辞。过敏和忌口由代码逐项复核，营养数值由食物成分表计算，都不取模型的输出。

## 目录

```
app/
  api/        接口：auth、data（画像、记录、同步）、agent（四个模型任务）、system（配置、后台）
  agent/      四个任务的提示词、工具和输出校验；loop.py 是与提供方无关的工具调用循环
  gateway/    模型网关：路由表、超时与降级、输出校验与重试、调用日志、每日限额；adapters/ 是各提供方的适配
  rules/      规则引擎：忌口检查、营养计算、候选排序（与 iOS 端 NutritionCore 同一套逻辑）
  providers/  第三方：Apple / Google 登录的令牌校验、Apple 授权的换取与撤销、发验证码邮件
  db/         表结构、会话和结构版本（migrations/，Alembic）
  data/       食物成分表和食谱，由 scripts/export_seed.py 从 iOS 端的种子数据导出
tests/        接口、网关和规则的测试
../evals/     决策评测：50 份画像 × 20 个场景，忌口违规数必须为 0
../deploy/    Dockerfile、docker-compose、两个地区的环境变量样例
```

## 跑起来

什么都不配置也能跑：SQLite 加内置的演示模型（`mock`），不需要任何密钥。演示模型按规则引擎的排序挑选，App 上会标成“演示模型生成”。

```bash
cd server && python -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
```

```bash
cd server && .venv/bin/uvicorn app.main:app --reload
```

接口文档在 `http://127.0.0.1:8000/docs`。测试和评测：

```bash
cd server && .venv/bin/pytest -q
```

```bash
PYTHONPATH=server server/.venv/bin/python evals/decide_eval.py
```

这些在 GitHub Actions（`.github/workflows/server.yml`）上每次推送都会跑，另外还会构建镜像并启动一次。

让 iOS App 连本机的后端（Debug 构建）：在 Xcode 的 scheme 里加启动参数 `-apiBaseURL http://127.0.0.1:8000`。正式构建在 `ios/Config/*.xcconfig` 里填 `API_HOST`（只填主机名，App 用 HTTPS 访问）。

## 配置

环境变量都以 `NUO_` 开头，完整的样例见 `.env.example` 和 `../deploy/*.env.example`。

| 变量 | 作用 |
| --- | --- |
| `NUO_REGION` | `global` 或 `cn`。国内版不注册海外的模型提供方，也不提供 Google 登录 |
| `NUO_ENVIRONMENT` | `prod` 时必须设置 `NUO_JWT_SECRET` 和发信服务 |
| `NUO_DATABASE_URL` | 默认 SQLite；正式环境用 `postgresql+psycopg://…`（另装 `requirements-postgres.txt`） |
| `NUO_JWT_SECRET` | 签发访问令牌的密钥 |
| `NUO_ADMIN_TOKEN` | 后台接口的令牌；不设置时后台接口不开放 |
| `ANTHROPIC_API_KEY` | 设置后注册 Claude（仅国际版） |
| `NUO_OPENAI_COMPAT_PROVIDERS` | 兼容 OpenAI 接口的平台：地址、密钥所在的环境变量、允许的地区 |
| `NUO_ALLOW_MOCK_MODELS` | 是否注册内置的演示模型；正式环境设为 `false` |
| `NUO_DAILY_LIMITS` | 各套餐每个账户每天的模型请求数，所有任务合并计数 |
| `NUO_DAILY_BUDGET_USD` | 全体用户每天的模型费用上限；到了之后所有人改用规则版本，并打一条 `NUO_BUDGET_EXCEEDED` 错误日志。0 表示不设上限 |
| `NUO_GUEST_SIGNUPS_PER_IP_HOUR` | 同一个网络每小时最多新建的游客账号数（网络地址只存哈希） |
| `NUO_MIN_APP_VERSION`、`NUO_APP_STORE_URL` | 低于这个版本的 App 提示更新，以及更新时打开的地址 |
| `NUO_GOOGLE_MAPS_KEY` | Google 地图 Places API 的密钥（Secret Manager 里的 `google-maps-key`）。留空时出去吃只能用苹果地图 |
| `NUO_GOOGLE_PLACES_PER_USER_DAY`、`NUO_GOOGLE_PLACES_PER_DAY` | 每个账户、全体用户每天最多用 Google 找几次店，默认 3 和 100。Google 那边另有每天 100 次的配额兜底 |
| `NUO_IAP_BUNDLE_ID`、`NUO_IAP_PRODUCTS` | 订阅（Nuo Pro）的包名和商品编号。包名留空时用 `NUO_APPLE_AUDIENCES` 的第一个；两者都没有时不开放订阅 |
| `NUO_APPLE_APP_ID` | App 在 App Store Connect 里的 Apple ID（数字）。正式上架后的购买要核对它；为 0 时只接受沙盒购买（TestFlight 和审核） |
| `NUO_PLACE_RATINGS_PER_USER_DAY`、`NUO_PLACE_REPORTS_PER_USER_DAY`、`NUO_PLACE_RATING_MIN_COUNT` | 每个账户每天新评几家、举报几次，以及公开平均分要求的人数（默认 20、20、5） |
| `NUO_APPLE_SIGNIN` | 通过 Apple 登录的密钥（JSON：`team_id`、`key_id`、`private_key`）。有它才会在删除账户时撤销 Apple 授权 |
| `NUO_APPLE_AUDIENCES` | Apple 登录的受众，即 App 的包名 |
| `NUO_SMTP_*`、`NUO_EMAIL_FROM` | 发邮箱验证码的服务 |

密钥只放在服务器的环境变量里，不进仓库，也不进 App。

## 模型网关

所有模型调用都从 `gateway.Gateway.complete` 走，业务代码里不出现模型名。

- **路由表**（表 `model_routes`）：`(任务, 套餐) → 主模型、备用模型、参数、是否启用`，模型写成 `提供方:模型名`。改动立即生效，不用重启。
- 主模型超时或出错时换备用模型；输出不符合约定的 JSON 结构时重试一次。
- 每次调用记一行 `model_calls`：任务、模型、token 数、耗时、成本、是否成功。
- 每个账户每天有请求上限。“今天吃什么”超限时改由规则给出，其余任务返回 429。
- 固定的系统提示放在最前面，便于提供方缓存。

数据库是空的时候，第一次启动会写入默认路由：

| 有哪些提供方 | 默认路由 |
| --- | --- |
| 设置了 `ANTHROPIC_API_KEY` | 常规任务用 `claude-haiku-5-5`；付费用户的推荐和每周回顾用 `claude-opus-5-5`，推荐以 haiku 为备用。每周回顾默认只对付费用户启用 |
| 只有演示模型 | 全部任务用 `mock:default` |
| 只有兼容接口的平台 | 不写入，模型名由你在后台填 |

查看和修改路由：

```bash
curl -H "X-Admin-Token: $NUO_ADMIN_TOKEN" http://127.0.0.1:8000/admin/model-routes
```

```bash
curl -X PUT -H "X-Admin-Token: $NUO_ADMIN_TOKEN" -H 'Content-Type: application/json' http://127.0.0.1:8000/admin/model-routes -d '{"routes":[{"task":"decide","plan":"free","primary":"anthropic:claude-haiku-5-5","fallback":null,"params":{},"enabled":true}]}'
```

用量和成本：

```bash
curl -H "X-Admin-Token: $NUO_ADMIN_TOKEN" "http://127.0.0.1:8000/admin/usage?days=7"
```

## 接口一览

| 接口 | 说明 |
| --- | --- |
| `POST /auth/guest`、`/auth/apple`、`/auth/google`、`/auth/email/start`、`/auth/email/verify`、`/auth/refresh`、`/auth/logout` | 登录。游客带着游客令牌登录时，云端的游客数据清除，本机数据由同步并入账户 |
| `DELETE /account` | 删除账户和云端的全部数据 |
| `GET/PUT /profile`、`POST/DELETE /meals`、`/water`、`POST /feedback`、`GET /timeline` | 画像和记录 |
| `POST /sync` | 多设备同步：按修改时间后写的为准，带删除标记；健康信息只有在单独同意后才保存 |
| `POST /decide` | 今天吃什么。默认按事件流（SSE）逐个返回方案；`Accept: application/json` 时一次返回 |
| `POST /cook/ask` | 做菜途中的提问 |
| `POST /meals/photo` | 拍照识别，返回待确认的卡片。照片不保存 |
| `GET /insights/weekly` | 每周回顾 |
| `GET /config` | App 启动时取的功能开关和限额 |
| `POST /places/nearby` | 出去吃：用 Google 地图找附近的店。位置取整到约 100 米，结果原样转回，不保存、不写日志 |
| `POST /places/ratings/lookup`、`PUT/DELETE /places/ratings/{来源}/{店铺编号}`、`GET /places/ratings/mine` | 店铺评分：只存店铺编号、星级和固定标签。平均分只算 Apple 登录用户，满 5 人才公开 |
| `POST /places/reports` | “这家店的信息有问题” |
| `POST /eatout/reasons` | 给 App 选好的店各写一句理由。只收菜系、距离和菜式编号，菜式先按忌口复查 |
| `GET/PUT /admin/model-routes`、`GET /admin/usage`、`GET /admin/retention` | 后台：路由表、用量与成本、按建账户日期分批的次日和次周留存 |
| `POST /subscriptions/verify`、`GET /subscriptions` | 订阅：App 买完或恢复购买后交来 App Store 签名的交易，按随代码附带的 Apple 根证书验证后记下到期时间。订阅中的账户按 `paid` 的限额和路由 |
| `POST /appstore/notifications` | App Store 服务器通知（第 2 版）：续期、到期、退款。地址填在 App Store Connect 的 App 信息里 |
| `GET /admin/place-reports`、`POST /admin/users/{编号}/void-ratings` | 后台：被举报的店；作废一个账户的全部评分 |

## 数据库结构的版本

表结构由 Alembic 管理，版本在 `app/db/migrations/versions/`。服务启动时自动升级到最新版本；多个实例同时启动时用 PostgreSQL 的锁保证只有一个在升级。接入版本管理之前建的库没有版本记录，启动时先登记为 `0001` 再升级。

改了 `app/db/models.py` 之后要加一个新版本，`tests/test_migrations.py` 会检查升级后的结构和模型是否一致：

```bash
python -m app.db.migrate revision "说明"   # 生成草稿，要人工检查
```

## 部署

```bash
cp deploy/global.env.example deploy/.env
```

填好 `deploy/.env` 后：

```bash
docker compose -f deploy/docker-compose.yml --env-file deploy/.env up -d --build
```

对外提供服务时前面要放一层 HTTPS 反向代理。国内版用 `deploy/cn.env.example`，部署在境内。

### Cloud Run

`deploy/cloudrun/` 里是部署到 Google Cloud Run 的配置：镜像在 Cloud Build 上构建，密钥放在 Secret Manager，数据库用外部的 PostgreSQL（连接串可以直接用托管数据库给的 `postgresql://…` 格式）。

项目里要先有这些（只需建一次）：

- 开通 Cloud Run、Cloud Build、Artifact Registry、Secret Manager。
- Artifact Registry 的 Docker 仓库 `nuo`，和部署在同一个地区。
- 服务账号 `nuo-api`（能读下面四个密钥）和 `nuo-build`（能读 Cloud Build 的源码桶、往 `nuo` 仓库推镜像、写日志）。
- 密钥 `nuo-jwt-secret`、`nuo-admin-token`、`nuo-database-url`、`anthropic-api-key`。

之后每次部署：

```bash
PROJECT=<项目编号> deploy/cloudrun/deploy.sh
```

第一次启动时会按当时配置好的模型写入路由表，所以模型密钥要在第一次部署之前就存好。没有配置发信服务时，邮箱登录不开放，只有 Apple 登录和游客模式。

**撤销 Apple 授权（审核条款 5.1.1(v)）。** 在开发者账号的 Keys 里建一个启用了 Sign in with Apple 的密钥，下载 `.p8` 文件，再把它和团队编号、密钥编号一起存成密钥 `nuo-apple-signin`（文件内容不经过聊天或终端输出）：

```bash
python3 -c 'import json,sys; print(json.dumps({"team_id": sys.argv[1], "key_id": sys.argv[2], "private_key": open(sys.argv[3]).read()}))' \
  <团队编号> <密钥编号> <下载的 .p8 文件> | gcloud secrets create nuo-apple-signin --project <项目编号> --data-file=-
gcloud secrets add-iam-policy-binding nuo-apple-signin --project <项目编号> \
  --member serviceAccount:nuo-api@<项目编号>.iam.gserviceaccount.com --role roles/secretmanager.secretAccessor
```

存好后重新部署即可。没有这个密钥时登录和删除账户照常工作，只是不会向 Apple 撤销授权。

## 还没做

- 食谱的向量检索：食谱库还小，现在由规则引擎先筛出候选再交给模型。
- 每周回顾的离线批量生成：现在是用户打开时生成。
- 订阅的宽限期和账单重试期：现在按交易的到期时间算，扣款失败的那几天不算订阅中。
