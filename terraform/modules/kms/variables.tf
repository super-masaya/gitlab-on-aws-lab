variable "name_prefix" {
  description = "リソース名のプレフィックス"
  type        = string
}

variable "aws_region" {
  description = "AWSリージョン"
  type        = string
}

variable "deletion_window_in_days" {
  description = "KMSキー削除待機日数（最小7日、本番推奨30日）"
  type        = number
  default     = 7
}
