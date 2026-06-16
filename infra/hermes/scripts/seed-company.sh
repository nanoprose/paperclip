#!/usr/bin/env bash
# seed-company.sh — Optional: script the first-time Paperclip onboarding via
# the REST API so you get a fully usable instance without touching the UI.
#
# What it does:
#   1. Signs up the first admin user (auto-claims instance_admin).
#   2. Creates a company.
#   3. PATCHes the company to set requireBoardApprovalForNewAgents=true
#      (the CEO proposes hires; you approve them in the UI before they go live).
#   4. Creates a CEO agent using the default Hermes adapter.
#   5. Prints next steps.
#
# Usage:
#   bash infra/hermes/scripts/seed-company.sh \
#     --url   https://paperclip.example.com \
#     --email admin@example.com \
#     --pass  "StrongPassword123!" \
#     --company "My Company"
#
# Notes:
#   - Run this ONCE on a fresh install (empty DB).
#   - After seeding, set PAPERCLIP_AUTH_DISABLE_SIGN_UP=true in .env.hermes
#     and run: docker compose up -d  (to lock sign-ups).
#   - Requires: curl, jq
set -euo pipefail

# ── Parse args ────────────────────────────────────────────────────────────────
PAPERCLIP_URL=""
EMAIL=""
PASSWORD=""
COMPANY_NAME="My Company"
ADAPTER_TYPE="hermes_local"   # Change to claude_local if Hermes CLI is not yet installed

while [[ $# -gt 0 ]]; do
  case "$1" in
    --url)     PAPERCLIP_URL="$2"; shift 2 ;;
    --email)   EMAIL="$2"; shift 2 ;;
    --pass)    PASSWORD="$2"; shift 2 ;;
    --company) COMPANY_NAME="$2"; shift 2 ;;
    --adapter) ADAPTER_TYPE="$2"; shift 2 ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

for required in PAPERCLIP_URL EMAIL PASSWORD; do
  if [[ -z "${!required}" ]]; then
    echo "ERROR: --${required,,} is required"
    exit 1
  fi
done

check_cmd() {
  command -v "$1" &>/dev/null || { echo "ERROR: '$1' not found"; exit 1; }
}
check_cmd curl
check_cmd jq

API="${PAPERCLIP_URL}/api"
COOKIES=$(mktemp)
trap 'rm -f "${COOKIES}"' EXIT

echo "=== Paperclip seed script ==="
echo "  URL:     ${PAPERCLIP_URL}"
echo "  Email:   ${EMAIL}"
echo "  Company: ${COMPANY_NAME}"
echo "  Adapter: ${ADAPTER_TYPE}"
echo ""

# ── Helper ────────────────────────────────────────────────────────────────────
api() {
  local method="$1" path="$2" body="${3:-}"
  curl -sf \
    -X "${method}" \
    -H "Content-Type: application/json" \
    -H "Accept: application/json" \
    -b "${COOKIES}" -c "${COOKIES}" \
    ${body:+-d "${body}"} \
    "${API}${path}"
}

# ── 1. Sign up (first user auto-claims instance_admin) ────────────────────────
echo "1. Creating first admin account..."
SIGNUP_RESP=$(curl -sf \
  -X POST \
  -H "Content-Type: application/json" \
  -H "Accept: application/json" \
  -c "${COOKIES}" \
  -d "{\"email\":\"${EMAIL}\",\"password\":\"${PASSWORD}\",\"name\":\"Admin\"}" \
  "${API}/auth/sign-up/email")

echo "   Signup response: $(echo "${SIGNUP_RESP}" | jq -r '.user.email // "error"')"

# ── 2. Sign in to get session cookies ────────────────────────────────────────
echo "2. Signing in..."
SIGNIN_RESP=$(curl -sf \
  -X POST \
  -H "Content-Type: application/json" \
  -H "Accept: application/json" \
  -c "${COOKIES}" -b "${COOKIES}" \
  -d "{\"email\":\"${EMAIL}\",\"password\":\"${PASSWORD}\"}" \
  "${API}/auth/sign-in/email")

USER_ID=$(echo "${SIGNIN_RESP}" | jq -r '.user.id // empty')
if [[ -z "${USER_ID}" ]]; then
  echo "ERROR: sign-in failed. Response: ${SIGNIN_RESP}"
  exit 1
fi
echo "   Signed in as user: ${USER_ID}"

# ── 3. Create company ─────────────────────────────────────────────────────────
echo "3. Creating company: ${COMPANY_NAME}..."
COMPANY_RESP=$(api POST /companies "{\"name\":\"${COMPANY_NAME}\"}")
COMPANY_ID=$(echo "${COMPANY_RESP}" | jq -r '.id // empty')

if [[ -z "${COMPANY_ID}" ]]; then
  echo "ERROR: company creation failed. Response: ${COMPANY_RESP}"
  exit 1
fi
echo "   Company created: ${COMPANY_ID}"

# ── 4. Set human-in-the-loop recruitment (schema default is already true in
#       this fork; this PATCH is a belt-and-suspenders safeguard) ─────────────
echo "4. Enabling board approval for new agent hires..."
PATCH_RESP=$(api PATCH "/companies/${COMPANY_ID}" \
  '{"requireBoardApprovalForNewAgents":true}')
echo "   requireBoardApprovalForNewAgents: $(echo "${PATCH_RESP}" | jq -r '.requireBoardApprovalForNewAgents')"

# ── 5. Create CEO agent ───────────────────────────────────────────────────────
echo "5. Creating CEO agent (adapter: ${ADAPTER_TYPE})..."

# The CEO role gets canCreateAgents=true automatically.
# Default instructions come from server/src/onboarding-assets/ceo/AGENTS.md.
CEO_BODY=$(jq -nc \
  --arg name "CEO" \
  --arg role "ceo" \
  --arg adapterType "${ADAPTER_TYPE}" \
  '{
    name: $name,
    role: $role,
    adapterType: $adapterType,
    adapterConfig: {}
  }')

CEO_RESP=$(api POST "/companies/${COMPANY_ID}/agents" "${CEO_BODY}")
CEO_ID=$(echo "${CEO_RESP}" | jq -r '.id // empty')

if [[ -z "${CEO_ID}" ]]; then
  echo "ERROR: CEO creation failed. Response: ${CEO_RESP}"
  echo ""
  echo "This may fail if requireBoardApprovalForNewAgents=true forces the hire"
  echo "through the /agent-hires route. Complete the onboarding wizard in the UI"
  echo "instead, then approve the hire in the Board Approvals page."
  exit 1
fi
echo "   CEO agent created: ${CEO_ID}"

# ── 6. Summary ────────────────────────────────────────────────────────────────
echo ""
echo "=== Seed complete ==="
echo ""
echo "  Company ID:   ${COMPANY_ID}"
echo "  CEO agent ID: ${CEO_ID}"
echo "  Admin email:  ${EMAIL}"
echo ""
echo "Next steps:"
echo "  1. Set PAPERCLIP_AUTH_DISABLE_SIGN_UP=true in .env.hermes"
echo "     and restart: docker compose -f docker-compose.hermes.yml up -d"
echo "  2. Open ${PAPERCLIP_URL} and sign in to verify."
echo "  3. In Company Settings, confirm 'Require board approval for new agents' is ON."
echo "  4. To use Hermes: create a new agent with Adapter Type → 'Hermes Agent',"
echo "     set the instructions file path, and run the environment test."
echo "  5. When the CEO recruits a new agent, it will appear as 'pending_approval'."
echo "     Approve it in the Board Approvals page to activate it."
