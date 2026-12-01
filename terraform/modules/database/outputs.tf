output "rds_endpoint" {
  description = "RDS PostgreSQL エンドポイント"
  value       = aws_db_instance.gitlab.address
}

output "rds_secret_arn" {
  description = "RDS認証情報を格納したSecrets Manager ARN"
  value       = aws_secretsmanager_secret.rds.arn
}

output "elasticache_primary_endpoint" {
  description = "ElastiCache Valkey プライマリエンドポイント"
  value       = aws_elasticache_replication_group.gitlab.primary_endpoint_address
}

output "elasticache_secret_arn" {
  description = "ElastiCache認証情報を格納したSecrets Manager ARN"
  value       = aws_secretsmanager_secret.redis.arn
}
