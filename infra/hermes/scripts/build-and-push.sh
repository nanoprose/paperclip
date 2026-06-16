#!/usr/bin/env bash
# build-and-push.sh — Build the paperclip-hermes Docker image off-VM via
# Cloud Build and push it to Artifact Registry.
#
# Why off-VM: pnpm build (Vite UI) requires ~2–3 GB RAM and would OOM an
# e2-small (2 GB). Cloud Build gives 4 vCPU / 4 GB for free tier builds.
#
# Usage:
#   bash infra/hermes/scripts/build-and-push.sh [OPTIONS]
#
# Options:
#   --project PROJECT_ID      GCP project (or set GCLOUD_PROJECT env var)
#   --region  REGION          AR region (default: us-central1)
#   --image   IMAGE_NAME      Image name (default: paperclip-hermes)
#   --tag     TAG             Docker tag (default: git short SHA + "latest")
#   --hermes  INSTALL_CMD     Shell command to install hermes CLI (optional)
#   --local                   Build locally with docker buildx (requires ≥4 GB RAM)
#
# Examples:
#   # Cloud Build (recommended for e2-small)
#   bash infra/hermes/scripts/build-and-push.sh \
#     --project my-gcp-project \
#     --hermes "pip install hermes-cli==0.2.0"
#
#   # Local build (for faster iteration on a dev machine)
#   bash infra/hermes/scripts/build-and-push.sh --local \
#     --project my-gcp-project \
#     --hermes "pip install hermes-cli==0.2.0"
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"

# ── Defaults ─────────────────────────────────────────────────────────────────
PROJECT="${GCLOUD_PROJECT:-}"
REGION="us-central1"
IMAGE_NAME="paperclip-hermes"
GIT_SHA="$(git -C "${REPO_ROOT}" rev-parse --short HEAD 2>/dev/null || echo "unknown")"
TAG="${GIT_SHA}"
HERMES_INSTALL_CMD=""
BUILD_LOCAL=false

# ── Parse args ────────────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case "$1" in
    --project) PROJECT="$2"; shift 2 ;;
    --region)  REGION="$2";  shift 2 ;;
    --image)   IMAGE_NAME="$2"; shift 2 ;;
    --tag)     TAG="$2"; shift 2 ;;
    --hermes)  HERMES_INSTALL_CMD="$2"; shift 2 ;;
    --local)   BUILD_LOCAL=true; shift ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

if [[ -z "${PROJECT}" ]]; then
  echo "ERROR: --project is required (or set GCLOUD_PROJECT env var)"
  exit 1
fi

AR_REPO="${REGION}-docker.pkg.dev/${PROJECT}/paperclip"
IMAGE_BASE="${AR_REPO}/${IMAGE_NAME}"

echo "=== Paperclip Hermes image build ==="
echo "  Project:  ${PROJECT}"
echo "  Region:   ${REGION}"
echo "  Image:    ${IMAGE_BASE}"
echo "  Tags:     ${TAG}, latest"
echo "  Hermes:   ${HERMES_INSTALL_CMD:-<not set>}"
echo ""

BUILD_ARGS=()
if [[ -n "${HERMES_INSTALL_CMD}" ]]; then
  BUILD_ARGS+=("--build-arg" "HERMES_INSTALL_CMD=${HERMES_INSTALL_CMD}")
fi

if [[ "${BUILD_LOCAL}" == "true" ]]; then
  # ── Local build ─────────────────────────────────────────────────────────────
  echo "Building locally with docker buildx..."
  docker buildx build \
    --platform linux/amd64 \
    "${BUILD_ARGS[@]}" \
    -t "${IMAGE_BASE}:${TAG}" \
    -t "${IMAGE_BASE}:latest" \
    --push \
    "${REPO_ROOT}"
else
  # ── Cloud Build ──────────────────────────────────────────────────────────────
  echo "Submitting to Cloud Build..."
  SUBSTITUTIONS="_IMAGE_BASE=${IMAGE_BASE},_TAG=${TAG},_HERMES_INSTALL_CMD=${HERMES_INSTALL_CMD}"

  gcloud builds submit \
    --project="${PROJECT}" \
    --config="${SCRIPT_DIR}/cloudbuild.yaml" \
    --substitutions="${SUBSTITUTIONS}" \
    "${REPO_ROOT}"
fi

echo ""
echo "=== Build complete ==="
echo "Image pushed:"
echo "  ${IMAGE_BASE}:${TAG}"
echo "  ${IMAGE_BASE}:latest"
echo ""
echo "Deploy to the VM:"
echo "  gcloud compute ssh paperclip --project=${PROJECT} --zone=us-central1-a \\"
echo "    --command='docker compose -f /opt/paperclip-infra/docker-compose.hermes.yml pull && \\"
echo "               docker compose -f /opt/paperclip-infra/docker-compose.hermes.yml up -d'"
