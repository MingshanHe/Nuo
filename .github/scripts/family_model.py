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


def main() -> None:
    text_key = os.environ.get("FAMILY_MODEL_KEY", "").strip()
    vision_key = os.environ.get("FAMILY_VISION_KEY", "").strip()
    if not text_key:
        sys.exit("没有找到仓库密钥 FAMILY_MODEL_KEY。请在 GitHub 仓库的 Settings › Secrets and variables › Actions 里添加。")
    settings = check(json.loads(SOURCE.read_text()))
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
