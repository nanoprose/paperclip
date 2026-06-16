#!/usr/bin/env bash
# bootstrap.sh — One-shot setup: enable GCP APIs, build+push the image,
# provision all infrastructure with Terraform, and print next steps.
#
# Usage:
#   cd infra/hermes
#   cp terraform/terraform.tfvars.example terraform/terraform.tfvars
#   # Edit terraform.tfvars with your project, domain, and secrets
#   bash scripts/bootstrap.sh
#
# Prerequisites:
#   - gcloud CLI authenticated:  gcloud auth login && gcloud auth application-default login
#   - terraform >= 1.6:          brew install terraform  OR  tfenv install
#   - docker (for --local builds) or the Cloud Build API enabled
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
TF_DIR="${INFRA_DIR}/terraform"

echo "=== Paperclip / Hermes bootstrap ==="
echo ""

# ── Pre-flight checks ─────────────────────────────────────────────────────────
check_cmd() {
  if ! command -v "$1" &>/dev/null; then
    echo "ERROR: '$1' not found. Install it and re-run."
    exit 1
  fi
}

check_cmd gcloud
check_cmd terraform
echo "gcloud:    $(gcloud --version 2>&1 | head -1)"
echo "terraform: $(terraform version -no-color | head -1)"
echo ""

# ── Read project from tfvars ──────────────────────────────────────────────────
TFVARS="${TF_DIR}/terraform.tfvars"
if [[ ! -f "${TFVARS}" ]]; then
  echo "ERROR: ${TFVARS} not found."
  echo "Copy the example and fill it in:"
  echo "  cp ${TF_DIR}/terraform.tfvars.example ${TFVARS}"
  exit 1
fi

PROJECT=$(grep -E '^project_id\s*=' "${TFVARS}" | sed 's/.*=\s*"\(.*\)"/\1/')
REGION=$(grep -E '^region\s*=' "${TFVARS}" | sed 's/.*=\s*"\(.*\)"/\1/' || echo "us-central1")
HERMES_INSTALL_CMD=$(grep -E '^hermes_install_cmd\s*=' "${TFVARS}" | sed 's/.*=\s*"\(.*\)"/\1/' || echo "")

if [[ -z "${PROJECT}" ]]; then
  echo "ERROR: project_id not found in ${TFVARS}"
  exit 1
fi

echo "Project:   ${PROJECT}"
echo "Region:    ${REGION}"
echo "Hermes:    ${HERMES_INSTALL_CMD:-<not set>}"
echo ""

# ── Set active GCP project ────────────────────────────────────────────────────
gcloud config set project "${PROJECT}" --quiet

# ── Enable required APIs (Terraform will also do this, but enabling upfront
#    avoids auth-chicken-egg problems on a fresh project) ─────────────────────
echo "Enabling GCP APIs (this may take ~60s on a fresh project)..."
gcloud services enable \
  compute.googleapis.com \
  artifactregistry.googleapis.com \
  secretmanager.googleapis.com \
  cloudbuild.googleapis.com \
  iam.googleapis.com \
  --project="${PROJECT}" \
  --quiet
echo "APIs enabled."
echo ""

# ── Build and push the Docker image ──────────────────────────────────────────
echo "Building and pushing Docker image via Cloud Build..."
bash "${SCRIPT_DIR}/build-and-push.sh" \
  --project "${PROJECT}" \
  --region "${REGION}" \
  ${HERMES_INSTALL_CMD:+--hermes "${HERMES_INSTALL_CMD}"}
echo ""

# ── Terraform init + apply ────────────────────────────────────────────────────
echo "Running terraform init..."
terraform -chdir="${TF_DIR}" init -upgrade

echo ""
echo "Running terraform apply..."
terraform -chdir="${TF_DIR}" apply -var-file="${TFVARS}"

echo ""
echo "=== Infrastructure provisioned ==="
terraform -chdir="${TF_DIR}" output

echo ""
echo "=== NEXT STEPS ==="
echo ""
echo "1. Create a DNS A record (see 'vm_external_ip' output above)."
echo "2. Wait ~60s for the VM startup script to run and Caddy to obtain a TLS cert."
echo "3. Visit your Paperclip URL and sign up for the first admin account."
echo "4. Complete the onboarding wizard to create your company and CEO agent."
echo ""
echo "Optional: automate steps 3–5 with:"
echo "  bash ${SCRIPT_DIR}/seed-company.sh \\"
echo "    --url https://<your-domain> \\"
echo "    --email admin@example.com \\"
echo "    --password '<strong-password>' \\"
echo "    --company 'My Company'"
echo ""
echo "To SSH into the VM:"
echo "  gcloud compute ssh paperclip --project=${PROJECT} --zone=${REGION}-a"
echo "  # then: docker compose -f /opt/paperclip-infra/docker-compose.hermes.yml logs -f"
