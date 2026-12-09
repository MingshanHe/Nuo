"""发送邮箱验证码。"""
import logging
import smtplib
from email.message import EmailMessage
from typing import Protocol

from app.config import Settings

log = logging.getLogger("nuo.email")


class EmailSender(Protocol):
    def send_code(self, to: str, code: str, minutes: int) -> None: ...


class ConsoleEmailSender:
    """开发环境：不真的发邮件，把验证码写到日志里。"""

    def send_code(self, to: str, code: str, minutes: int) -> None:
        log.warning("开发环境不发送邮件。%s 的验证码是 %s，%d 分钟内有效。", to, code, minutes)


class SMTPEmailSender:
    def __init__(self, settings: Settings):
        self.settings = settings

    def send_code(self, to: str, code: str, minutes: int) -> None:
        message = EmailMessage()
        message["Subject"] = f"你的验证码：{code}"
        message["From"] = self.settings.email_from
        message["To"] = to
        message.set_content(f"验证码 {code}，{minutes} 分钟内有效。如果不是你本人在登录，请忽略这封邮件。")
        with smtplib.SMTP(self.settings.smtp_host, self.settings.smtp_port, timeout=15) as smtp:
            smtp.starttls()
            if self.settings.smtp_user:
                smtp.login(self.settings.smtp_user, self.settings.smtp_password)
            smtp.send_message(message)


def default_email_sender(settings: Settings) -> EmailSender | None:
    """没有配置发信服务时：开发环境把验证码写到日志里；生产环境不开放邮箱登录。"""
    if settings.smtp_host and settings.email_from:
        return SMTPEmailSender(settings)
    if settings.environment == "prod":
        log.warning("没有配置发信服务（NUO_SMTP_HOST、NUO_EMAIL_FROM），邮箱登录不开放。")
        return None
    return ConsoleEmailSender()
