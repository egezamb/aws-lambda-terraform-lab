variable "aws_region" {
  description = "AWS region to deploy lab resources"
  type        = string
  default     = "us-east-1"
  nullable    = false
}

variable "project_name" {
  description = "Project name used to prefix resources"
  type        = string
  default     = "lab10-lambda"
  nullable    = false
  validation {
    condition     = can(regex("^[a-zA-Z][a-zA-Z0-9_-]{0,45}$", var.project_name))
    error_message = "project_name must start with a letter and contain at most 46 letters, digits, underscores or hyphens, leaving room for the schedule suffix."
  }
}

variable "lab_role_name" {
  description = "Name of the pre-existing AWS Learner Lab role. Production rebuild would create dedicated roles per Lambda."
  type        = string
  default     = "LabRole"
  nullable    = false
}

variable "schedule_rate" {
  description = "EventBridge Scheduler expression: rate(...), cron(...) or at(...). The lab spec is every 2 minutes."
  type        = string
  default     = "rate(2 minutes)"
  nullable    = false

  # The provider passes any string through, so a typo would only fail at apply.
  validation {
    condition = can(regex(
      "^(rate\\([1-9][0-9]* (minute|minutes|hour|hours|day|days)\\)|cron\\([^)]+\\)|at\\([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\\))$",
      var.schedule_rate
    ))
    error_message = "schedule_rate must be rate(<n> minutes|hours|days), cron(...) or at(yyyy-mm-ddThh:mm:ss)."
  }
}

variable "instance_type" {
  description = "EC2 instance type for the test instance"
  type        = string
  default     = "t3.micro"
  nullable    = false
}

variable "lambda_runtime" {
  description = "Python runtime version for Lambda functions"
  type        = string
  default     = "python3.12"
  nullable    = false

  # The code is Python, but the provider accepts any Lambda runtime, such as nodejs20.x.
  validation {
    condition     = can(regex("^python3\\.[0-9]+$", var.lambda_runtime))
    error_message = "lambda_runtime must be a Python 3 runtime such as python3.12; both functions are Python."
  }
}

variable "log_retention_days" {
  description = "CloudWatch log retention period in days"
  type        = number
  default     = 7
  nullable    = false
  validation {
    condition     = contains([0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653], var.log_retention_days)
    error_message = "log_retention_days must be a supported CloudWatch retention period (for example 7, 14, 30 or 90), or 0 to never expire."
  }
}

variable "your_name" {
  description = "Your first name for the greeter test event (used in outputs as sample curl command)"
  type        = string
  default     = "Ege"
  nullable    = false
}

variable "api_rate_limit" {
  description = "Steady requests per second each API Gateway stage (HTTP and REST) accepts before answering 429."
  type        = number
  default     = 5
  nullable    = false

  validation {
    condition     = var.api_rate_limit > 0
    error_message = "api_rate_limit must be above 0; 0 would refuse every request."
  }
}

variable "greeter_max_concurrency" {
  description = "Reserved concurrency for the greeter: the most invocations it runs at once, through the Function URL and both APIs together. -1 (default) reserves none. The Function URL has no throttle of its own, so this is its only cap. AWS keeps 10 of an account's concurrency unreserved, so on an account with a low total limit a reservation can fail."
  type        = number
  default     = -1
  nullable    = false

  validation {
    condition     = var.greeter_max_concurrency == -1 || (var.greeter_max_concurrency >= 1 && floor(var.greeter_max_concurrency) == var.greeter_max_concurrency)
    error_message = "greeter_max_concurrency must be -1 (no reservation) or a whole number of at least 1; 0 would refuse every call."
  }
}

variable "api_burst_limit" {
  description = "Requests each API Gateway stage accepts at once above the steady rate."
  type        = number
  default     = 10
  nullable    = false

  validation {
    condition     = var.api_burst_limit >= 1 && floor(var.api_burst_limit) == var.api_burst_limit
    error_message = "api_burst_limit must be a whole number of at least 1."
  }
}

variable "schedule_enabled" {
  description = "Whether the EC2 stopper schedule runs; disable during maintenance without deleting it."
  type        = bool
  default     = true
  nullable    = false
}

variable "schedule_delivery_retries" {
  description = "Scheduler delivery retries (0-185). This controls delivery to Lambda, not Lambda asynchronous execution retries."
  type        = number
  default     = 0
  nullable    = false
  validation {
    condition     = var.schedule_delivery_retries >= 0 && var.schedule_delivery_retries <= 185 && floor(var.schedule_delivery_retries) == var.schedule_delivery_retries
    error_message = "schedule_delivery_retries must be a whole number from 0 to 185."
  }
}
