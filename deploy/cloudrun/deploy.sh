#!/usr/bin/env bash
# 把后端部署到 Cloud Run。镜像在 Cloud Build 上构建。
#
# 用法（在仓库根目录）：
#   PROJECT=<项目编号> deploy/cloudrun/deploy.sh
# 可选：REGION（默认 asia-southeast1，和数据库放在同一个地区）、SERVICE（默认 nuo-api）、
#       CLOUDSQL_INSTANCE（数据库用 Cloud SQL 时填“项目:地区:实例”）。
#
# 部署前，这些密钥要已经在 Secret Manager 里：
#   nuo-jwt-secret、nuo-admin-token、nuo-database-url（PostgreSQL 连接串）、anthropic-api-key
set -euo pipefail

: "${PROJECT:?请设置 PROJECT 为 Google Cloud 项目编号}"
REGION="${REGION:-asia-southeast1}"
SERVICE="${SERVICE:-nuo-api}"
REPOSITORY="nuo"
ACCOUNT="nuo-api@${PROJECT}.iam.gserviceaccount.com"
IMAGE="${REGION}-docker.pkg.dev/${PROJECT}/${REPOSITORY}/server:$(git rev-parse --short HEAD)"
SECRETS="NUO_JWT_SECRET=nuo-jwt-secret:latest,NUO_ADMIN_TOKEN=nuo-admin-token:latest,NUO_DATABASE_URL=nuo-database-url:latest,ANTHROPIC_API_KEY=anthropic-api-key:latest"

cd "$(git rev-parse --show-toplevel)"

# 用专门的构建账号 nuo-build（只能读上传的源码、往 nuo 仓库推镜像、写日志），不动项目默认账号的权限。
gcloud builds submit --project "$PROJECT" \
  --service-account "projects/${PROJECT}/serviceAccounts/nuo-build@${PROJECT}.iam.gserviceaccount.com" \
  --config deploy/cloudrun/cloudbuild.yaml --substitutions "_IMAGE=${IMAGE}" .

ARGS=(
  --project "$PROJECT" --region "$REGION" --image "$IMAGE"
  --service-account "$ACCOUNT" --allow-unauthenticated
  --env-vars-file deploy/cloudrun/env.yaml --set-secrets "$SECRETS"
  --min-instances 0 --max-instances 2 --memory 512Mi --cpu 1 --timeout 120
)
if [ -n "${CLOUDSQL_INSTANCE:-}" ]; then
  ARGS+=(--add-cloudsql-instances "$CLOUDSQL_INSTANCE")
fi
gcloud run deploy "$SERVICE" "${ARGS[@]}"

gcloud run services describe "$SERVICE" --project "$PROJECT" --region "$REGION" --format "value(status.url)"
