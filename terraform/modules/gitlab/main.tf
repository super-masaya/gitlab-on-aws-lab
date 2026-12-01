# ------------------------------------------------------------------------------
# Ubuntu 24.04 LTS 最新公式AMI（Canonical / gp3）
# ------------------------------------------------------------------------------
data "aws_ami" "ubuntu_2404" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# ------------------------------------------------------------------------------
# Application Load Balancer（Public Subnets / Multi-AZ）
# ------------------------------------------------------------------------------
resource "aws_lb" "gitlab" {
  name                       = "${var.name_prefix}-alb"
  internal                   = false
  load_balancer_type         = "application"
  security_groups            = [var.alb_sg_id]
  subnets                    = var.public_subnet_ids
  drop_invalid_header_fields = true
  idle_timeout               = 120

  tags = {
    Name = "${var.name_prefix}-alb"
  }
}

resource "aws_lb_target_group" "gitlab" {
  name     = "${var.name_prefix}-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = var.vpc_id

  health_check {
    enabled             = true
    path                = "/-/health"
    port                = "traffic-port"
    protocol            = "HTTP"
    matcher             = "200"
    interval            = 30
    timeout             = 10
    healthy_threshold   = 2
    unhealthy_threshold = 5
  }

  tags = {
    Name = "${var.name_prefix}-tg"
  }
}

# HTTPS有効時: HTTP(80) は HTTPS(443) へ 301 リダイレクト
resource "aws_lb_listener" "http_redirect" {
  count = var.enable_https ? 1 : 0

  load_balancer_arn = aws_lb.gitlab.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"

    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

# HTTPS有効時: TLS 1.3 対応の HTTPS(443) リスナーで終端し、EC2へHTTP転送
resource "aws_lb_listener" "https" {
  count = var.enable_https ? 1 : 0

  load_balancer_arn = aws_lb.gitlab.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.acm_certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.gitlab.arn
  }
}

# HTTPS無効時: HTTP(80) で直接フォワード
resource "aws_lb_listener" "http_forward" {
  count = var.enable_https ? 0 : 1

  load_balancer_arn = aws_lb.gitlab.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.gitlab.arn
  }
}

# ------------------------------------------------------------------------------
# GitLab Omnibus EC2（Private App Subnet / IMDSv2強制 / EBS KMS暗号化 / SSM接続）
# ------------------------------------------------------------------------------
locals {
  gitlab_external_url = var.enable_https ? "https://${var.gitlab_domain_name}" : "http://${aws_lb.gitlab.dns_name}"
}

resource "aws_instance" "gitlab" {
  ami                         = data.aws_ami.ubuntu_2404.id
  instance_type               = var.instance_type
  subnet_id                   = var.app_subnet_ids[0]
  vpc_security_group_ids      = [var.gitlab_app_sg_id]
  iam_instance_profile        = var.gitlab_ec2_instance_profile_name
  associate_public_ip_address = false

  # IMDSv2 強制（SSRFによる認証情報奪取を防止）
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  # Gitaly(Gitリポジトリ)用を含むルートボリュームを暗号化gp3で確保
  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size
    iops                  = 3000
    throughput            = 125
    encrypted             = true
    kms_key_id            = var.kms_key_arn
    delete_on_termination = true
  }

  user_data = templatefile("${path.module}/templates/user_data.sh.tftpl", {
    aws_region            = var.aws_region
    vpc_cidr              = var.vpc_cidr
    gitlab_external_url   = local.gitlab_external_url
    enable_https          = var.enable_https
    rds_secret_arn        = var.rds_secret_arn
    redis_secret_arn      = var.redis_secret_arn
    kms_key_arn           = var.kms_key_arn
    s3_artifacts_bucket   = var.s3_bucket_names["artifacts"]
    s3_lfs_bucket         = var.s3_bucket_names["lfs"]
    s3_uploads_bucket     = var.s3_bucket_names["uploads"]
    s3_packages_bucket    = var.s3_bucket_names["packages"]
    s3_backups_bucket     = var.s3_bucket_names["backups"]
    gitlab_package_stream = var.gitlab_package_stream
  })

  user_data_replace_on_change = false

  tags = {
    Name = "${var.name_prefix}-gitlab-ec2"
  }
}

resource "aws_lb_target_group_attachment" "gitlab" {
  target_group_arn = aws_lb_target_group.gitlab.arn
  target_id        = aws_instance.gitlab.id
  port             = 80
}
