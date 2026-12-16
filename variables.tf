variable "aws_region" {
  description = "AWS region for all resources."
  type        = string
  default     = "eu-north-1"
}

variable "project_name" {
  description = "Project name used as a prefix for resource names and tags."
  type        = string
  default     = "aws-security-alert-pipeline"

  validation {
    condition     = can(regex("^[a-z0-9-]{3,32}$", var.project_name))
    error_message = "project_name must be 3-32 characters of lowercase letters, digits and hyphens."
  }
}

variable "tags" {
  description = "Common tags applied to all resources."
  type        = map(string)
  default = {
    Project   = "aws-security-alert-pipeline"
    ManagedBy = "terraform"
  }
}

# --- Slack ---------------------------------------------------------------

variable "slack_webhook_url" {
  description = "Slack incoming webhook URL. If set, stored as an SSM SecureString. Leave empty to use a pre-existing parameter."
  type        = string
  sensitive   = true
  default     = ""
}

variable "slack_webhook_param_name" {
  description = "SSM Parameter Store name holding the Slack webhook URL (SecureString). Must not start with 'aws' or 'ssm' (reserved)."
  type        = string
  default     = "/security-alert-pipeline/slack-webhook-url"
}

variable "slack_channel" {
  description = "Optional Slack channel override (e.g. #security-alerts)."
  type        = string
  default     = ""
}

# --- Budget --------------------------------------------------------------

variable "monthly_budget_usd" {
  description = "Monthly cost budget in USD (AWS Budgets)."
  type        = number
  default     = 10

  validation {
    condition     = var.monthly_budget_usd > 0
    error_message = "monthly_budget_usd must be greater than 0."
  }
}

variable "budget_alert_email" {
  description = "Email for AWS Budgets alerts at 80% actual and 100% forecasted spend. Empty skips creating the budget."
  type        = string
  default     = ""
}

# --- Detection scope -----------------------------------------------------

variable "alert_event_sources" {
  description = "CloudTrail eventSource values to match for the management-change rule."
  type        = list(string)
  default     = ["aws.ec2", "aws.iam", "aws.s3", "aws.cloudtrail", "aws.kms"]
}

variable "alert_event_names" {
  description = "CloudTrail eventName values to alert on for the management-change rule."
  type        = list(string)
  default = [
    "AuthorizeSecurityGroupIngress",
    "AuthorizeSecurityGroupEgress",
    "RevokeSecurityGroupIngress",
    "RevokeSecurityGroupEgress",
    "CreateSecurityGroup",
    "DeleteSecurityGroup",
    "ModifySecurityGroupRules",
    "CreateAccessKey",
    "CreateUser",
    "CreateLoginProfile",
    "UpdateLoginProfile",
    "AttachUserPolicy",
    "AttachRolePolicy",
    "AttachGroupPolicy",
    "PutUserPolicy",
    "PutRolePolicy",
    "PutGroupPolicy",
    "CreatePolicyVersion",
    "SetDefaultPolicyVersion",
    "DeletePolicy",
    "CreateBucket",
    "DeleteBucket",
    "PutBucketPolicy",
    "DeleteBucketPolicy",
    "PutBucketAcl",
    "PutBucketPublicAccessBlock",
    "PutBucketVersioning",
    "StopLogging",
    "DeleteTrail",
    "UpdateTrail",
    "PutEventSelectors",
    "CreateKey",
    "DisableKey",
    "ScheduleKeyDeletion",
    "PutKeyPolicy",
  ]
}

variable "alert_on_root_login" {
  description = "Send an alert when the AWS account root user signs in."
  type        = bool
  default     = true
}

# --- Retention -----------------------------------------------------------

variable "log_retention_days" {
  description = "CloudWatch Logs retention for CloudTrail and the Lambda function."
  type        = number
  default     = 30
}

variable "s3_expiration_days" {
  description = "Number of days before CloudTrail log objects expire from S3."
  type        = number
  default     = 365
}
