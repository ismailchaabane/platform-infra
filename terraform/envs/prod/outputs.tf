output "resource_group" {
  value = azurerm_resource_group.this.name
}

output "nodes" {
  value = {
    for k, n in module.nodes : k => {
      role       = var.nodes[k].role
      public_ip  = n.public_ip
      private_ip = n.private_ip
      fqdn       = n.fqdn
      ssh        = "ssh ${var.admin_username}@${n.fqdn}"
    }
  }
}

output "storage_account" {
  value = module.storage.account_name
}

# Ready-made Ansible inventory for step 2:
#   terraform output -raw ansible_inventory > ../../../ansible/inventory.ini
output "ansible_inventory" {
  value = join("\n", concat(
    ["[server]"],
    [for k, n in module.nodes : "${k} ansible_host=${n.public_ip} private_ip=${n.private_ip}" if var.nodes[k].role == "server"],
    ["", "[agent]"],
    [for k, n in module.nodes : "${k} ansible_host=${n.public_ip} private_ip=${n.private_ip}" if var.nodes[k].role == "agent"],
    ["", "[k3s:children]", "server", "agent", "", "[k3s:vars]", "ansible_user=${var.admin_username}", ""]
  ))
}
