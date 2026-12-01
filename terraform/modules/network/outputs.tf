output "subnet_id" {
  value = azurerm_subnet.nodes.id
}

output "subnet_cidr" {
  value = var.subnet_cidr
}

output "vnet_id" {
  value = azurerm_virtual_network.this.id
}
