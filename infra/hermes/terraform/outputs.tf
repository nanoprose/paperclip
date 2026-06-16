output "vm_external_ip" {
  description = "Static external IP of the Paperclip VM. Create a DNS A record pointing your domain to this IP."
  value       = google_compute_address.paperclip.address
}

output "artifact_registry_repo" {
  description = "Full Artifact Registry repo path. Use this as the base when tagging/pushing images."
  value       = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.paperclip.repository_id}"
}

output "image_full" {
  description = "Full image ref (repo + name + tag) that the VM will pull."
  value       = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.paperclip.repository_id}/${var.image_name}:${var.image_tag}"
}

output "vm_service_account" {
  description = "Email of the VM service account (used for Secret Manager and Artifact Registry access)."
  value       = google_service_account.paperclip.email
}

output "paperclip_url" {
  description = "Expected public URL of Paperclip after DNS propagation."
  value       = var.paperclip_domain != "" ? "https://${var.paperclip_domain}" : "http://${google_compute_address.paperclip.address}:3100"
}

output "next_steps" {
  description = "Post-deploy checklist."
  value       = <<-EOT
    1. Create a DNS A record:  ${var.paperclip_domain != "" ? var.paperclip_domain : "<your-domain>"}  →  ${google_compute_address.paperclip.address}
    2. Wait ~1 min for Caddy to provision the TLS cert, then visit: ${var.paperclip_domain != "" ? "https://${var.paperclip_domain}" : "http://${google_compute_address.paperclip.address}:3100"}
    3. Sign up for the first admin account (it auto-claims instance_admin).
    4. Set PAPERCLIP_AUTH_DISABLE_SIGN_UP=true in .env.hermes and run: docker compose up -d
    5. Complete the in-app onboarding wizard to create your company and CEO agent.
    6. Optionally run: bash infra/hermes/scripts/seed-company.sh (to script steps 3-5 via API).
    7. In Company Settings, verify "Require board approval for new agents" is ON (default in this fork).
    8. Create a Hermes agent: Adapter Type → "Hermes Agent"; test the environment from the agent settings.
  EOT
}
