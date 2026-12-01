variable "subscription_id" {
  description = "Azure for Students subscription ID."
  type        = string
}

variable "location" {
  description = "Azure region (must be in the subscription's allowed regions)."
  type        = string
  default     = "spaincentral"
}

variable "budget_enabled" {
  description = "Create the monthly budget alert. Set false if the subscription offer does not support budgets."
  type        = bool
  default     = true
}

variable "budget_amount" {
  description = "Monthly budget, in the billing currency."
  type        = number
  default     = 15
}

variable "budget_start_date" {
  description = "First day of the current month, RFC3339 (e.g. 2026-12-01T00:00:00Z). Budgets cannot start in the past month."
  type        = string
}

variable "alert_emails" {
  description = "Where budget alerts are sent."
  type        = list(string)
  default     = []
}

variable "tags" {
  type = map(string)
  default = {
    project = "platform"
    owner   = "ismail"
    env     = "prod"
  }
}

variable "github_repo" {
  description = "owner/repo allowed to use the VM power identity (OIDC), e.g. \"octocat/platform-infra\"."
  type        = string
}

variable "github_oidc_repo_claim" {
  description = "Repo part of the OIDC subject exactly as GitHub sends it, e.g. \"octocat@123/platform-infra@456\" (immutable form). Empty = github_repo."
  type        = string
  default     = ""
}
