"""隐私政策、使用条款、支持页面，以及“我 › 意见反馈”。

三个网页由后端直接提供，不另买域名：App 内、订阅页和 App Store 的资料里都链接到这里。
内容改动时同时改 UPDATED，重要的变化要在 App 内另行提示。
"""
import html

from fastapi import APIRouter, Depends, Query
from fastapi.responses import HTMLResponse, JSONResponse
from pydantic import Field
from sqlalchemy import select

from app import schemas as s
from app.activity import allow
from app.api.deps import CurrentUser, Db, State, require_admin
from app.db import models as m

router = APIRouter()
admin_router = APIRouter(prefix="/admin", dependencies=[Depends(require_admin)])

UPDATED = "2026-12-10"

ANTHROPIC_PRIVACY = "https://www.anthropic.com/legal/privacy"
GOOGLE_PRIVACY = "https://policies.google.com/privacy"
GOOGLE_MAPS_TERMS = "https://maps.google.com/help/terms_maps/"
APPLE_EULA = "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/"
APPLE_PRIVACY = "https://www.apple.com/legal/privacy/"


# ---------- 意见反馈 ----------

class FeedbackBody(s.ApiModel):
    text: str = Field(min_length=1, max_length=2000)
    app_version: str = Field(default="", max_length=32)


@router.post("/app-feedback", status_code=204)
def send_feedback(body: FeedbackBody, user: CurrentUser, db: Db, state: State):
    text = body.text.strip()
    if not text:
        return JSONResponse({"detail": "内容是空的", "code": "empty"}, status_code=422)
    if not allow(db, f"feedback:{user.id}", state.settings.feedback_per_user_day, daily=True):
        db.rollback()
        return JSONResponse({"detail": "今天提交的意见太多了，明天再来", "code": "feedback_limit"}, status_code=429)
    db.add(m.AppFeedback(user_id=user.id, text=text, app_version=body.app_version.strip()))
    db.commit()
    return None


class FeedbackRow(s.ApiModel):
    id: str
    user_id: str
    text: str
    app_version: str
    created_at: s.Timestamp


@admin_router.get("/app-feedback")
def list_feedback(db: Db, limit: int = Query(default=100, ge=1, le=500)) -> list[FeedbackRow]:
    """最近的意见，新的在前。"""
    rows = db.scalars(select(m.AppFeedback).order_by(m.AppFeedback.created_at.desc()).limit(limit)).all()
    return [FeedbackRow(id=r.id, user_id=r.user_id, text=r.text, app_version=r.app_version, created_at=r.created_at)
            for r in rows]


# ---------- 网页 ----------

def _page(title: str, body: str) -> HTMLResponse:
    document = f"""<!DOCTYPE html>
<html lang="zh-Hans">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title} · Nuo</title>
<style>
  :root {{ color-scheme: light dark; }}
  body {{ font: 16px/1.7 -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", sans-serif;
         max-width: 720px; margin: 0 auto; padding: 24px 20px 64px; }}
  h1 {{ font-size: 1.6em; margin-bottom: 0.2em; }}
  h2 {{ font-size: 1.15em; margin-top: 2em; }}
  .meta {{ color: #888; margin-top: 0; }}
  li {{ margin: 0.3em 0; }}
  nav a {{ margin-right: 1em; }}
</style>
</head>
<body>
<nav><a href="/privacy">隐私政策</a><a href="/terms">使用条款</a><a href="/support">支持</a></nav>
<h1>{title}</h1>
<p class="meta">更新日期：{UPDATED}</p>
{body}
</body>
</html>"""
    return HTMLResponse(document, headers={"Cache-Control": "public, max-age=3600"})


def _contact(email: str) -> str:
    """有联系邮箱时公布邮箱，没有时只写 App 内的反馈入口。"""
    if email:
        safe = html.escape(email)
        return (f'发邮件到 <a href="mailto:{safe}">{safe}</a>，或者在 App 里打开“我 › 意见反馈”。'
                "我们一般在 3 个工作日内回复。")
    return "在 App 里打开“我 › 意见反馈”。"


@router.get("/privacy", response_class=HTMLResponse, include_in_schema=False)
def privacy(state: State) -> HTMLResponse:
    contact = _contact(state.settings.support_email)
    return _page("隐私政策", f"""
<p>Nuo 是一款饮食决策助手，由一名个人开发者开发和运营（即 App Store 上显示的卖家），下文称“我们”。
这份政策说明 Nuo 收集哪些信息、拿来做什么、交给了谁、保存多久，以及你怎样撤回和删除。</p>

<h2>一、收集哪些信息，为什么收集</h2>
<ul>
<li><b>账户。</b>不登录时，手机生成一个随机的设备标识，用来建立只跟这台设备绑定的匿名账户。
用 Apple 登录时，保存 Apple 提供的用户标识和你选择分享的邮箱（可以是 Apple 的中转邮箱），
以及 Apple 返回的授权令牌，用于你删除账户时向 Apple 撤销授权。用途：登录，以及在你的设备之间同步。</li>
<li><b>画像。</b>目标、过敏原、饮食方式、不吃的食物、口味、厨具和厨艺。用途：推荐，以及逐项校验忌口。</li>
<li><b>健康信息（需要你单独同意）。</b>性别、年龄、身高、体重、活动水平，以及当天的身体状态（例如累了、运动后、肠胃不适）。
用途：估算每日目标、调整当下的推荐。不同意时不收集，目标使用通用的默认值。</li>
<li><b>饮食记录。</b>每餐的食物、份量、时间和做法，饮水，你手动记的体重，推荐的结果和你的反馈（采纳、换掉及原因）。</li>
<li><b>照片。</b>照片保存在你的手机上。只有在你使用拍照识别时，缩小后的照片（不含位置信息）才会上传，识别完立即丢弃，服务器不保存。</li>
<li><b>位置。</b>用苹果地图找附近的餐厅时，位置只在你的手机和 Apple 之间，我们收不到。
你同意改用 Google 地图后，位置会取整到约 100 米，经我们的服务器发给 Google 查找附近的餐厅；我们不保存位置。</li>
<li><b>餐厅评分。</b>你给店铺打的星级、选的标签，以及店铺在地图服务里的编号。汇总后匿名展示给其他用户，不显示是谁评的。</li>
<li><b>订阅。</b>付款由 Apple 处理，我们收不到你的付款信息。我们保存订阅的交易编号、商品和到期时间，用来确认订阅状态。</li>
<li><b>意见反馈。</b>你写的文字和 App 的版本号。</li>
<li><b>运行信息。</b>每次调用 AI 模型的任务类型、用量、费用和耗时，用于每日限额和成本控制；
某个账户在某一天用过 App 的标记，只用来计算留存，不记录你做了什么；网络地址的哈希值，用于限制新建匿名账户的频率，不保存原始地址；
服务器的运行日志（含网络地址），由 Google Cloud 按其默认期限保留。</li>
</ul>

<h2>二、Apple 健康</h2>
<p>在你授权后，Nuo 把你确认过的饮食和饮水写入 Apple 健康，并读取体重和运动消耗，只在手机上显示。
从 Apple 健康读取的数据不会上传到我们的服务器。健康相关的数据不用于广告或营销，不会出售，也不存入 iCloud。</p>

<h2>三、交给了谁</h2>
<ul>
<li><b>Anthropic（Claude 模型）。</b>只有在你同意使用 AI 功能之后：生成推荐、回答做菜中的问题、识别照片、写每周回顾、写餐厅推荐理由时，
我们的服务器会把完成这件事所需的内容发给 Anthropic——饮食目标、忌口和口味、你同意收集的健康信息、当天的饮食记录、候选的菜谱或菜式、你提问的文字、要识别的照片。
不发送你的姓名、邮箱和位置。Anthropic 按其商业服务条款和<a href="{ANTHROPIC_PRIVACY}">隐私政策</a>处理这些数据。
不同意时，所有功能照常可用：推荐和回顾由手机上的规则给出，拍照改为手动添加。</li>
<li><b>Google。</b>只有在你同意改用 Google 地图找店之后：取整后的位置和查询请求。见 <a href="{GOOGLE_PRIVACY}">Google 隐私政策</a>。</li>
<li><b>Apple。</b>Apple 登录、订阅付款和苹果地图由 Apple 处理，见 <a href="{APPLE_PRIVACY}">Apple 隐私政策</a>。</li>
<li><b>托管服务。</b>服务器运行在 Google Cloud（新加坡），数据库由 Neon 托管。它们只为我们存储和运行数据，不得用于其他目的。</li>
</ul>
<p>我们不出售你的数据，不用于广告，也不跨应用追踪你。只有在法律要求时，才会依法提供。</p>

<h2>四、保存多久</h2>
<ul>
<li>账户、画像和记录：保存到你删除账户为止。</li>
<li>照片和位置：不保存。</li>
<li>AI 调用的用量记录：删除账户后保留，但不再能对应到你。</li>
<li>服务器运行日志：按 Google Cloud 的默认期限。</li>
</ul>

<h2>五、你可以怎么做</h2>
<ul>
<li><b>撤回同意。</b>健康信息、AI 功能和 Google 地图的位置同意，都可以在 App 的“我”页随时撤回。撤回健康信息会删除已收集的身体信息和状态。</li>
<li><b>导出。</b>“我 › 导出我的数据”导出一份 JSON 文件。</li>
<li><b>删除。</b>“我 › 删除全部数据”会删除手机和服务器上的全部数据并注销账户；用 Apple 登录的，同时向 Apple 撤销授权。
订阅不会因此自动取消，请到系统设置的 Apple 账户 › 订阅里取消。</li>
</ul>

<h2>六、儿童</h2>
<p>Nuo 不面向 13 岁以下的儿童，我们也不会有意收集儿童的信息。</p>

<h2>七、安全</h2>
<p>App 和服务器之间全部使用 HTTPS 加密传输；模型和地图服务的密钥只保存在服务器上，不在 App 里。</p>

<h2>八、变更</h2>
<p>这份政策更新时，我们会修改本页的日期；重要的变化会在 App 内另行提示。</p>

<h2>九、联系我们</h2>
<p>{contact}</p>
""")


@router.get("/terms", response_class=HTMLResponse, include_in_schema=False)
def terms(state: State) -> HTMLResponse:
    contact = _contact(state.settings.support_email)
    return _page("使用条款", f"""
<p>欢迎使用 Nuo。使用 Nuo 即表示你同意这些条款，以及 Apple 的<a href="{APPLE_EULA}">标准许可协议（EULA）</a>；两者冲突时以本条款中更具体的约定为准。</p>

<h2>一、Nuo 是什么</h2>
<p>Nuo 根据你的目标、忌口、口味和当天已经吃过的东西，帮你决定这一顿吃什么，并提供做菜指导、饮食记录和附近餐厅推荐。</p>

<h2>二、不是医疗建议</h2>
<p>Nuo 提供的是一般性的饮食建议，不是医疗建议，不用于诊断、治疗或预防任何疾病。热量和营养数值都是按成分表计算的估算值，拍照识别的份量也是估算。
有慢性病、怀孕、哺乳、饮食失调或其他特殊情况，请先咨询医生或注册营养师。计算方法见 App 里的“我 › 计算依据与来源”。</p>

<h2>三、过敏和忌口</h2>
<p>Nuo 会按你填写的过敏原和忌口逐项校验推荐，但无法保证食材、加工过程或餐厅的实际做法里没有过敏原。
外出就餐时，请务必向店员确认；严重过敏的，请以医生的建议为准。</p>

<h2>四、AI 生成的内容</h2>
<p>标有“AI 生成”的推荐理由、回答和回顾由 AI 模型写成，可能有错误或不适合你的地方。模型只在代码筛选过的范围里挑选和措辞，
忌口由代码校验，营养数值来自成分表，但请你自己判断后再采用。</p>

<h2>五、餐厅信息和地图</h2>
<p>附近的餐厅来自苹果地图，或者在你同意后来自 Google 地图。店铺的名称、位置、评分和营业状态以地图服务为准，Nuo 不保证其准确。
“这家点什么”是这类店常见的菜式，不是这家店的菜单。使用 Google 地图的内容时，你同时受
<a href="{GOOGLE_MAPS_TERMS}">Google 地图附加服务条款</a>和 <a href="{GOOGLE_PRIVACY}">Google 隐私政策</a>约束。</p>

<h2>六、你的评分</h2>
<p>你可以给去过的店打星和选标签，汇总后匿名展示给其他用户。请如实评价，不要刷分或恶意评分。
我们可能作废异常的评分，并停止滥用账户的评分功能。看到有问题的店铺信息，可以在 App 里举报。</p>

<h2>七、订阅</h2>
<p>Nuo Pro 是自动续期订阅，通过 Apple 购买和扣款。除非在当前周期结束前至少 24 小时关闭自动续订，订阅会自动续期。
你可以在系统设置的 Apple 账户 › 订阅里管理或取消。退款由 Apple 按其政策处理。免费版和订阅版每天可用的 AI 次数以 App 内显示为准。</p>

<h2>八、可用性</h2>
<p>我们会尽力保持服务可用，但不保证不中断。连不上服务器或 AI 服务时，Nuo 会改用手机上的规则给出推荐，你的记录保存在手机上。
我们可能调整、暂停或停止部分功能；重大变化会提前在 App 内说明。</p>

<h2>九、责任限制</h2>
<p>在法律允许的范围内，对于因使用或无法使用 Nuo 造成的间接损失，我们不承担责任。法律另有强制规定的，从其规定。</p>

<h2>十、联系我们</h2>
<p>{contact}</p>
""")


@router.get("/support", response_class=HTMLResponse, include_in_schema=False)
def support(state: State) -> HTMLResponse:
    contact = _contact(state.settings.support_email)
    return _page("支持", f"""
<h2>联系我们</h2>
<p>{contact}</p>

<h2>常见问题</h2>
<p><b>推荐理由为什么有时标“规则生成”？</b><br>
每天可用的 AI 次数用完、AI 服务暂时不可用，或者你没有同意使用 AI 功能时，推荐由手机上的规则给出，忌口校验照样进行。</p>
<p><b>怎样打开或关闭 AI 功能？</b><br>
在“我 › 隐私与数据”里。关闭后不会再把数据发给 AI 模型。</p>
<p><b>拍照识别的热量准吗？</b><br>
是估算，所以显示为一个区间。保存前请核对食物和份量，可以直接修改。</p>
<p><b>怎样换手机？</b><br>
用 Apple 登录后，画像和记录会在你的设备之间同步。餐食照片只留在拍下它的那台手机上。</p>
<p><b>怎样恢复购买或取消订阅？</b><br>
恢复购买在“我 › Nuo Pro”里。取消订阅请到系统设置的 Apple 账户 › 订阅。</p>
<p><b>怎样删除我的数据？</b><br>
“我 › 删除全部数据”会删除手机和服务器上的全部数据并注销账户，无法恢复。删除前可以先“导出我的数据”。</p>

<h2>相关页面</h2>
<p><a href="/privacy">隐私政策</a> · <a href="/terms">使用条款</a></p>
""")
