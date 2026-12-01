variable "name_prefix" {
  description = "リソース名のプレフィックス"
  type        = string
}

variable "bucket_suffix" {
  description = "S3バケット名のグローバル一意性を確保するランダムサフィックス"
  type        = string
}

variable "kms_key_arn" {
  description = "S3暗号化に使用するKMSキーARN"
  type        = string
}

variable "gitlab_ec2_role_name" {
  description = "S3アクセス権限を付与するGitLab EC2用IAMロール名"
  type        = string
}

variable "force_destroy" {
  description = "学習環境で terraform destroy 時にオブジェクトごと削除するか（本番は false 推奨）"
  type        = bool
  default     = true
}

variable "backup_retention_days" {
  description = "S3バックアップの保持日数"
  type        = number
  default     = 14
}

variable "artifacts_retention_days" {
  description = "S3 CI Artifactsの保持日数"
  type        = number
  default     = 30
}
