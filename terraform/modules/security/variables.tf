variable "name_prefix" {
  description = "リソース名のプレフィックス"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "vpc_cidr" {
  description = "VPCのCIDRブロック（DNSアウトバウンド許可に使用）"
  type        = string
}

variable "allowed_cidr_blocks" {
  description = "ALBへのアクセスを許可するCIDR一覧"
  type        = list(string)
}

variable "nat_gateway_public_ips" {
  description = "NAT GatewayのElastic IP一覧（RunnerからALBへの通信許可に使用）"
  type        = list(string)
}

variable "enable_https" {
  description = "ALBでHTTPS(443)を許可するか"
  type        = bool
}

variable "kms_key_arn" {
  description = "共有KMSキーのARN"
  type        = string
}

variable "enable_ses_egress" {
  description = "GitLab EC2からAmazon SES (TCP 587) へのアウトバウンド通信を許可するか"
  type        = bool
  default     = false
}
