terraform {
  required_version = ">= 1.6"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}

# ─────────────────────────────────────────────────────────────────────────────
# GCP APIs
# ─────────────────────────────────────────────────────────────────────────────

locals {
  required_apis = toset([
    "compute.googleapis.com",
    "artifactregistry.googleapis.com",
    "secretmanager.googleapis.com",
    "cloudbuild.googleapis.com",
    "iam.googleapis.com",
  ])
}

resource "google_project_service" "apis" {
  for_each                   = local.required_apis
  service                    = each.value
  disable_on_destroy         = false
  disable_dependent_services = false
}

# ─────────────────────────────────────────────────────────────────────────────
# Artifact Registry
# ─────────────────────────────────────────────────────────────────────────────

resource "google_artifact_registry_repository" "paperclip" {
  depends_on    = [google_project_service.apis]
  location      = var.region
  repository_id = "paperclip"
  description   = "Docker images for Paperclip / Hermes"
  format        = "DOCKER"
}

# ─────────────────────────────────────────────────────────────────────────────
# Secret Manager
# ─────────────────────────────────────────────────────────────────────────────

resource "google_secret_manager_secret" "better_auth_secret" {
  depends_on = [google_project_service.apis]
  secret_id  = "paperclip-better-auth-secret"
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "better_auth_secret" {
  secret      = google_secret_manager_secret.better_auth_secret.id
  secret_data = var.better_auth_secret
}

resource "google_secret_manager_secret" "secrets_master_key" {
  depends_on = [google_project_service.apis]
  secret_id  = "paperclip-secrets-master-key"
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "secrets_master_key" {
  secret      = google_secret_manager_secret.secrets_master_key.id
  secret_data = var.secrets_master_key
}

resource "google_secret_manager_secret" "anthropic_api_key" {
  count      = var.anthropic_api_key != "" ? 1 : 0
  depends_on = [google_project_service.apis]
  secret_id  = "paperclip-anthropic-api-key"
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "anthropic_api_key" {
  count   = var.anthropic_api_key != "" ? 1 : 0
  secret  = google_secret_manager_secret.anthropic_api_key[0].id
  secret_data = var.anthropic_api_key
}

resource "google_secret_manager_secret" "openai_api_key" {
  count      = var.openai_api_key != "" ? 1 : 0
  depends_on = [google_project_service.apis]
  secret_id  = "paperclip-openai-api-key"
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "openai_api_key" {
  count   = var.openai_api_key != "" ? 1 : 0
  secret  = google_secret_manager_secret.openai_api_key[0].id
  secret_data = var.openai_api_key
}

# Hermes credential files — optional, stored in Secret Manager so the VM
# can write them into HERMES_HOME (/paperclip/hermes) on every boot without
# interactive 'hermes setup'. Leave hermes_env/hermes_config_yaml blank on
# the first deploy; populate after capturing the files from 'hermes setup'.

resource "google_secret_manager_secret" "hermes_env" {
  count      = var.hermes_env != "" ? 1 : 0
  depends_on = [google_project_service.apis]
  secret_id  = "paperclip-hermes-env"
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "hermes_env" {
  count       = var.hermes_env != "" ? 1 : 0
  secret      = google_secret_manager_secret.hermes_env[0].id
  secret_data = var.hermes_env
}

resource "google_secret_manager_secret" "hermes_config_yaml" {
  count      = var.hermes_config_yaml != "" ? 1 : 0
  depends_on = [google_project_service.apis]
  secret_id  = "paperclip-hermes-config-yaml"
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "hermes_config_yaml" {
  count       = var.hermes_config_yaml != "" ? 1 : 0
  secret      = google_secret_manager_secret.hermes_config_yaml[0].id
  secret_data = var.hermes_config_yaml
}

# ─────────────────────────────────────────────────────────────────────────────
# Service Account + IAM
# ─────────────────────────────────────────────────────────────────────────────

resource "google_service_account" "paperclip" {
  depends_on   = [google_project_service.apis]
  account_id   = "paperclip-vm"
  display_name = "Paperclip VM service account"
  description  = "Used by the Paperclip Compute Engine VM to read secrets and pull images."
}

# Read secrets from Secret Manager.
resource "google_project_iam_member" "paperclip_secret_accessor" {
  project = var.project_id
  role    = "roles/secretmanager.secretAccessor"
  member  = "serviceAccount:${google_service_account.paperclip.email}"
}

# Pull Docker images from Artifact Registry.
resource "google_project_iam_member" "paperclip_ar_reader" {
  project = var.project_id
  role    = "roles/artifactregistry.reader"
  member  = "serviceAccount:${google_service_account.paperclip.email}"
}

# Allow the VM to write Cloud Build logs (used by build-and-push.sh).
resource "google_project_iam_member" "paperclip_logs_writer" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.paperclip.email}"
}

# ─────────────────────────────────────────────────────────────────────────────
# Networking
# ─────────────────────────────────────────────────────────────────────────────

resource "google_compute_address" "paperclip" {
  depends_on = [google_project_service.apis]
  name       = "paperclip-ip"
  region     = var.region
  description = "Static external IP for the Paperclip VM"
}

# Allow HTTP + HTTPS from the internet (Caddy handles TLS termination).
resource "google_compute_firewall" "paperclip_web" {
  depends_on = [google_project_service.apis]
  name       = "paperclip-web"
  network    = var.vpc_network
  direction  = "INGRESS"
  priority   = 1000

  allow {
    protocol = "tcp"
    ports    = ["80", "443"]
  }

  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["paperclip"]
}

# SSH restricted to a specific CIDR.
resource "google_compute_firewall" "paperclip_ssh" {
  depends_on = [google_project_service.apis]
  name       = "paperclip-ssh"
  network    = var.vpc_network
  direction  = "INGRESS"
  priority   = 1000

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = [var.ssh_source_cidr]
  target_tags   = ["paperclip"]
}

# ─────────────────────────────────────────────────────────────────────────────
# Persistent data disk
# ─────────────────────────────────────────────────────────────────────────────

resource "google_compute_disk" "paperclip_data" {
  depends_on  = [google_project_service.apis]
  name        = "paperclip-data"
  type        = "pd-balanced"
  zone        = var.zone
  size        = var.data_disk_size_gb
  description = "Persistent disk for /opt/paperclip (Postgres data + Paperclip app data)"
}

# ─────────────────────────────────────────────────────────────────────────────
# Compute Engine VM
# ─────────────────────────────────────────────────────────────────────────────

locals {
  image_full    = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.paperclip.repository_id}/${var.image_name}:${var.image_tag}"
  public_url    = var.paperclip_domain != "" ? "https://${var.paperclip_domain}" : "http://${google_compute_address.paperclip.address}:3100"
  compose_profile = var.enable_tls && var.paperclip_domain != "" ? "--profile tls" : ""
}

resource "google_compute_instance" "paperclip" {
  depends_on   = [google_project_service.apis]
  name         = "paperclip"
  machine_type = var.machine_type
  zone         = var.zone
  tags         = ["paperclip"]

  description = "Paperclip / Hermes AI agent orchestration"

  boot_disk {
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
      size  = var.boot_disk_size_gb
      type  = "pd-balanced"
    }
    auto_delete = true
  }

  # Persistent data disk — survives VM recreation.
  attached_disk {
    source      = google_compute_disk.paperclip_data.id
    device_name = "paperclip-data"
    mode        = "READ_WRITE"
  }

  network_interface {
    network = var.vpc_network
    access_config {
      nat_ip = google_compute_address.paperclip.address
    }
  }

  service_account {
    email  = google_service_account.paperclip.email
    # cloud-platform gives access to all GCP services gated by IAM above.
    scopes = ["cloud-platform"]
  }

  metadata = {
    startup-script = templatefile("${path.module}/startup-script.sh.tftpl", {
      region                        = var.region
      project_id                    = var.project_id
      ar_repo                       = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.paperclip.repository_id}"
      image_full                    = local.image_full
      paperclip_domain              = var.paperclip_domain
      public_url                    = local.public_url
      compose_profile               = local.compose_profile
      better_auth_secret_name       = google_secret_manager_secret.better_auth_secret.secret_id
      secrets_master_key_name       = google_secret_manager_secret.secrets_master_key.secret_id
      anthropic_api_key_secret_name = var.anthropic_api_key != "" ? google_secret_manager_secret.anthropic_api_key[0].secret_id : ""
      openai_api_key_secret_name    = var.openai_api_key != "" ? google_secret_manager_secret.openai_api_key[0].secret_id : ""
      # Hermes credential files — written to HERMES_HOME on boot when present.
      hermes_env_secret_name        = var.hermes_env != "" ? google_secret_manager_secret.hermes_env[0].secret_id : ""
      hermes_config_yaml_secret_name = var.hermes_config_yaml != "" ? google_secret_manager_secret.hermes_config_yaml[0].secret_id : ""
      # File contents are base64-encoded here so the startup script can safely
      # decode them without heredoc-escaping concerns.
      compose_file_b64 = base64encode(file("${path.module}/../docker-compose.hermes.yml"))
      caddyfile_b64    = base64encode(file("${path.module}/../Caddyfile"))
    })
  }

  # Allow stopping for maintenance.
  allow_stopping_for_update = true

  lifecycle {
    # Changing the startup script should NOT force-replace the VM (it only
    # runs on first boot). To re-run it: gcloud compute ssh paperclip --command
    # "sudo google_metadata_script_runner startup"
    ignore_changes = [metadata["startup-script"]]
  }
}
