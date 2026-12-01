# --- Phase 1 出力 ---
output "kms_key_arn" {
  description = "共有KMSキーのARN"
  value       = module.kms.key_arn
}

output "vpc_id" {
  description = "作成したVPCのID"
  value       = module.network.vpc_id
}

output "nat_gateway_public_ips" {
  description = "NAT GatewayのElastic IP一覧"
  value       = module.network.nat_gateway_public_ips
}

output "security_group_ids" {
  description = "各層のセキュリティグループID"
  value = {
    alb           = module.security.alb_sg_id
    gitlab_app    = module.security.gitlab_app_sg_id
    rds           = module.security.rds_sg_id
    elasticache   = module.security.elasticache_sg_id
    gitlab_runner = module.security.gitlab_runner_sg_id
  }
}

# --- Phase 2 出力 ---
output "acm_certificate_arn" {
  description = "ACM証明書のARN（enable_https = true 時のみ）"
  value       = var.enable_https ? module.acm[0].certificate_arn : null
}

output "acm_dns_validation_records" {
  description = "お名前.comのDNS画面へ登録するACM検証用CNAMEレコード"
  value       = var.enable_https ? module.acm[0].dns_validation_records : []
}

output "alb_dns_name" {
  description = "お名前.comのDNS画面でサブドメインのCNAME先（VALUE）に設定するALBのDNS名"
  value       = module.gitlab.alb_dns_name
}

output "gitlab_url" {
  description = "GitLabのアクセスURL"
  value       = module.gitlab.gitlab_url
}

output "gitlab_instance_id" {
  description = "GitLab EC2インスタンスID（SSM Session Manager接続に使用）"
  value       = module.gitlab.gitlab_instance_id
}

output "s3_bucket_names" {
  description = "作成した用途別S3バケット名一覧"
  value       = module.storage.bucket_names
}

output "rds_endpoint" {
  description = "RDS PostgreSQL 17 エンドポイント"
  value       = module.database.rds_endpoint
}

output "elasticache_primary_endpoint" {
  description = "ElastiCache Valkey 7.2 プライマリエンドポイント"
  value       = module.database.elasticache_primary_endpoint
}
