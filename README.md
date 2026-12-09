# 饮食决策 Agent

一个 iOS 原生的个人饮食助手：用一份口味和忌口的画像，加上当下的身体状态和当天已经吃过的东西，回答“这顿吃什么”，并记录饮食、饮水和体重。

产品方案和开发规格见 Claude 文档《个性化饮食 Agent：市场调研与产品方案》。

## 现在有什么

- `ios/`：iOS 客户端。
- `server/`：后端服务（FastAPI）：登录与同步、模型网关、四个调用模型的任务。说明见 [server/README.md](server/README.md)。
- `evals/`：决策评测，50 份画像 × 20 个场景，忌口违规数必须为 0。
- `deploy/`：Dockerfile、docker-compose 和两个地区的环境变量样例。

App 是**本机优先**的：数据先写在设备上，再同步到后端。没有配置后端地址（`ios/Config/*.xcconfig` 里的 `API_HOST` 为空，仓库里现在就是空的）或连不上时，App 运行在本机模式，推荐由本机的规则引擎给出，不调用任何模型。

| 部分 | 状态 |
| --- | --- |
| 画像问答 | 12 步选项卡片，可跳过；健康信息单独同意，可撤回 |
| 今天吃什么 | 连上后端时由模型挑选和措辞、逐个返回，代码复核忌口；连不上或当天次数用完时由规则给出。可带原因换一批 |
| 做菜指导 | 按人数换算、替代食材、分步、计时、朗读；连上后端时可以在做菜途中提问 |
| 拍照记录 | 照片存本机。连上后端并且用户同意后，上传缩小的照片识别，返回可修改的卡片，用户确认后才记录；否则手动添加 |
| 手动记录 | 搜索食物、调份量和做法；炒、煎、炸按常见用量计入隐形油；热量显示区间 |
| 饮水记录 | 快捷记录、饮品类型、本地提醒、达标后停止 |
| 饮食轨迹 | 今日时间线、周和月趋势、体重曲线；每周回顾连上后端时由模型写（数字由代码算），否则由规则生成 |
| 账户与同步 | 游客模式、Apple 登录、邮箱验证码登录；多设备同步；删除账户同时清除云端数据。Apple 登录要有开发者账号才能在真机上用，未验证 |
| Apple 健康 | 写入饮食和饮水，读取体重和运动消耗（代码已写，未在真机上验证） |
| 后端的模型 | 没有配置密钥时用内置的演示模型（按规则排序挑选，界面标“演示模型生成”）；配置后在后台的路由表里选模型 |
| Google 登录 | 后端已支持，App 里还没有接 |
| 订阅、餐厅推荐 | 未开始 |

内置的食物成分表（114 种）和食谱（24 道）是起步用的示例数据，数值为约值。正式的食物成分数据源还没有定。

## 目录

```
ios/
  App/                入口、导航
  Features/           Onboarding、Decide、Cook、Log、Water、Timeline、Account
  Core/               本地存储（SwiftData）、网络与同步、HealthKit、通知、配置
  Config/             Global.xcconfig、CN.xcconfig：包名、后端地址、登录方式
  Packages/NutritionCore/
                      纯逻辑：画像、忌口规则、营养计算、食谱库、推荐引擎，以及它们的测试
  UITests/            走一遍主流程并截图；其中一个用例连着真实的后端
  project.yml         XcodeGen 工程描述
server/               后端服务，见 server/README.md
evals/                决策评测
deploy/               部署
.github/workflows/    ios.yml、server.yml
```

一套代码、两个构建目标：`NutritionAgentGlobal`（国际版）和 `NutritionAgentCN`（国内版）。后端按 `NUO_REGION` 分开部署：国内版不调用海外模型。

## 构建

构建、测试和截图都在 GitHub Actions 上跑，本机不需要装 Xcode。

`ios.yml`（改动了 `ios/` 或 `server/` 时）：

1. 跑 `NutritionCore` 的逻辑测试，其中一组是小型评测：约束组合 × 身体状态 × 餐次，忌口违规数必须为 0。
2. 用 XcodeGen 生成工程，在同一台机器上启动后端（SQLite + 演示模型）。
3. 构建国际版并在模拟器里跑界面测试，其中一个用例让 App 连着这个后端走完同步、推荐、做菜问答和每周回顾。
4. 构建国内版，把界面测试的截图作为 `screenshots` 产物上传。

`server.yml`（改动了 `server/`、`evals/` 或 `deploy/` 时）：跑后端的测试和决策评测，构建镜像并启动一次。

查看最近一次运行和下载截图：

```bash
gh run list --workflow ios.yml --limit 5
```

```bash
gh run download --name screenshots --dir screenshots
```

如果以后在装了 Xcode 的 Mac 上开发：

```bash
cd ios && xcodegen generate && open NutritionAgent.xcodeproj
```

### 发到 TestFlight

`testflight.yml` 只能手动触发：归档国际版、签名、上传到 TestFlight。需要 Apple 开发者账号，并且：

- 在 developer.apple.com 注册了包名 `app.nutritionagent.global`，在 App Store Connect 里建了对应的 App。
- 仓库的 Actions 密钥里有 `ASC_ISSUER_ID`、`ASC_KEY_ID`、`ASC_PRIVATE_KEY`（App Store Connect 的 API 密钥，角色要能管理证书）。

```bash
gh workflow run testflight.yml
```

连着后端打包（主机名，不带 `https://`）：

```bash
gh workflow run testflight.yml -f api_host=api.example.com
```

流水线机器上没有证书：每次运行用 API 密钥临时申请一张发布证书和一份描述文件，上传后立刻撤销，所以 Apple 可能会发证书相关的通知邮件。已经上传的构建不受影响。构建号取运行次数，自动递增。

应用图标由 `ios/scripts/make_icon.py` 生成（只用 Python 标准库），想换图标时改脚本或直接替换 `ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png`（1024×1024，不带透明通道）。

## 设计上守住的几条

- 过敏和忌口由代码逐项检查：后端在模型给出方案后复核，App 显示前再按本机的画像复核一遍，不依赖模型自觉。
- 营养数值由食物成分表按用量计算，显示为区间并标明“估算”。
- 身体信息和身体状态属于健康信息，收集前单独征得同意；没有同意时不上传到后端。
- 模型的密钥只在服务器上，App 里没有；模型生成的内容在界面上标明。
- 这里的内容是一般性的饮食建议，不是医疗建议，不涉及疾病场景。
