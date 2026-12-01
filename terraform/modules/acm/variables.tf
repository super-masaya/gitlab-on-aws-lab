variable "name_prefix" {
  description = "リソース名のプレフィックス"
  type        = string
}

variable "domain_name" {
  description = "HTTPS化するGitLabのFQDN（例: gitlab.example.com）"
  type        = string
}
