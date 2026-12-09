"""家用版：把模型设置和密钥合成安装包里的 FamilyModel.json。

设置来自仓库里的 ios/Config/family-model.json（不含密钥）；密钥来自 Actions 密钥
FAMILY_MODEL_KEY（文字），可选 FAMILY_VISION_KEY（拍照，不填就用文字的）。
生成的文件在 ios/Core/FamilyAI/Bundled/ 下，已被 .gitignore 排除，只在打包的机器上存在。

密钥只做了异或，不以明文出现在安装包里；这不是加密，拿到安装包的人仍能还原。
"""
import base64
import json
import os
import pathlib
import secrets
import sys
import time
import urllib.error
import urllib.request

SOURCE = pathlib.Path("ios/Config/family-model.json")
TARGET = pathlib.Path("ios/Core/FamilyAI/Bundled/FamilyModel.json")
ROUTE_FIELDS = {"baseURL": str, "model": str, "extraJSON": str, "inputPrice": (int, float), "outputPrice": (int, float)}
FIELDS = {"enabled": bool, "dailyCap": int, "currency": str, "strictSchema": bool}


def check(settings: dict) -> dict:
    """App 用的是自动生成的解码，缺一个字段整个文件都读不出来：这里先查齐。"""
    clean = {}
    for name in ("text", "vision"):
        route = settings.get(name)
        if not isinstance(route, dict):
            sys.exit(f"{SOURCE} 里缺少 {name}")
        clean[name] = {}
        for field, kind in ROUTE_FIELDS.items():
            if not isinstance(route.get(field), kind):
                sys.exit(f"{SOURCE} 里 {name}.{field} 缺失或类型不对")
            clean[name][field] = route[field]
        if not route["baseURL"].startswith("https://"):
            sys.exit(f"{name}.baseURL 要以 https:// 开头")
        if route["extraJSON"]:
            try:
                if not isinstance(json.loads(route["extraJSON"]), dict):
                    raise ValueError
            except ValueError:
                sys.exit(f"{name}.extraJSON 要是一个 JSON 对象")
    for field, kind in FIELDS.items():
        if not isinstance(settings.get(field), kind):
            sys.exit(f"{SOURCE} 里 {field} 缺失或类型不对")
        clean[field] = settings[field]
    return clean


def hide(value: str, pad: bytes) -> str:
    data = value.encode()
    return base64.b64encode(bytes(b ^ pad[i % len(pad)] for i, b in enumerate(data))).decode()


def available_models(base_url: str, key: str) -> str:
    """模型名不对时，列出这个密钥能用的模型，方便改 family-model.json。"""
    request = urllib.request.Request(base_url.rstrip("/") + "/models", headers={"Authorization": f"Bearer {key}"})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            ids = sorted(item.get("id", "") for item in json.loads(response.read()).get("data", []))
    except (urllib.error.URLError, TimeoutError, ValueError) as error:
        return f"没能列出可用的模型：{error}"
    return f"这个密钥能用的模型（{len(ids)} 个）：" + "、".join(ids)


def ping(name: str, route: dict, key: str) -> None:
    """用这个密钥向这条路线问一句最短的话，密钥或模型名不对就不打包。只打印状态，不打印密钥。"""
    body = dict(json.loads(route["extraJSON"]) if route["extraJSON"] else {})
    body.update(model=route["model"], max_tokens=20,
                messages=[{"role": "user", "content": "测试连接。只输出 JSON：{\"ok\": true}"}])
    request = urllib.request.Request(
        route["baseURL"].rstrip("/") + "/chat/completions", data=json.dumps(body).encode(), method="POST",
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {key}"})
    started = time.monotonic()
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            usage = json.loads(response.read()).get("usage", {})
    except urllib.error.HTTPError as error:
        detail = error.read().decode(errors="replace")[:300].replace(key, "***")
        if error.code == 404:
            print(available_models(route["baseURL"], key))
        sys.exit(f"{name}模型 {route['model']} 连不上：HTTP {error.code} {detail}")
    except (urllib.error.URLError, TimeoutError) as error:
        # 打包机在海外，网络偶尔不通：不挡住打包，装好后在 App 里点“测试连接”再确认。
        print(f"::warning::{name}模型 {route['model']} 这次没连上（{error}），请装好后在 App 里测试连接。")
        return
    print(f"{name}模型 {route['model']} 连上了：{time.monotonic() - started:.1f} 秒，{usage.get('total_tokens', '?')} 个 token。")


def main() -> None:
    text_key = os.environ.get("FAMILY_MODEL_KEY", "").strip()
    vision_key = os.environ.get("FAMILY_VISION_KEY", "").strip()
    if not text_key:
        sys.exit("没有找到仓库密钥 FAMILY_MODEL_KEY。请在 GitHub 仓库的 Settings › Secrets and variables › Actions 里添加。")
    print(f"::add-mask::{text_key}")
    if vision_key:
        print(f"::add-mask::{vision_key}")
    settings = check(json.loads(SOURCE.read_text()))
    ping("文字", settings["text"], text_key)
    ping("拍照", settings["vision"], vision_key or text_key)
    pad = secrets.token_bytes(32)
    bundle = {
        "settings": settings,
        "pad": base64.b64encode(pad).decode(),
        "textKey": hide(text_key, pad),
        "visionKey": hide(vision_key, pad) if vision_key else "",
    }
    TARGET.parent.mkdir(parents=True, exist_ok=True)
    TARGET.write_text(json.dumps(bundle, ensure_ascii=False))
    print(f"已内置模型设置：文字 {settings['text']['model']}，拍照 {settings['vision']['model']}，"
          f"每天最多 {settings['dailyCap']} 次；拍照{'单独' if vision_key else '沿用文字'}的密钥。")


if __name__ == "__main__":
    main()
