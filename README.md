# 饮食决策 Agent

一个 iOS 原生的个人饮食助手：用一份口味和忌口的画像，加上当下的身体状态和当天已经吃过的东西，回答“这顿吃什么”，并记录饮食、饮水和体重。

产品方案和开发规格见 Claude 文档《个性化饮食 Agent：市场调研与产品方案》。

## 现在有什么

仓库目前只有 iOS 客户端（`ios/`）。后端（`server/`）、评测集（`evals/`）和部署配置（`deploy/`）还没有开始。

App 运行在**本机模式**：数据只保存在设备上，推荐由本机的规则引擎给出，不调用任何模型。

| 部分 | 状态 |
| --- | --- |
| 画像问答 | 12 步选项卡片，可跳过；健康信息单独同意，可撤回 |
| 今天吃什么 | 本机规则引擎给 3 个方案和理由；可带原因换一批；忌口由规则校验 |
| 做菜指导 | 按人数换算、替代食材、分步、计时、朗读；追问要等后端 |
| 拍照记录 | 能拍照和选图，照片存本机；自动识别要等后端的视觉模型，现在手动添加食物 |
| 手动记录 | 搜索食物、调份量和做法；炒、煎、炸按常见用量计入隐形油；热量显示区间 |
| 饮水记录 | 快捷记录、饮品类型、本地提醒、达标后停止 |
| 饮食轨迹 | 今日时间线、周和月趋势、体重曲线、规则生成的每周回顾 |
| Apple 健康 | 写入饮食和饮水，读取体重和运动消耗（代码已写，未在真机上验证） |
| 账户与登录 | 游客模式；登录和云同步要等后端 |
| 订阅、餐厅推荐 | 未开始 |

内置的食物成分表（114 种）和食谱（24 道）是起步用的示例数据，数值为约值。正式的食物成分数据源还没有定。

## 目录

```
ios/
  App/                入口、导航
  Features/           Onboarding、Decide、Cook、Log、Water、Timeline、Account
  Core/               本地存储（SwiftData）、HealthKit、通知、配置
  Config/             Global.xcconfig、CN.xcconfig：包名、后端地址、登录方式
  Packages/NutritionCore/
                      纯逻辑：画像、忌口规则、营养计算、食谱库、推荐引擎，以及它们的测试
  UITests/            走一遍主流程并截图
  project.yml         XcodeGen 工程描述
.github/workflows/ios.yml
```

一套代码、两个构建目标：`NutritionAgentGlobal`（国际版）和 `NutritionAgentCN`（国内版）。

## 构建

构建、测试和截图都在 GitHub Actions 上跑，本机不需要装 Xcode。每次推送到 `main`（改动了 `ios/` 时）会：

1. 跑 `NutritionCore` 的逻辑测试，其中一组是小型评测：约束组合 × 身体状态 × 餐次，忌口违规数必须为 0。
2. 用 XcodeGen 生成工程，构建国际版并在模拟器里跑界面测试。
3. 构建国内版。
4. 把界面测试的截图作为 `screenshots` 产物上传。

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

装到真机或发 TestFlight 需要 Apple 开发者账号和签名配置，目前没有做。

## 设计上守住的几条

- 过敏和忌口由代码逐项检查，推荐结果在给出前再复核一遍，不依赖模型自觉。
- 营养数值由食物成分表按用量计算，显示为区间并标明“估算”。
- 身体信息和身体状态属于健康信息，收集前单独征得同意。
- 这里的内容是一般性的饮食建议，不是医疗建议，不涉及疾病场景。
