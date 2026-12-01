variable "name" {
  type = string
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "subnet_id" {
  type = string
}

variable "size" {
  type    = string
  default = "Standard_D2s_v3"
}

variable "zone" {
  description = "Availability zone (\"1\", \"2\", \"3\"). Change it if Spot capacity is short in one zone."
  type        = string
  default     = "1"
}

variable "spot" {
  description = "Run as an Azure Spot VM (much cheaper, can be evicted)."
  type        = bool
  default     = true
}

variable "admin_username" {
  type    = string
  default = "azureuser"
}

variable "ssh_public_key" {
  description = "Contents of your SSH public key."
  type        = string
}

variable "os_disk_size_gb" {
  type    = number
  default = 64
}

variable "os_disk_type" {
  type    = string
  default = "StandardSSD_LRS"
}

variable "dns_label" {
  description = "Public DNS label: <label>.<region>.cloudapp.azure.com. Must be unique in the region."
  type        = string
}

variable "custom_data" {
  description = "Rendered cloud-init (plain text; the module base64-encodes it)."
  type        = string
}

variable "auto_shutdown_time" {
  description = "Daily shutdown time as HHMM, or null to disable."
  type        = string
  default     = "2300"
}

variable "auto_shutdown_timezone" {
  type    = string
  default = "Romance Standard Time" # Madrid / Paris
}

variable "tags" {
  type = map(string)
}
