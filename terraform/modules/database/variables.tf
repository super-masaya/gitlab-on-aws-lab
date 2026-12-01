variable "name_prefix" {
  description = "リソース名のプレフィックス"
  type        = string
}

variable "db_subnet_ids" {
  description = "Private DBサブネットID一覧"
  type        = list(string)
}

variable "rds_sg_id" {
  description = "RDS用セキュリティグループID"
  type        = string
}

variable "elasticache_sg_id" {
  description = "ElastiCache用セキュリティグループID"
  type        = string
}

variable "kms_key_arn" {
  description = "暗号化に使用する共有KMSキーARN"
  type        = string
}

variable "gitlab_ec2_role_name" {
  description = "Secrets Manager読み取り権限を付与するGitLab EC2用IAMロール名"
  type        = string
}

variable "rds_instance_class" {
  description = "RDSインスタンスクラス（学習: db.t4g.medium / 本番推奨: db.m6i.large 以上）"
  type        = string
  default     = "db.t4g.medium"
}

variable "rds_allocated_storage" {
  description = "RDS初期ストレージ容量（GB）"
  type        = number
  default     = 20
}

variable "rds_db_name" {
  description = "GitLab用データベース名"
  type        = string
  default     = "gitlabhq_production"
}

variable "rds_username" {
  description = "RDSマスターユーザー名"
  type        = string
  default     = "gitlab"
}

variable "elasticache_node_type" {
  description = "ElastiCacheノードタイプ（学習: cache.t4g.micro / 本番推奨: cache.m6g.large 以上）"
  type        = string
  default     = "cache.t4g.micro"
}

variable "multi_az" {
  description = "RDSおよびElastiCacheをMulti-AZ冗長構成にするか（学習: false / 本番: true）"
  type        = bool
  default     = false
}

variable "skip_final_snapshot" {
  description = "削除時に最終スナップショットをスキップするか（学習: true / 本番: false）"
  type        = bool
  default     = true
}

variable "deletion_protection" {
  description = "RDSの削除保護を有効にするか（学習: false / 本番: true）"
  type        = bool
  default     = false
}

variable "secret_recovery_window_days" {
  description = "Secrets Managerの削除猶予日数（学習: 0で即時削除 / 本番推奨: 30）"
  type        = number
  default     = 0
}
