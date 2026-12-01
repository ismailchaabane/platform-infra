# Identity for GitHub Actions (.github/workflows/vm-power.yml): deallocates the VMs every night and
# starts/stops them on demand. It lives in bootstrap because it must survive `terraform destroy` of prod.
#
# - A user-assigned managed identity, not an app registration: this tenant doesn't let users create apps.
# - OIDC federation: GitHub proves "I am workflow X of repo Y on main"; no password or secret is stored.
# - A custom role that can only read, start and deallocate VMs. It can't create, delete or change anything.

resource "azurerm_user_assigned_identity" "github_vm_power" {
  name                = "id-github-vm-power"
  resource_group_name = azurerm_resource_group.tfstate.name
  location            = azurerm_resource_group.tfstate.location
  tags                = var.tags
}

resource "azurerm_federated_identity_credential" "github_main" {
  name                = "github-${replace(var.github_repo, "/", "-")}-main"
  resource_group_name = azurerm_resource_group.tfstate.name
  parent_id           = azurerm_user_assigned_identity.github_vm_power.id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = "https://token.actions.githubusercontent.com"
  # Only workflows running on the main branch of this repo can use the identity.
  # Newer GitHub repos send the immutable form "owner@<id>/repo@<id>" (see troubleshooting #13).
  subject = "repo:${coalesce(var.github_oidc_repo_claim, var.github_repo)}:ref:refs/heads/main"
}

resource "azurerm_role_definition" "vm_power_operator" {
  name        = "VM Power Operator (platform)"
  scope       = data.azurerm_subscription.current.id
  description = "Read, start and deallocate VMs (plus read-only NIC/IP for status). Nothing else."

  permissions {
    actions = [
      "Microsoft.Resources/subscriptions/resourceGroups/read",
      "Microsoft.Compute/virtualMachines/read",
      "Microsoft.Compute/virtualMachines/instanceView/read",
      "Microsoft.Compute/virtualMachines/start/action",
      "Microsoft.Compute/virtualMachines/deallocate/action",
      # read-only, needed by `az vm list -d` to show power state
      "Microsoft.Network/networkInterfaces/read",
      "Microsoft.Network/publicIPAddresses/read",
    ]
  }

  assignable_scopes = [data.azurerm_subscription.current.id]
}

# Assigned at subscription level so it survives a destroy/rebuild of the prod resource group.
# Safe because the role itself only allows VM read/start/deallocate.
resource "azurerm_role_assignment" "github_vm_power" {
  scope              = data.azurerm_subscription.current.id
  role_definition_id = azurerm_role_definition.vm_power_operator.role_definition_resource_id
  principal_id       = azurerm_user_assigned_identity.github_vm_power.principal_id
  principal_type     = "ServicePrincipal"
}
