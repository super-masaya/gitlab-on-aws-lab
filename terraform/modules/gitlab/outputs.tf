output "alb_dns_name" {
  description = "ALBのDNS名（お名前.comでCNAMEのVALUEとして登録）"
  value       = aws_lb.gitlab.dns_name
}

output "gitlab_url" {
  description = "GitLabのアクセスURL"
  value       = local.gitlab_external_url
}

output "gitlab_instance_id" {
  description = "GitLab EC2インスタンスID（SSM Session Manager接続に使用）"
  value       = aws_instance.gitlab.id
}

output "gitlab_private_ip" {
  description = "GitLab EC2プライベートIP"
  value       = aws_instance.gitlab.private_ip
}
