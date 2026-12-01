variable "name_prefix" {
  description = "リソース名のプレフィックス"
  type        = string
}

variable "aws_region" {
  description = "AWSリージョン"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID"
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR（GitLab monitoring_whitelist 用）"
  type        = string
}

variable "public_subnet_ids" {
  description = "ALBを配置するPublicサブネットID一覧"
  type        = list(string)
}

variable "app_subnet_ids" {
  description = "GitLab EC2を配置するPrivate AppサブネットID一覧"
  type        = list(string)
}

variable "alb_sg_id" {
  description = "ALB用セキュリティグループID"
  type        = string
}

variable "gitlab_app_sg_id" {
  description = "GitLab EC2用セキュリティグループID"
  type        = string
}

variable "gitlab_ec2_instance_profile_name" {
  description = "GitLab EC2へアタッチするIAMインスタンスプロファイル名"
  type        = string
}

variable "kms_key_arn" {
  description = "EBSおよびS3 SSE-KMS暗号化に使用するKMSキーARN"
  type        = string
}

variable "enable_https" {
  description = "ALBでHTTPS(443)を有効化するか"
  type        = bool
}

variable "gitlab_domain_name" {
  description = "HTTPS利用時のGitLab FQDN（例: gitlab.example.com）"
  type        = string
  default     = ""
}

variable "acm_certificate_arn" {
  description = "HTTPS利用時のACM証明書ARN"
  type        = string
  default     = ""
}

variable "rds_secret_arn" {
  description = "RDS接続情報のSecrets Manager ARN"
  type        = string
}

variable "redis_secret_arn" {
  description = "ElastiCache接続情報のSecrets Manager ARN"
  type        = string
}

variable "s3_bucket_names" {
  description = "用途別S3バケット名のマップ"
  type        = map(string)
}

variable "instance_type" {
  description = "GitLab EC2インスタンスタイプ（学習: t3.large 8GB / 本番推奨: m6i.xlarge 以上）"
  type        = string
  default     = "t3.large"
}

variable "root_volume_size" {
  description = "GitLab EC2のgp3ルートボリューム容量（GB）"
  type        = number
  default     = 50
}

variable "gitlab_package_stream" {
  description = "インストールするGitLabパッケージ種別（gitlab-ce または gitlab-ee）"
  type        = string
  default     = "gitlab-ce"

  validation {
    condition     = contains(["gitlab-ce", "gitlab-ee"], var.gitlab_package_stream)
    error_message = "gitlab_package_stream は gitlab-ce または gitlab-ee を指定してください。"
  }
}
