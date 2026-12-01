output "alb_sg_id" {
  description = "ALBセキュリティグループID"
  value       = aws_security_group.alb.id
}

output "gitlab_app_sg_id" {
  description = "GitLab EC2セキュリティグループID"
  value       = aws_security_group.gitlab_app.id
}

output "rds_sg_id" {
  description = "RDSセキュリティグループID"
  value       = aws_security_group.rds.id
}

output "elasticache_sg_id" {
  description = "ElastiCacheセキュリティグループID"
  value       = aws_security_group.elasticache.id
}

output "gitlab_runner_sg_id" {
  description = "GitLab RunnerセキュリティグループID"
  value       = aws_security_group.gitlab_runner.id
}

output "gitlab_ec2_role_name" {
  description = "GitLab EC2用IAMロール名（Phase 2でS3/Secrets Managerポリシーを追加）"
  value       = aws_iam_role.gitlab_ec2.name
}

output "gitlab_ec2_instance_profile_name" {
  description = "GitLab EC2用IAMインスタンスプロファイル名"
  value       = aws_iam_instance_profile.gitlab_ec2.name
}

output "gitlab_runner_role_name" {
  description = "GitLab Runner用IAMロール名"
  value       = aws_iam_role.gitlab_runner.name
}

output "gitlab_runner_instance_profile_name" {
  description = "GitLab Runner用IAMインスタンスプロファイル名"
  value       = aws_iam_instance_profile.gitlab_runner.name
}
