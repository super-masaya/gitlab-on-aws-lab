variable "aws_region" {
  description = "デプロイ先のAWSリージョン"
  type        = string
  default     = "ap-northeast-1"
}

variable "project_name" {
  description = "リソース名のプレフィックスとして使用するプロジェクト名"
  type        = string
  default     = "gitlab-lab"
}

variable "environment" {
  description = "環境名（dev / stg / prod など）"
  type        = string
  default     = "dev"
}

variable "vpc_cidr" {
  description = "VPCのCIDRブロック"
  type        = string
  default     = "10.0.0.0/16"
}

variable "availability_zones" {
  description = "使用するアベイラビリティゾーン（Multi-AZ構成のため2つ以上推奨）"
  type        = list(string)
  default     = ["ap-northeast-1a", "ap-northeast-1c"]
}

variable "single_nat_gateway" {
  description = "true: NAT Gatewayを1台に集約（学習・コスト重視）、false: 各AZに配置（本番HA構成）"
  type        = bool
  default     = true
}

variable "allowed_cidr_blocks" {
  description = "ALBへのアクセスを許可するIPアドレス範囲（例: 自分のグローバルIP [\"203.0.113.10/32\"]）"
  type        = list(string)

  validation {
    condition     = length(var.allowed_cidr_blocks) > 0
    error_message = "セキュリティ確保のため、allowed_cidr_blocks にはアクセス元IP（例: x.x.x.x/32）を1つ以上指定してください。"
  }
}

variable "enable_https" {
  description = "ALBでHTTPS (443) を有効化するか（お名前.com等の独自ドメイン + ACM利用時にtrue）"
  type        = bool
  default     = true
}

variable "gitlab_domain_name" {
  description = "HTTPS利用時のGitLabのFQDN（例: gitlab.yourdomain.com）。enable_https = true の場合は必須"
  type        = string
  default     = ""
}

variable "enable_ses_egress" {
  description = "Amazon SES (SMTP TCP 587) 向けのアウトバウンドSGルールを有効化するか"
  type        = bool
  default     = false
}

variable "flow_logs_retention_days" {
  description = "VPC Flow LogsのCloudWatch Logs保持日数"
  type        = number
  default     = 7
}

# --- Phase 2: データベース / キャッシュ / GitLab 本体設定 ---
variable "db_multi_az" {
  description = "RDS・ElastiCacheをMulti-AZ冗長構成にするか（学習: false / 本番: true）"
  type        = bool
  default     = false
}

variable "rds_instance_class" {
  description = "RDS PostgreSQLインスタンスクラス（学習: db.t4g.medium / 本番推奨: db.m6i.large 以上）"
  type        = string
  default     = "db.t4g.medium"
}

variable "elasticache_node_type" {
  description = "ElastiCache Valkeyノードタイプ（学習: cache.t4g.micro / 本番推奨: cache.m6g.large 以上）"
  type        = string
  default     = "cache.t4g.micro"
}

variable "gitlab_instance_type" {
  description = "GitLab EC2インスタンスタイプ（学習: t3.large 8GB RAM / 本番推奨: m6i.xlarge 以上）"
  type        = string
  default     = "t3.large"
}

variable "gitlab_root_volume_size" {
  description = "GitLab EC2の暗号化gp3ボリューム容量（GB）"
  type        = number
  default     = 50
}

variable "gitlab_package_stream" {
  description = "導入するGitLabパッケージ（gitlab-ce または gitlab-ee）"
  type        = string
  default     = "gitlab-ce"
}
