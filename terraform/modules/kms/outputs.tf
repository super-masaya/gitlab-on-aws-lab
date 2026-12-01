output "key_id" {
  description = "KMSキーID"
  value       = aws_kms_key.this.key_id
}

output "key_arn" {
  description = "KMSキーARN"
  value       = aws_kms_key.this.arn
}

output "alias_name" {
  description = "KMSエイリアス名"
  value       = aws_kms_alias.this.name
}
