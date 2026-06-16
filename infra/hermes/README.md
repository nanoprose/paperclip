# Paperclip — Hermes-ready GCP deployment

Reproducible infrastructure-as-code for running your Paperclip fork on a single
GCP Compute Engine VM with the `hermes_local` adapter wired in.

## Architecture

```
GCP project
 ├─ Artifact Registry  ── paperclip-hermes:<git-sha>   (built off-VM via Cloud Build)
 ├─ Secret Manager     ── better-auth-secret, secrets-master-key, anthropic-api-key
 ├─ Static external IP ── A record → your domain
 └─ Compute Engine e2-small (Ubuntu 24.04 LTS)
     ├─ persistent data disk (30 GB) mounted at /opt/paperclip
     └─ docker compose:
         ├─ caddy      :80/:443  → automatic HTTPS, WS upgrade  [profile: tls]
         ├─ paperclip  :3100     → hermes CLI baked in; /paperclip bind-mounted
         └─ db         :5432     → postgres:17-alpine, /opt/paperclip/pgdata volume
firewall: 80/443 open to internet;  22 restricted to your IP
```

**Key design decisions:**
- Build happens off-VM (Cloud Build E2_HIGHCPU_8) because `pnpm build` (Vite) OOMs an e2-small.
- All persistent state (Postgres + app data + secrets master key) lives on the
  data disk — it survives VM recreation. Terraform re-attaches it on the new VM.
- No nginx. Caddy gives automatic Let's Encrypt + WebSocket upgrade out of the box.
- Secrets stay in Secret Manager; the startup script materialises them into `.env.hermes`
  on every boot.

---

## How Hermes fits in

The `hermes_local` adapter is **already first-class in Paperclip** (`server/src/adapters/registry.ts`).
It works by:

1. Paperclip spawns the `hermes` **CLI binary** as an agent subprocess.
2. Hermes calls **back** into Paperclip's REST API using auto-injected env vars:
   - `PAPERCLIP_API_KEY` — agent JWT (generated per-run by the adapter)
   - `PAPERCLIP_RUN_ID` — correlates output with the run record
3. The adapter selects the binary via `adapterConfig.command` (or the `hermes` command
   on PATH is the default).

So "Hermes-ready" = **the `hermes` binary is on `PATH` inside the container**.
This is done at build time via the `HERMES_INSTALL_CMD` Docker build arg.

### Installing the Hermes CLI at build time

The Nous Research Hermes installer is heavyweight and stateful — it provisions its own
Python 3.11 venv + uv + Node and generates a launcher hardcoded with an absolute venv
path. This has two design consequences for our image:

1. **Fixed install dir:** `HERMES_INSTALL_DIR=/usr/local/lib/hermes-agent` — must NOT
   be under `/paperclip` (that path is shadowed by the persistent bind-mount at runtime).
2. **Non-interactive flags:** `--non-interactive --skip-setup --skip-browser` so the
   Docker build doesn't wait for prompts or browser auth.

Set `hermes_install_cmd` in `terraform/terraform.tfvars` to the value already
pre-filled in `terraform/terraform.tfvars.example`:

```bash
hermes_install_cmd = "curl -fsSL https://hermes-agent.nousresearch.com/install.sh | \
  HERMES_INSTALL_DIR=/usr/local/lib/hermes-agent HERMES_HOME=/opt/hermes-seed \
  bash -s -- --non-interactive --skip-setup --skip-browser"
```

The build script passes it as `--build-arg HERMES_INSTALL_CMD=...` to the Dockerfile,
which installs, creates a `/usr/local/bin/hermes` symlink, and asserts `command -v hermes`.
Leave `hermes_install_cmd` empty to build without Hermes (all other adapters still work).

After building, verify the binary is present:
```bash
docker run --rm <image> bash -lc \
  'command -v hermes && ls /usr/local/lib/hermes-agent/venv/bin/hermes'
```

### Hermes credentials — zero-touch via Secret Manager

The image ships the Hermes **code/venv** at build time but no credentials (we install
with `--skip-setup`). Credentials are materialized from Secret Manager on every VM
boot so the container starts fully configured:

```
Secret Manager:  paperclip-hermes-env        → /opt/paperclip/hermes/.env
                 paperclip-hermes-config-yaml → /opt/paperclip/hermes/config.yaml
bind-mount:      /opt/paperclip/hermes        → /paperclip/hermes (= HERMES_HOME)
```

**"Capture once, then zero-touch" flow:**

1. **First deploy:** leave `hermes_env` and `hermes_config_yaml` blank in `terraform.tfvars`.
   The startup script will log a reminder that the secrets are not yet set.
2. **One-time setup:** SSH into the VM and run:
   ```bash
   docker compose -f /opt/paperclip-infra/docker-compose.hermes.yml \
     exec paperclip hermes setup
   ```
   This writes credentials into `/opt/paperclip/hermes/` (HERMES_HOME on the persistent disk).
3. **Capture the files:**
   ```bash
   cat /opt/paperclip/hermes/.env          # → paste as hermes_env in terraform.tfvars
   cat /opt/paperclip/hermes/config.yaml   # → paste as hermes_config_yaml (if present)
   ```
4. **Re-apply Terraform:** `terraform apply` stores the values in Secret Manager.
   From now on every boot/VM-recreate writes them automatically — no SSH needed.

> `HERMES_HOME=/paperclip/hermes` is set in both the container `ENV` and the
> generated `.env.hermes` file, so Hermes always writes sessions, skills, cron, and
> logs to the persistent volume. The baked-in venv at `/usr/local/lib/hermes-agent`
> is read-only inside the container.

---

## Quickstart

### Prerequisites

- `gcloud` CLI authenticated: `gcloud auth login && gcloud auth application-default login`
- `terraform >= 1.6`: `brew install terraform` or `tfenv install 1.9.0`
- A GCP project with billing enabled

### 1. Configure

```bash
cd infra/hermes
cp terraform/terraform.tfvars.example terraform/terraform.tfvars
# Edit terraform.tfvars:
#   - project_id, region, zone
#   - paperclip_domain + enable_tls=true  (or leave domain blank for private)
#   - better_auth_secret  (openssl rand -hex 32)
#   - secrets_master_key  (openssl rand -base64 32)
#   - anthropic_api_key
#   - hermes_install_cmd  (if Hermes CLI is available)
```

### 2. Bootstrap (one command)

```bash
bash scripts/bootstrap.sh
```

This:
1. Enables GCP APIs.
2. Builds + pushes the Docker image via Cloud Build.
3. Runs `terraform apply` (provisions VM, disk, secrets, firewall, static IP, Artifact Registry).
4. The VM's startup script installs Docker, mounts the data disk, pulls secrets from
   Secret Manager, and runs `docker compose up -d`.

### 3. Create DNS A record

```
paperclip.example.com → <vm_external_ip from terraform output>
```

### 4. First admin + onboarding

Wait ~60 seconds for Caddy to obtain a TLS cert, then:

1. Visit `https://paperclip.example.com` and sign up. The **first signup auto-claims
   `instance_admin`**.
2. Run the in-app onboarding wizard to create your company and CEO agent.
3. Lock sign-ups: set `PAPERCLIP_AUTH_DISABLE_SIGN_UP=true` in `.env.hermes` on the VM
   and restart:
   ```bash
   gcloud compute ssh paperclip --zone=us-central1-a
   cd /opt/paperclip-infra
   # Edit .env.hermes, then:
   docker compose -f docker-compose.hermes.yml up -d
   ```

Or automate the whole thing:

```bash
bash scripts/seed-company.sh \
  --url   https://paperclip.example.com \
  --email admin@example.com \
  --pass  "StrongPassword123!" \
  --company "My Company"
```

### 5. Create a Hermes agent

1. In the UI, go to **Agents → New Agent**.
2. Set **Adapter Type** → **Hermes Agent** (`hermes_local`).
3. Set the **Instructions file path** (absolute path inside the container, e.g.
   `/paperclip/instances/default/agents/<id>/AGENTS.md`). This becomes the Hermes
   system prompt.
4. Save and use **Test Environment** to verify the `hermes` binary is found.
5. Assign the agent a task and watch the heartbeat run.

---

## CEO recruitment vs. Skills pool — key concepts

### Recruitment (who exists)

The **CEO** is a role (`role: "ceo"`) — the only role with `canCreateAgents: true` by default.
It hires autonomously by calling `POST /api/companies/:id/agent-hires` via its built-in
`paperclip-create-agent` skill: it authors a full agent config (role, instructions, adapter,
reporting line, desired skills) and submits it.

With `requireBoardApprovalForNewAgents = true` (the default in this fork), the new agent is
created in **`pending_approval`** — inert until a human approves it in the Board Approvals
page. Approval flips it to `idle` and it starts executing. Rejection terminates it.

This means: **the CEO proposes-and-acts autonomously; you confirm-to-go-live.** This is
the "human-in-the-loop" recruiting mode. To make it fully autonomous (no approval gate),
turn the flag off in Company Settings.

> Your old "aiDa recruiter agent" idea maps exactly to the CEO role. You don't need
> a separate recruiter agent.

### Skills pool (what an agent knows)

A **skill** is a Markdown capability package (`SKILL.md` + optional `references/`, `scripts/`).
Skills live in a shared, versioned **company skill library** (mutable, per-company pool in
the DB). Three ingestion paths:

- **Catalog install** — from the shipped `packages/skills-catalog/` (read-only, versioned).
- **External import** — from skills.sh, GitHub, URL, or local path.
- **Project scan** — harvests `SKILL.md` files that agents drop on disk into the pool.

Agents can **enrich the pool at runtime**: create new skill versions, comment, and star
(attributed via `authorAgentId`). This is the "tap → pool → enrich" flow you described.

**Recruiting vs. skilling in one line:**
- If the right *report* doesn't exist → CEO *hires* one (approval gate applies).
- If an *existing* agent lacks a *capability* → it acquires/authors a *skill* from the pool
  (no hire, no approval gate).

The CEO's own playbook (`server/src/onboarding-assets/ceo/AGENTS.md`) encodes this:
> "If the right report doesn't exist yet, use the `paperclip-create-agent` skill to hire
> one before delegating."

---

## Operations runbook

### View logs
```bash
gcloud compute ssh paperclip --zone=us-central1-a
docker compose -f /opt/paperclip-infra/docker-compose.hermes.yml logs -f
```

### Update the image (rolling deploy)
```bash
# 1. Build and push a new image
bash scripts/build-and-push.sh --project my-gcp-project

# 2. Pull and restart on the VM (zero-DB-downtime; Postgres keeps running)
gcloud compute ssh paperclip --zone=us-central1-a --command \
  'cd /opt/paperclip-infra && \
   docker compose -f docker-compose.hermes.yml pull paperclip && \
   docker compose -f docker-compose.hermes.yml up -d --no-deps paperclip'
```

### Backup database manually
```bash
# Paperclip's built-in backup runs every 60 min to /opt/paperclip/backups.
# To trigger an immediate backup from the host:
docker compose -f /opt/paperclip-infra/docker-compose.hermes.yml \
  exec db pg_dump -U paperclip paperclip | gzip > /opt/paperclip/backups/manual-$(date +%F).sql.gz
```

### Resize the data disk
```bash
# 1. Edit data_disk_size_gb in terraform.tfvars, then:
terraform -chdir=terraform apply -var-file=terraform/terraform.tfvars
# 2. On the VM: resize the filesystem (disk auto-grows, fs must be told)
gcloud compute ssh paperclip --zone=us-central1-a --command \
  'sudo resize2fs /dev/disk/by-id/google-paperclip-data'
```

### Recreate the VM (data survives)
```bash
# The persistent data disk is separate — just destroy and re-apply the VM.
terraform -chdir=terraform destroy -target=google_compute_instance.paperclip -var-file=terraform/terraform.tfvars
terraform -chdir=terraform apply -var-file=terraform/terraform.tfvars
# The startup script re-mounts the disk and restarts the stack.
```

### Split Hermes into its own container (future path)

When Hermes grows into a standalone HTTP service, convert to this topology:

```yaml
# docker-compose.hermes.yml (future)
  hermes:
    image: ${HERMES_IMAGE}
    environment:
      PAPERCLIP_API_URL: http://paperclip:3100
    # Hermes calls back to Paperclip via the shared compose network.
```

In the agent config, set `adapterType: http` and point `adapterConfig.url` at
`http://hermes:<port>`. No Paperclip server code changes are needed.

---

## File reference

| File | Purpose |
|---|---|
| `docker-compose.hermes.yml` | Production compose (Paperclip + Postgres + Caddy) |
| `Caddyfile` | Reverse proxy with auto-HTTPS and WS support |
| `.env.hermes.example` | All env vars with Hermes-ready defaults |
| `terraform/main.tf` | All GCP resources |
| `terraform/variables.tf` | Input variables |
| `terraform/outputs.tf` | Outputs (IP, URL, next steps) |
| `terraform/terraform.tfvars.example` | Template for your values |
| `terraform/startup-script.sh.tftpl` | VM boot script (Docker install, disk mount, compose up) |
| `scripts/bootstrap.sh` | One-shot: enable APIs + build + terraform apply |
| `scripts/build-and-push.sh` | Build image via Cloud Build + push to Artifact Registry |
| `scripts/cloudbuild.yaml` | Cloud Build config (used by build-and-push.sh) |
| `scripts/seed-company.sh` | Optional: API-script first admin + company + CEO agent |

**App changes in this fork:**
| File | Change |
|---|---|
| `Dockerfile` | Non-interactive Hermes CLI install: fixed `HERMES_INSTALL_DIR`, `/usr/local/bin/hermes` symlink, `ENV HERMES_HOME=/paperclip/hermes` |
| `packages/db/src/schema/companies.ts` | `requireBoardApprovalForNewAgents` default `false` → `true` |
| `packages/db/src/migrations/0102_board_approval_default.sql` | `ALTER TABLE companies ALTER COLUMN … SET DEFAULT true` (auto-applied via `PAPERCLIP_MIGRATION_AUTO_APPLY=true`) |
