resource "github_repository_deploy_key" "flux_system" {
  title      = "flux-system-awroberts"
  repository = var.github_repository
  key        = var.flux_deploy_key_pub
  read_only  = true
}
