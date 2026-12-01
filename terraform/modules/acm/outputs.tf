output "certificate_arn" {
  description = "発行されたACM証明書のARN"
  value       = aws_acm_certificate.this.arn
}

output "certificate_status" {
  description = "ACM証明書のステータス（ISSUEDになればALBへ適用可能）"
  value       = aws_acm_certificate.this.status
}

output "dns_validation_records" {
  description = "お名前.com等のDNS画面へ登録するCNAMEレコード情報"
  value = [
    for dvo in aws_acm_certificate.this.domain_validation_options : {
      domain_name  = dvo.domain_name
      record_name  = dvo.resource_record_name
      record_type  = dvo.resource_record_type
      record_value = dvo.resource_record_value
    }
  ]
}
