variable "project_id" {
  description = "GCP project ID where all resources will be created."
  type        = string
}

variable "region" {
  description = "GCP region (e.g. us-central1). Also used as Artifact Registry location."
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "GCP zone for the Compute Engine VM and persistent disk (must be within var.region)."
  type        = string
  default     = "us-central1-a"
}

variable "image_name" {
  description = "Name of the Docker image in Artifact Registry (without tag)."
  type        = string
  default     = "paperclip-hermes"
}

variable "image_tag" {
  description = "Docker image tag to deploy."
  type        = string
  default     = "latest"
}

variable "machine_type" {
  description = "Compute Engine machine type for the Paperclip VM."
  type        = string
  default     = "e2-small"
}

variable "boot_disk_size_gb" {
  description = "Size of the VM boot disk in GB (OS + Docker images)."
  type        = number
  default     = 20
}

variable "data_disk_size_gb" {
  description = "Size of the persistent data disk in GB (Postgres + /paperclip volume)."
  type        = number
  default     = 30
}

variable "ssh_source_cidr" {
  description = "CIDR allowed to reach port 22 for SSH. Use your office/home IP, e.g. '203.0.113.1/32'."
  type        = string
  default     = "0.0.0.0/0"
}

variable "paperclip_domain" {
  description = "Public domain for Paperclip (e.g. paperclip.example.com). Used for Caddy TLS, public URL, and the .env.hermes on the VM. Leave empty for private/Tailscale deployments."
  type        = string
  default     = ""
}

variable "better_auth_secret" {
  description = "Secret value for BETTER_AUTH_SECRET. Generate with: openssl rand -hex 32. Stored in Secret Manager."
  type        = string
  sensitive   = true
}

variable "secrets_master_key" {
  description = "Encryption master key for Paperclip's local_encrypted secrets provider. Generate with: openssl rand -base64 32. Stored in Secret Manager."
  type        = string
  sensitive   = true
}

variable "anthropic_api_key" {
  description = "Anthropic API key for Claude / hermes_local adapter. Stored in Secret Manager."
  type        = string
  sensitive   = true
  default     = ""
}

variable "openai_api_key" {
  description = "OpenAI API key (optional; needed only if Codex adapter is used). Stored in Secret Manager."
  type        = string
  sensitive   = true
  default     = ""
}

variable "hermes_install_cmd" {
  description = "Shell command to install the Hermes CLI inside the Docker image (passed as --build-arg to docker build). Recommended non-interactive form: 'curl -fsSL https://hermes-agent.nousresearch.com/install.sh | HERMES_INSTALL_DIR=/usr/local/lib/hermes-agent HERMES_HOME=/opt/hermes-seed bash -s -- --non-interactive --skip-setup --skip-browser'. Leave empty to skip."
  type        = string
  default     = ""
}

variable "hermes_env" {
  description = "Contents of the Hermes .env file (typically ~/.hermes/.env after running 'hermes setup' interactively once). Stored in Secret Manager and written to HERMES_HOME/.env on every boot. Leave empty on first deploy; fill after capturing the file from a one-time 'docker compose exec paperclip hermes setup'."
  type        = string
  sensitive   = true
  default     = ""
}

variable "hermes_config_yaml" {
  description = "Contents of the Hermes config.yaml file (typically ~/.hermes/config.yaml after 'hermes setup'). Stored in Secret Manager and written to HERMES_HOME/config.yaml on every boot. Leave empty if not needed."
  type        = string
  sensitive   = true
  default     = ""
}

variable "enable_tls" {
  description = "Set to true to enable the Caddy TLS profile (requires paperclip_domain to be set)."
  type        = bool
  default     = false
}

variable "vpc_network" {
  description = "VPC network name for the VM and firewall rules."
  type        = string
  default     = "default"
}
