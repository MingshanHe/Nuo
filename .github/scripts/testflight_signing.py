"""TestFlight 打包用的签名准备与清理。只在 GitHub Actions 里跑。

这台流水线机器上没有任何证书。每次运行：
  prepare  用 App Store Connect 的 API 密钥临时申请一张发布证书和一份 App Store 描述文件，
           装进一个临时钥匙串，并写出带签名设置的工程描述和导出选项。
  verify   上传之后，等这次的构建出现在 App Store Connect 里。
  cleanup  撤销这张临时证书、删除描述文件和钥匙串。已经上传的构建不受影响。

密钥从环境变量读（ASC_ISSUER_ID、ASC_KEY_ID、ASC_PRIVATE_KEY），不写进仓库，也不打印。
"""
import base64
import json
import os
import pathlib
import plistlib
import re
import secrets
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.serialization import pkcs12
from cryptography.x509.oid import NameOID

API = "https://api.appstoreconnect.apple.com/v1"
CAPABILITIES = {
    "HEALTHKIT": None,
    "APPLE_ID_AUTH": [{"key": "APPLE_ID_AUTH_APP_CONSENT", "options": [{"key": "PRIMARY_APP_CONSENT"}]}],
}


def env(name: str) -> str:
    value = os.environ.get(name, "").strip()
    if not value:
        sys.exit(f"缺少环境变量 {name}")
    return value


def private_key_pem() -> str:
    """仓库密钥里存的可能是 .p8 的原文，也可能是它的 base64。"""
    raw = env("ASC_PRIVATE_KEY")
    if "BEGIN PRIVATE KEY" not in raw:
        try:
            raw = base64.b64decode(raw).decode()
        except Exception:  # noqa: BLE001
            sys.exit("ASC_PRIVATE_KEY 既不是 .p8 文件的原文，也不是它的 base64")
    if "BEGIN PRIVATE KEY" not in raw:
        sys.exit("ASC_PRIVATE_KEY 里没有找到私钥")
    return raw.strip() + "\n"


def token() -> str:
    now = int(time.time())
    return jwt.encode({"iss": env("ASC_ISSUER_ID"), "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      private_key_pem(), algorithm="ES256", headers={"kid": env("ASC_KEY_ID")})


class ApiError(Exception):
    def __init__(self, status: int, detail: str):
        super().__init__(f"{status}: {detail}")
        self.status = status
        self.detail = detail


def call(method: str, path: str, body: dict | None = None, query: dict | None = None):
    url = path if path.startswith("http") else API + path
    if query:
        url += "?" + urllib.parse.urlencode(query)
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            payload = response.read()
            return json.loads(payload) if payload else None
    except urllib.error.HTTPError as error:
        text = error.read().decode(errors="replace")
        try:
            detail = "；".join(f"{e.get('title', '')} {e.get('detail', '')}".strip() for e in json.loads(text)["errors"])
        except Exception:  # noqa: BLE001
            detail = text[:500]
        raise ApiError(error.code, detail) from None


def run(*command: str, quiet: bool = False) -> str:
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0 and not quiet:
        sys.exit(f"命令失败：{command[0]} {command[1] if len(command) > 1 else ''}\n{result.stderr.strip()[-800:]}")
    return result.stdout


def mask(value: str) -> None:
    """让 GitHub 在之后的日志里隐去这个值。"""
    if value and len(value) > 2:
        print(f"::add-mask::{value}")


def work_dir() -> pathlib.Path:
    path = pathlib.Path(env("SIGNING_DIR"))
    path.mkdir(parents=True, exist_ok=True)
    return path


def save_state(state: dict) -> None:
    (work_dir() / "state.json").write_text(json.dumps(state))


def load_state() -> dict:
    path = work_dir() / "state.json"
    return json.loads(path.read_text()) if path.exists() else {}


def export_env(**values: str) -> None:
    with open(env("GITHUB_ENV"), "a") as handle:
        for key, value in values.items():
            handle.write(f"{key}={value}\n")


# ---------- prepare ----------

def find_bundle(identifier: str) -> dict:
    found = call("GET", "/bundleIds", query={"filter[identifier]": identifier, "limit": 200})["data"]
    for item in found:
        if item["attributes"]["identifier"] == identifier:
            return item
    everything = call("GET", "/bundleIds", query={"limit": 200})["data"]
    names = "、".join(sorted(item["attributes"]["identifier"] for item in everything)) or "（一个也没有）"
    sys.exit(f"开发者账号里没有注册包名 {identifier}。已注册的有：{names}。\n"
             "请在 developer.apple.com 的 Identifiers 里注册它，或者把流水线里的 BUNDLE_ID 改成已注册的那个。")


def require_app(identifier: str) -> None:
    apps = call("GET", "/apps", query={"filter[bundleId]": identifier, "limit": 10})["data"]
    if any(app["attributes"]["bundleId"] == identifier for app in apps):
        return
    existing = call("GET", "/apps", query={"limit": 50})["data"]
    names = "、".join(sorted(app["attributes"]["bundleId"] for app in existing)) or "（一个也没有）"
    sys.exit(f"App Store Connect 里没有包名为 {identifier} 的 App。已有的 App 的包名：{names}。\n"
             "请先在 App Store Connect 里新建 App 并选这个包名。")


def ensure_capabilities(bundle: dict) -> None:
    current = call("GET", f"/bundleIds/{bundle['id']}/bundleIdCapabilities")["data"]
    enabled = {item["attributes"]["capabilityType"] for item in current}
    for capability, settings in CAPABILITIES.items():
        if capability in enabled:
            continue
        attributes: dict = {"capabilityType": capability}
        if settings:
            attributes["settings"] = settings
        call("POST", "/bundleIdCapabilities", body={"data": {
            "type": "bundleIdCapabilities", "attributes": attributes,
            "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bundle["id"]}}}}})
        print(f"已在包名上开启能力：{capability}")


def create_certificate() -> tuple[str, rsa.RSAPrivateKey, x509.Certificate]:
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    request = x509.CertificateSigningRequestBuilder().subject_name(
        x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Nuo CI")])).sign(key, hashes.SHA256())
    csr = request.public_bytes(serialization.Encoding.PEM).decode()
    try:
        created = call("POST", "/certificates", body={"data": {
            "type": "certificates", "attributes": {"certificateType": "DISTRIBUTION", "csrContent": csr}}})["data"]
    except ApiError as error:
        if error.status == 403:
            sys.exit("这把 API 密钥没有管理证书的权限。请在 App Store Connect 里把密钥的角色设为“管理”或“App 管理”。\n"
                     + error.detail)
        if error.status == 409:
            sys.exit("没能申请发布证书，多半是账号里的发布证书已经到了上限。"
                     "请在 developer.apple.com 的 Certificates 里撤销一张不用的 Apple Distribution 证书后重试。\n"
                     + error.detail)
        raise
    certificate = x509.load_der_x509_certificate(base64.b64decode(created["attributes"]["certificateContent"]))
    return created["id"], key, certificate


def subject_value(certificate: x509.Certificate, oid) -> str:
    values = certificate.subject.get_attributes_for_oid(oid)
    return values[0].value if values else ""


def install_identity(key: rsa.RSAPrivateKey, certificate: x509.Certificate) -> str:
    directory = work_dir()
    password = secrets.token_urlsafe(24)
    # 系统的 security 工具只认旧式加密的 p12。
    encryption = (serialization.PrivateFormat.PKCS12.encryption_builder()
                  .kdf_rounds(20000)
                  .key_cert_algorithm(pkcs12.PBES.PBESv1SHA1And3KeyTripleDESCBC)
                  .hmac_hash(hashes.SHA1())
                  .build(password.encode()))
    p12 = directory / "identity.p12"
    p12.write_bytes(pkcs12.serialize_key_and_certificates(b"Nuo CI", key, certificate, None, encryption))

    keychain = str(directory / "nuo-signing.keychain-db")
    keychain_password = secrets.token_urlsafe(24)
    run("security", "create-keychain", "-p", keychain_password, keychain)
    run("security", "set-keychain-settings", "-lut", "21600", keychain)
    run("security", "unlock-keychain", "-p", keychain_password, keychain)
    run("security", "import", str(p12), "-P", password, "-A", "-t", "cert", "-f", "pkcs12", "-k", keychain)
    p12.unlink()
    # 证书链上的中间证书；机器上已经有的话这一步无关紧要。
    intermediate = directory / "AppleWWDRCAG3.cer"
    if intermediate.exists():
        run("security", "import", str(intermediate), "-k", keychain, quiet=True)
    run("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", keychain_password, keychain)
    existing = [line.strip().strip('"') for line in run("security", "list-keychains", "-d", "user").splitlines() if line.strip()]
    run("security", "list-keychains", "-d", "user", "-s", keychain, *existing)
    return keychain


def create_profile(bundle: dict, certificate_id: str) -> tuple[str, str]:
    name = f"Nuo TestFlight CI {os.environ.get('GITHUB_RUN_ID', int(time.time()))}-{os.environ.get('GITHUB_RUN_ATTEMPT', '1')}"
    created = call("POST", "/profiles", body={"data": {
        "type": "profiles", "attributes": {"name": name, "profileType": "IOS_APP_STORE"},
        "relationships": {
            "bundleId": {"data": {"type": "bundleIds", "id": bundle["id"]}},
            "certificates": {"data": [{"type": "certificates", "id": certificate_id}]},
        }}})["data"]
    content = base64.b64decode(created["attributes"]["profileContent"])
    uuid = created["attributes"]["uuid"]
    home = pathlib.Path.home()
    for directory in (home / "Library/MobileDevice/Provisioning Profiles",
                      home / "Library/Developer/Xcode/UserData/Provisioning Profiles"):
        directory.mkdir(parents=True, exist_ok=True)
        (directory / f"{uuid}.mobileprovision").write_bytes(content)
    state = load_state()
    state.update(profileID=created["id"], profileUUID=uuid)
    save_state(state)
    return created["id"], name


def prepare() -> None:
    identifier = env("BUNDLE_ID")
    target = env("APP_TARGET")
    build = env("BUILD_NUMBER")
    api_host = os.environ.get("API_HOST", "").strip()
    if api_host and not re.fullmatch(r"[A-Za-z0-9.-]+(:\d+)?", api_host):
        sys.exit("后端地址只填主机名，例如 api.example.com，不带 https:// 和路径")

    # 上传工具从这个固定的位置找 API 密钥。
    key_dir = pathlib.Path.home() / ".appstoreconnect/private_keys"
    key_dir.mkdir(parents=True, exist_ok=True)
    key_file = key_dir / f"AuthKey_{env('ASC_KEY_ID')}.p8"
    key_file.write_text(private_key_pem())
    key_file.chmod(0o600)

    bundle = find_bundle(identifier)
    require_app(identifier)
    ensure_capabilities(bundle)

    certificate_id, key, certificate = create_certificate()
    save_state({"certificateID": certificate_id})
    common_name = subject_value(certificate, NameOID.COMMON_NAME)
    team_id = subject_value(certificate, NameOID.ORGANIZATIONAL_UNIT_NAME) or bundle["attributes"].get("seedId", "")
    # 个人账号的证书上是真实姓名：不让它出现在公开的日志里。
    mask(common_name)
    mask(subject_value(certificate, NameOID.ORGANIZATION_NAME))
    match = re.match(r"^[^:]+:\s*(.+?)\s*\([A-Z0-9]+\)$", common_name)
    if match:
        mask(match.group(1))
    if not team_id:
        sys.exit("没能从证书里读出团队编号")

    keychain = install_identity(key, certificate)
    state = load_state()
    state.update(keychain=keychain, keyFile=str(key_file))
    save_state(state)

    _, profile_name = create_profile(bundle, certificate_id)

    settings = {
        "CODE_SIGN_STYLE": "Manual",
        "DEVELOPMENT_TEAM": team_id,
        "CODE_SIGN_IDENTITY": "Apple Distribution",
        "PROVISIONING_PROFILE_SPECIFIER": profile_name,
        "CURRENT_PROJECT_VERSION": build,
        # 签名用的包名为准：家用版用国内版的目标，但传到国际版的 App 记录下。
        "PRODUCT_BUNDLE_IDENTIFIER": identifier,
    }
    if api_host:
        settings["API_HOST"] = api_host
    lines = ["# 由 testflight_signing.py 生成，只在打包的流水线里用，不进仓库。", "include:", "  - project.yml",
             "targets:", f"  {target}:", "    settings:", "      base:"]
    lines += [f"        {key}: {json.dumps(value)}" for key, value in settings.items()]
    pathlib.Path("ios/project.testflight.yml").write_text("\n".join(lines) + "\n")

    with open(work_dir() / "ExportOptions.plist", "wb") as handle:
        plistlib.dump({
            "method": "app-store-connect", "destination": "export", "teamID": team_id,
            "signingStyle": "manual", "signingCertificate": "Apple Distribution",
            "provisioningProfiles": {identifier: profile_name},
            "manageAppVersionAndBuildNumber": False, "uploadSymbols": True,
        }, handle)

    export_env(SIGNING_KEYCHAIN=keychain)
    print(f"签名已准备好：包名 {identifier}，构建号 {build}" + (f"，后端 {api_host}" if api_host else "，本机模式"))


# ---------- verify ----------

def verify() -> None:
    identifier = env("BUNDLE_ID")
    build = env("BUILD_NUMBER")
    apps = call("GET", "/apps", query={"filter[bundleId]": identifier, "limit": 10})["data"]
    app = next((item for item in apps if item["attributes"]["bundleId"] == identifier), None)
    if app is None:
        sys.exit("找不到 App 记录")
    # 后端的 NUO_APPLE_APP_ID 要填这个数字：正式上架后验证订阅时核对它。它是公开信息（也在 App Store 的链接里）。
    print(f"App 的 Apple ID：{app['id']}", flush=True)
    deadline = time.time() + int(os.environ.get("VERIFY_SECONDS", "900"))
    state = None
    while time.time() < deadline:
        builds = call("GET", "/builds", query={"filter[app]": app["id"], "filter[version]": build, "limit": 5})["data"]
        if builds:
            state = builds[0]["attributes"].get("processingState")
            print(f"构建 {build} 已在 App Store Connect 里，处理状态：{state}", flush=True)
            if state in ("VALID", "INVALID", "FAILED"):
                break
        else:
            print("构建还没出现，继续等…", flush=True)
        time.sleep(30)
    if state is None:
        sys.exit("上传显示成功，但等了这么久构建还没出现在 App Store Connect 里。请到 TestFlight 页面看一下。")
    if state in ("INVALID", "FAILED"):
        sys.exit(f"构建处理没有通过（{state}）。Apple 会发邮件说明原因。")
    if state != "VALID":
        print("构建还在处理中，通常再过几分钟就能在 TestFlight 里看到。")


# ---------- cleanup ----------

def cleanup() -> None:
    state = load_state()
    if state.get("profileID"):
        try:
            call("DELETE", f"/profiles/{state['profileID']}")
            print("已删除临时描述文件")
        except ApiError as error:
            print(f"::warning::临时描述文件没有删掉（{error.status}）")
    if state.get("certificateID"):
        try:
            call("DELETE", f"/certificates/{state['certificateID']}")
            print("已撤销临时证书")
        except ApiError as error:
            print(f"::warning::临时证书没有撤销（{error.status}），请到 developer.apple.com 的 Certificates 里手动撤销")
    if state.get("profileUUID"):
        home = pathlib.Path.home()
        for directory in ("Library/MobileDevice/Provisioning Profiles", "Library/Developer/Xcode/UserData/Provisioning Profiles"):
            (home / directory / f"{state['profileUUID']}.mobileprovision").unlink(missing_ok=True)
    if state.get("keychain"):
        run("security", "delete-keychain", state["keychain"], quiet=True)
    if state.get("keyFile"):
        pathlib.Path(state["keyFile"]).unlink(missing_ok=True)


if __name__ == "__main__":
    commands = {"prepare": prepare, "verify": verify, "cleanup": cleanup}
    if len(sys.argv) != 2 or sys.argv[1] not in commands:
        sys.exit("用法：testflight_signing.py prepare|verify|cleanup")
    commands[sys.argv[1]]()
