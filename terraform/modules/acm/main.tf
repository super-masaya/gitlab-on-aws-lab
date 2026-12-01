# ------------------------------------------------------------------------------
# AWS Certificate Manager (ACM) — 外部DNS（お名前.com等）向けDNS検証証明書
# ------------------------------------------------------------------------------
resource "aws_acm_certificate" "this" {
  domain_name       = var.domain_name
  validation_method = "DNS"

  tags = {
    Name = "${var.name_prefix}-acm-cert"
  }

  lifecycle {
    create_before_destroy = true
  }
}
