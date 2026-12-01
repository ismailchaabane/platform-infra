output "backend_hcl" {
  description = "Paste into envs/prod/backend.hcl"
  value       = <<-EOT
    resource_group_name  = "${azurerm_resource_group.tfstate.name}"
    storage_account_name = "${azurerm_storage_account.tfstate.name}"
    container_name       = "${azurerm_storage_container.tfstate.name}"
    key                  = "prod.terraform.tfstate"
  EOT
}

# Values for the GitHub Actions secrets used by .github/workflows/vm-power.yml.
output "github_actions_azure" {
  value = {
    AZURE_CLIENT_ID       = azurerm_user_assigned_identity.github_vm_power.client_id
    AZURE_TENANT_ID       = azurerm_user_assigned_identity.github_vm_power.tenant_id
    AZURE_SUBSCRIPTION_ID = data.azurerm_subscription.current.subscription_id
  }
}
