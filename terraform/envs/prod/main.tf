resource "azurerm_resource_group" "this" {
  name     = "rg-${var.name}-prod"
  location = var.location
  tags     = var.tags
}

module "network" {
  source = "../../modules/network"

  name                = var.name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  admin_cidrs         = var.admin_cidrs
  tags                = var.tags
}

module "nodes" {
  source   = "../../modules/vm"
  for_each = var.nodes

  name                = each.key
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = module.network.subnet_id

  size = each.value.size
  zone = each.value.zone
  spot = each.value.spot

  admin_username     = var.admin_username
  ssh_public_key     = file(pathexpand(var.ssh_public_key_path))
  dns_label          = "${var.dns_prefix}-${each.key}"
  auto_shutdown_time = var.auto_shutdown_time

  custom_data = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    hostname = each.key
  })

  tags = merge(var.tags, { role = each.value.role })
}

module "storage" {
  source = "../../modules/storage"

  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}
