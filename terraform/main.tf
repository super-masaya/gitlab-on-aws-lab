locals {
  name_prefix = "${var.project_name}-${var.environment}"
}

resource "random_id" "bucket_suffix" {
  byte_length = 4
}

# HTTPS有効時にドメイン名が未設定のまま実行されるミスを防止
check "https_requires_domain" {
  assert {
    condition     = !var.enable_https || length(trimspace(var.gitlab_domain_name)) > 0
    error_message = "enable_https = true の場合は、gitlab_domain_name（例: gitlab.yourdomain.com）を必ず指定してください。"
  }
}

# ------------------------------------------------------------------------------
# Phase 1: 暗号化基盤（KMS）
# ------------------------------------------------------------------------------
module "kms" {
  source = "./modules/kms"

  name_prefix = local.name_prefix
  aws_region  = var.aws_region
}

# ------------------------------------------------------------------------------
# Phase 1: ネットワーク基盤（Multi-AZ VPC / 3層サブネット / NAT GW / S3 Endpoint / Flow Logs）
# ------------------------------------------------------------------------------
module "network" {
  source = "./modules/network"

  name_prefix              = local.name_prefix
  aws_region               = var.aws_region
  vpc_cidr                 = var.vpc_cidr
  availability_zones       = var.availability_zones
  single_nat_gateway       = var.single_nat_gateway
  kms_key_arn              = module.kms.key_arn
  flow_logs_retention_days = var.flow_logs_retention_days
}

# ------------------------------------------------------------------------------
# Phase 1: セキュリティ基盤（最小権限Security Groups / IAM Roles）
# ------------------------------------------------------------------------------
module "security" {
  source = "./modules/security"

  name_prefix            = local.name_prefix
  vpc_id                 = module.network.vpc_id
  vpc_cidr               = var.vpc_cidr
  allowed_cidr_blocks    = var.allowed_cidr_blocks
  nat_gateway_public_ips = module.network.nat_gateway_public_ips
  enable_https           = var.enable_https
  kms_key_arn            = module.kms.key_arn
  enable_ses_egress      = var.enable_ses_egress
}

# ------------------------------------------------------------------------------
# Phase 2: SSL証明書（ACM / お名前.com等の外部DNS検証）
# ------------------------------------------------------------------------------
module "acm" {
  count  = var.enable_https ? 1 : 0
  source = "./modules/acm"

  name_prefix = local.name_prefix
  domain_name = var.gitlab_domain_name
}

# ------------------------------------------------------------------------------
# Phase 2: オブジェクトストレージ（用途別S3バケット × 5 / SSE-KMS / IAM最小権限）
# ------------------------------------------------------------------------------
module "storage" {
  source = "./modules/storage"

  name_prefix          = local.name_prefix
  bucket_suffix        = random_id.bucket_suffix.hex
  kms_key_arn          = module.kms.key_arn
  gitlab_ec2_role_name = module.security.gitlab_ec2_role_name
}

# ------------------------------------------------------------------------------
# Phase 2: データベース & キャッシュ（RDS PostgreSQL 17 + ElastiCache Valkey 7.2）
# ------------------------------------------------------------------------------
module "database" {
  source = "./modules/database"

  name_prefix           = local.name_prefix
  db_subnet_ids         = module.network.db_subnet_ids
  rds_sg_id             = module.security.rds_sg_id
  elasticache_sg_id     = module.security.elasticache_sg_id
  kms_key_arn           = module.kms.key_arn
  gitlab_ec2_role_name  = module.security.gitlab_ec2_role_name
  multi_az              = var.db_multi_az
  rds_instance_class    = var.rds_instance_class
  elasticache_node_type = var.elasticache_node_type
}

# ------------------------------------------------------------------------------
# Phase 2: GitLab 本体（ALB + Omnibus GitLab EC2 on Private Subnet）
# ------------------------------------------------------------------------------
module "gitlab" {
  source = "./modules/gitlab"

  name_prefix                      = local.name_prefix
  aws_region                       = var.aws_region
  vpc_id                           = module.network.vpc_id
  vpc_cidr                         = var.vpc_cidr
  public_subnet_ids                = module.network.public_subnet_ids
  app_subnet_ids                   = module.network.app_subnet_ids
  alb_sg_id                        = module.security.alb_sg_id
  gitlab_app_sg_id                 = module.security.gitlab_app_sg_id
  gitlab_ec2_instance_profile_name = module.security.gitlab_ec2_instance_profile_name
  kms_key_arn                      = module.kms.key_arn
  enable_https                     = var.enable_https
  gitlab_domain_name               = var.gitlab_domain_name
  acm_certificate_arn              = var.enable_https ? module.acm[0].certificate_arn : ""
  rds_secret_arn                   = module.database.rds_secret_arn
  redis_secret_arn                 = module.database.elasticache_secret_arn
  s3_bucket_names                  = module.storage.bucket_names
  instance_type                    = var.gitlab_instance_type
  root_volume_size                 = var.gitlab_root_volume_size
  gitlab_package_stream            = var.gitlab_package_stream

  # EC2起動時のUser DataがS3およびSecrets Managerへ確実にアクセスできるようポリシー付与を待機
  depends_on = [
    module.storage,
    module.database,
  ]
}
