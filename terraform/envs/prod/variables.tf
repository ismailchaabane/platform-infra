variable "subscription_id" {
  description = "Azure for Students subscription ID."
  type        = string
}

variable "location" {
  type    = string
  default = "spaincentral"
}

variable "name" {
  description = "Short name used in every resource name."
  type        = string
  default     = "platform"
}

variable "admin_cidrs" {
  description = "Your public IP(s) as CIDR, e.g. [\"203.0.113.7/32\"]. Get it with: curl -s ifconfig.me"
  type        = list(string)
}

variable "admin_username" {
  type    = string
  default = "azureuser"
}

variable "ssh_public_key_path" {
  type    = string
  default = "~/.ssh/id_ed25519.pub"
}

variable "dns_prefix" {
  description = "Prefix for <prefix>-<node>.<region>.cloudapp.azure.com. Must be unique in the region."
  type        = string
}

variable "nodes" {
  description = "k3s nodes. role is \"server\" or \"agent\". Spain Central Spot quota is only 3 vCPUs (DSv3 quota is 4), so only one D2s v3 can be Spot. The server runs the control plane and must not be evicted, so it is regular price; the agent is Spot and its evictions serve as chaos events. Zones are spread so one zone's outage can't take both."
  type = map(object({
    role = string
    size = optional(string, "Standard_D2s_v3")
    zone = optional(string, "1")
    spot = optional(bool, true)
  }))
  default = {
    k3s-server = { role = "server", zone = "1", spot = false }
    k3s-agent  = { role = "agent", zone = "2", spot = true }
  }

  validation {
    condition     = length([for n in values(var.nodes) : n if n.role == "server"]) == 1
    error_message = "Exactly one node must have role = \"server\"."
  }
}

variable "auto_shutdown_time" {
  description = "Daily shutdown time HHMM (Madrid/Paris time), or null to disable. Must be null in Spain Central: Microsoft.DevTestLab/schedules is not offered there."
  type        = string
  default     = null
}

variable "tags" {
  type = map(string)
  default = {
    project = "platform"
    owner   = "ismail"
    env     = "prod"
  }
}
