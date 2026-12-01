resource "azurerm_public_ip" "this" {
  name                = "pip-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  allocation_method   = "Static" # kept through deallocation / Spot eviction, so DNS keeps working
  sku                 = "Standard"
  zones               = [var.zone]
  domain_name_label   = var.dns_label
  tags                = var.tags
}

resource "azurerm_network_interface" "this" {
  name                = "nic-${var.name}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = var.tags

  ip_configuration {
    name                          = "primary"
    subnet_id                     = var.subnet_id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.this.id
  }

  lifecycle {
    # A zonal public IP is replaced when the zone changes, and Azure refuses to delete it
    # while this NIC still holds it. Replacing the NIC too makes Terraform remove the NIC first.
    replace_triggered_by = [azurerm_public_ip.this.id]
  }
}

resource "azurerm_linux_virtual_machine" "this" {
  name                  = "vm-${var.name}"
  computer_name         = var.name
  location              = var.location
  resource_group_name   = var.resource_group_name
  size                  = var.size
  zone                  = var.zone
  network_interface_ids = [azurerm_network_interface.this.id]

  admin_username                  = var.admin_username
  disable_password_authentication = true

  admin_ssh_key {
    username   = var.admin_username
    public_key = var.ssh_public_key
  }

  # Spot: an evicted VM is deallocated (disk and IP kept), never deleted.
  priority        = var.spot ? "Spot" : "Regular"
  eviction_policy = var.spot ? "Deallocate" : null
  max_bid_price   = var.spot ? -1 : null # -1 = never evicted over price, only over capacity

  # Trusted Launch
  secure_boot_enabled = true
  vtpm_enabled        = true

  # Serial console + boot log (az vm boot-diagnostics get-boot-log), in Azure-managed storage.
  # Without it a VM stuck at boot is a black box.
  boot_diagnostics {}

  os_disk {
    name                 = "osdisk-${var.name}"
    caching              = "ReadWrite"
    storage_account_type = var.os_disk_type
    disk_size_gb         = var.os_disk_size_gb
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  custom_data = base64encode(var.custom_data)

  tags = var.tags

  lifecycle {
    # cloud-init only runs on first boot; editing it later must not rebuild a live node.
    ignore_changes = [custom_data, source_image_reference]
  }
}

resource "azurerm_dev_test_global_vm_shutdown_schedule" "this" {
  count                 = var.auto_shutdown_time == null ? 0 : 1
  virtual_machine_id    = azurerm_linux_virtual_machine.this.id
  location              = var.location
  enabled               = true
  daily_recurrence_time = var.auto_shutdown_time
  timezone              = var.auto_shutdown_timezone

  notification_settings {
    enabled = false
  }

  tags = var.tags
}
