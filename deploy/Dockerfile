# 后端镜像。在仓库根目录构建：docker build -f deploy/Dockerfile -t nuo-server .
# 国际版和国内版用同一个镜像，靠环境变量 NUO_REGION 区分，分别部署在各自的云上。
FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1

WORKDIR /srv
COPY server/requirements.txt server/requirements-postgres.txt ./
RUN pip install --no-cache-dir -r requirements-postgres.txt

COPY server/app ./app

RUN useradd --system --home /srv nuo && mkdir -p /data && chown nuo /data
USER nuo

# 没有指定数据库时用容器里的 SQLite，只适合试用；正式环境把 NUO_DATABASE_URL 指向 PostgreSQL。
ENV NUO_DATABASE_URL=sqlite:////data/nuo.db
EXPOSE 8000
# 托管平台（例如 Cloud Run）用环境变量 PORT 指定端口；没有指定时用 8000。
CMD ["sh", "-c", "exec uvicorn app.main:app --host 0.0.0.0 --port ${PORT:-8000} --proxy-headers --forwarded-allow-ips '*'"]
