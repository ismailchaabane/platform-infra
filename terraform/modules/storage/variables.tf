variable "name_prefix" {
  description = "Lowercase letters/digits only; a 6-char random suffix is appended (24 chars max total)."
  type        = string
  default     = "stplatform"
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "containers" {
  type    = list(string)
  default = ["db-backups", "mlflow-artifacts", "training-data"]
}

variable "tags" {
  type = map(string)
}
