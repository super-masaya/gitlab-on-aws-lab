variable "name_prefix" {
  description = "リソース名のプレフィックス"
  type        = string
}

variable "aws_region" {
  description = "AWSリージョン"
  type        = string
}

variable "vpc_cidr" {
  description = "VPCのCIDRブロック"
  type        = string
}

variable "availability_zones" {
  description = "使用するAZリスト"
  type        = list(string)
}

variable "single_nat_gateway" {
  description = "NAT Gatewayを1台に集約するか"
  type        = bool
}

variable "kms_key_arn" {
  description = "Flow Logs暗号化用KMSキーARN"
  type        = string
}

variable "flow_logs_retention_days" {
  description = "VPC Flow Logsの保持日数"
  type        = number
}
