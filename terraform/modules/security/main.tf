# ==============================================================================
# Security Groups（最小権限・SG参照チェーン設計）
# ※ SSH(22) は一切開放せず、AWS Systems Manager Session Manager で接続します。
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. ALB Security Group（Public Subnet）
# ------------------------------------------------------------------------------
resource "aws_security_group" "alb" {
  name        = "${var.name_prefix}-alb-sg"
  description = "Security group for GitLab Application Load Balancer"
  vpc_id      = var.vpc_id

  tags = {
    Name = "${var.name_prefix}-alb-sg"
  }
}

# ユーザー許可IPからのHTTP(80)
resource "aws_vpc_security_group_ingress_rule" "alb_http_from_allowed" {
  for_each = toset(var.allowed_cidr_blocks)

  security_group_id = aws_security_group.alb.id
  description       = "Allow HTTP from allowed CIDR"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = each.value
}

# Private Subnet内のGitLab RunnerがNAT Gateway経由でPublic ALBへポーリングする通信を許可
# ※ public_ip は apply 時に確定するため for_each ではなく count を使用
resource "aws_vpc_security_group_ingress_rule" "alb_http_from_nat" {
  count = length(var.nat_gateway_public_ips)

  security_group_id = aws_security_group.alb.id
  description       = "Allow HTTP from VPC NAT Gateway (for GitLab Runner)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "${var.nat_gateway_public_ips[count.index]}/32"
}

# HTTPS(443)（独自ドメイン + ACM 有効化時のみ）
resource "aws_vpc_security_group_ingress_rule" "alb_https_from_allowed" {
  for_each = var.enable_https ? toset(var.allowed_cidr_blocks) : toset([])

  security_group_id = aws_security_group.alb.id
  description       = "Allow HTTPS from allowed CIDR"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_ingress_rule" "alb_https_from_nat" {
  count = var.enable_https ? length(var.nat_gateway_public_ips) : 0

  security_group_id = aws_security_group.alb.id
  description       = "Allow HTTPS from VPC NAT Gateway (for GitLab Runner)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "${var.nat_gateway_public_ips[count.index]}/32"
}

# ALB -> GitLab EC2 (内部HTTP 80のみ)
resource "aws_vpc_security_group_egress_rule" "alb_to_gitlab_app" {
  security_group_id            = aws_security_group.alb.id
  description                  = "Forward HTTP traffic to GitLab EC2"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.gitlab_app.id
}

# ------------------------------------------------------------------------------
# 2. GitLab EC2 Security Group（Private App Subnet）
# ------------------------------------------------------------------------------
resource "aws_security_group" "gitlab_app" {
  name        = "${var.name_prefix}-gitlab-app-sg"
  description = "Security group for GitLab Omnibus EC2 instance (no SSH ingress)"
  vpc_id      = var.vpc_id

  tags = {
    Name = "${var.name_prefix}-gitlab-app-sg"
  }
}

# ALBからのみHTTP(80)を許可
resource "aws_vpc_security_group_ingress_rule" "gitlab_app_from_alb" {
  security_group_id            = aws_security_group.gitlab_app.id
  description                  = "Allow HTTP only from ALB"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.alb.id
}

# GitLab EC2 -> RDS PostgreSQL (5432)
resource "aws_vpc_security_group_egress_rule" "gitlab_app_to_rds" {
  security_group_id            = aws_security_group.gitlab_app.id
  description                  = "Allow PostgreSQL to RDS"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.rds.id
}

# GitLab EC2 -> ElastiCache Valkey/Redis (6379)
resource "aws_vpc_security_group_egress_rule" "gitlab_app_to_elasticache" {
  security_group_id            = aws_security_group.gitlab_app.id
  description                  = "Allow Redis/Valkey to ElastiCache"
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  referenced_security_group_id = aws_security_group.elasticache.id
}

# GitLab EC2 -> 外部HTTPS (SSM / CloudWatch / Secrets Manager / S3 Endpoint / GitLabパッケージ)
resource "aws_vpc_security_group_egress_rule" "gitlab_app_https_out" {
  security_group_id = aws_security_group.gitlab_app.id
  description       = "Allow outbound HTTPS (AWS APIs, SSM, S3 Endpoint, GitLab packages)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

# GitLab EC2 -> 外部HTTP (Ubuntu/OSパッケージリポジトリ向け)
resource "aws_vpc_security_group_egress_rule" "gitlab_app_http_out" {
  security_group_id = aws_security_group.gitlab_app.id
  description       = "Allow outbound HTTP (OS package repositories)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

# GitLab EC2 -> VPC内 DNS (Amazon Provided DNS)
resource "aws_vpc_security_group_egress_rule" "gitlab_app_dns_udp" {
  security_group_id = aws_security_group.gitlab_app.id
  description       = "Allow DNS (UDP) to VPC resolver"
  ip_protocol       = "udp"
  from_port         = 53
  to_port           = 53
  cidr_ipv4         = var.vpc_cidr
}

resource "aws_vpc_security_group_egress_rule" "gitlab_app_dns_tcp" {
  security_group_id = aws_security_group.gitlab_app.id
  description       = "Allow DNS (TCP) to VPC resolver"
  ip_protocol       = "tcp"
  from_port         = 53
  to_port           = 53
  cidr_ipv4         = var.vpc_cidr
}

# GitLab EC2 -> Amazon Time Sync Service (時刻同期)
resource "aws_vpc_security_group_egress_rule" "gitlab_app_ntp" {
  security_group_id = aws_security_group.gitlab_app.id
  description       = "Allow NTP to Amazon Time Sync Service"
  ip_protocol       = "udp"
  from_port         = 123
  to_port           = 123
  cidr_ipv4         = "169.254.169.123/32"
}

# オプション: Amazon SES (SMTP STARTTLS 587) 送信許可
resource "aws_vpc_security_group_egress_rule" "gitlab_app_ses_smtp" {
  count = var.enable_ses_egress ? 1 : 0

  security_group_id = aws_security_group.gitlab_app.id
  description       = "Allow outbound SMTP STARTTLS (587) for Amazon SES"
  ip_protocol       = "tcp"
  from_port         = 587
  to_port           = 587
  cidr_ipv4         = "0.0.0.0/0"
}

# ------------------------------------------------------------------------------
# 3. RDS PostgreSQL Security Group（Private DB Subnet）
# ------------------------------------------------------------------------------
resource "aws_security_group" "rds" {
  name        = "${var.name_prefix}-rds-sg"
  description = "Security group for Amazon RDS PostgreSQL"
  vpc_id      = var.vpc_id

  tags = {
    Name = "${var.name_prefix}-rds-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "rds_from_gitlab_app" {
  security_group_id            = aws_security_group.rds.id
  description                  = "Allow PostgreSQL only from GitLab EC2"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.gitlab_app.id
}

# ------------------------------------------------------------------------------
# 4. ElastiCache Security Group（Private DB Subnet）
# ------------------------------------------------------------------------------
resource "aws_security_group" "elasticache" {
  name        = "${var.name_prefix}-elasticache-sg"
  description = "Security group for Amazon ElastiCache (Valkey/Redis)"
  vpc_id      = var.vpc_id

  tags = {
    Name = "${var.name_prefix}-elasticache-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "elasticache_from_gitlab_app" {
  security_group_id            = aws_security_group.elasticache.id
  description                  = "Allow Redis/Valkey only from GitLab EC2"
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  referenced_security_group_id = aws_security_group.gitlab_app.id
}

# ------------------------------------------------------------------------------
# 5. GitLab Runner Security Group（Private App Subnet / Phase 4用）
# ※ RunnerはGitLabへアウトバウンドでポーリングするため、インバウンドは完全閉鎖
# ------------------------------------------------------------------------------
resource "aws_security_group" "gitlab_runner" {
  name        = "${var.name_prefix}-gitlab-runner-sg"
  description = "Security group for GitLab Runner EC2 (no inbound rules)"
  vpc_id      = var.vpc_id

  tags = {
    Name = "${var.name_prefix}-gitlab-runner-sg"
  }
}

resource "aws_vpc_security_group_egress_rule" "runner_https_out" {
  security_group_id = aws_security_group.gitlab_runner.id
  description       = "Allow outbound HTTPS (GitLab ALB, SSM, Docker Hub, packages)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "runner_http_out" {
  security_group_id = aws_security_group.gitlab_runner.id
  description       = "Allow outbound HTTP (GitLab ALB HTTP / OS packages)"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "runner_dns_udp" {
  security_group_id = aws_security_group.gitlab_runner.id
  description       = "Allow DNS (UDP) to VPC resolver"
  ip_protocol       = "udp"
  from_port         = 53
  to_port           = 53
  cidr_ipv4         = var.vpc_cidr
}

resource "aws_vpc_security_group_egress_rule" "runner_dns_tcp" {
  security_group_id = aws_security_group.gitlab_runner.id
  description       = "Allow DNS (TCP) to VPC resolver"
  ip_protocol       = "tcp"
  from_port         = 53
  to_port           = 53
  cidr_ipv4         = var.vpc_cidr
}

resource "aws_vpc_security_group_egress_rule" "runner_ntp" {
  security_group_id = aws_security_group.gitlab_runner.id
  description       = "Allow NTP to Amazon Time Sync Service"
  ip_protocol       = "udp"
  from_port         = 123
  to_port           = 123
  cidr_ipv4         = "169.254.169.123/32"
}

# ==============================================================================
# IAM Roles & Instance Profiles（静的アクセスキーゼロ構成）
# ==============================================================================
data "aws_iam_policy_document" "ec2_assume_role" {
  statement {
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }

    actions = ["sts:AssumeRole"]
  }
}

# --- GitLab 本体 EC2 用 IAM Role ---
resource "aws_iam_role" "gitlab_ec2" {
  name               = "${var.name_prefix}-gitlab-ec2-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json
}

# SSHなしでSSM Session Manager接続を許可
resource "aws_iam_role_policy_attachment" "gitlab_ec2_ssm" {
  role       = aws_iam_role.gitlab_ec2.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# CloudWatch Logs / メトリクス送信を許可
resource "aws_iam_role_policy_attachment" "gitlab_ec2_cw" {
  role       = aws_iam_role.gitlab_ec2.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

# 共有KMSキーでの暗号化・復号（S3オブジェクト / Secrets Manager読み取り用）
data "aws_iam_policy_document" "gitlab_ec2_kms" {
  statement {
    sid    = "AllowUseSharedKMSKey"
    effect = "Allow"

    actions = [
      "kms:Decrypt",
      "kms:GenerateDataKey",
      "kms:GenerateDataKeyWithoutPlaintext",
      "kms:ReEncrypt*",
      "kms:DescribeKey",
    ]

    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_role_policy" "gitlab_ec2_kms" {
  name   = "${var.name_prefix}-gitlab-ec2-kms-policy"
  role   = aws_iam_role.gitlab_ec2.id
  policy = data.aws_iam_policy_document.gitlab_ec2_kms.json
}

resource "aws_iam_instance_profile" "gitlab_ec2" {
  name = "${var.name_prefix}-gitlab-ec2-profile"
  role = aws_iam_role.gitlab_ec2.name
}

# --- GitLab Runner EC2 用 IAM Role（Phase 4用） ---
resource "aws_iam_role" "gitlab_runner" {
  name               = "${var.name_prefix}-gitlab-runner-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume_role.json
}

resource "aws_iam_role_policy_attachment" "gitlab_runner_ssm" {
  role       = aws_iam_role.gitlab_runner.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "gitlab_runner_cw" {
  role       = aws_iam_role.gitlab_runner.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

resource "aws_iam_instance_profile" "gitlab_runner" {
  name = "${var.name_prefix}-gitlab-runner-profile"
  role = aws_iam_role.gitlab_runner.name
}
