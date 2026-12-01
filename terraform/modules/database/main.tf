# ==============================================================================
# Amazon RDS for PostgreSQL 17（Private DB Subnet / KMS暗号化 / Secrets Manager）
# ※ GitLab公式により Amazon Aurora は非対応のため、標準の RDS PostgreSQL を使用
# ==============================================================================
resource "aws_db_subnet_group" "this" {
  name        = "${var.name_prefix}-rds-subnet-group"
  description = "Private DB subnets for GitLab RDS PostgreSQL"
  subnet_ids  = var.db_subnet_ids

  tags = {
    Name = "${var.name_prefix}-rds-subnet-group"
  }
}

resource "aws_db_parameter_group" "postgres17" {
  name        = "${var.name_prefix}-pg17-params"
  family      = "postgres17"
  description = "Parameter group for GitLab RDS PostgreSQL 17"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }

  tags = {
    Name = "${var.name_prefix}-pg17-params"
  }
}

# 英数字のみ32文字（URL/Ruby文字列エスケープ事故を防止しつつ高い強度を確保）
resource "random_password" "rds" {
  length  = 32
  special = false
}

resource "aws_db_instance" "gitlab" {
  identifier = "${var.name_prefix}-postgres"

  engine         = "postgres"
  engine_version = "17"
  instance_class = var.rds_instance_class

  allocated_storage     = var.rds_allocated_storage
  max_allocated_storage = 100
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = var.kms_key_arn

  db_name  = var.rds_db_name
  username = var.rds_username
  password = random_password.rds.result
  port     = 5432

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [var.rds_sg_id]
  parameter_group_name   = aws_db_parameter_group.postgres17.name

  multi_az            = var.multi_az
  publicly_accessible = false

  backup_retention_period         = 7
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]
  auto_minor_version_upgrade      = true

  skip_final_snapshot       = var.skip_final_snapshot
  final_snapshot_identifier = var.skip_final_snapshot ? null : "${var.name_prefix}-postgres-final"
  deletion_protection       = var.deletion_protection
  apply_immediately         = true

  tags = {
    Name = "${var.name_prefix}-postgres"
  }
}

resource "aws_secretsmanager_secret" "rds" {
  name                    = "${var.name_prefix}/rds/credentials"
  description             = "GitLab RDS PostgreSQL connection credentials"
  kms_key_id              = var.kms_key_arn
  recovery_window_in_days = var.secret_recovery_window_days
}

resource "aws_secretsmanager_secret_version" "rds" {
  secret_id = aws_secretsmanager_secret.rds.id
  secret_string = jsonencode({
    host     = aws_db_instance.gitlab.address
    port     = aws_db_instance.gitlab.port
    dbname   = aws_db_instance.gitlab.db_name
    username = aws_db_instance.gitlab.username
    password = random_password.rds.result
  })
}

# ==============================================================================
# Amazon ElastiCache for Valkey 7.2（Private DB Subnet / TLS + AUTH / Secrets Manager）
# ==============================================================================
resource "aws_elasticache_subnet_group" "this" {
  name        = "${var.name_prefix}-cache-subnet-group"
  description = "Private DB subnets for GitLab ElastiCache Valkey"
  subnet_ids  = var.db_subnet_ids
}

resource "aws_elasticache_parameter_group" "valkey7" {
  name        = "${var.name_prefix}-valkey7-params"
  family      = "valkey7"
  description = "Parameter group for GitLab ElastiCache Valkey 7.2"

  # CacheとSidekiq Queueを単一Valkeyで共有するため、ジョブ消失防止に noeviction を設定
  parameter {
    name  = "maxmemory-policy"
    value = "noeviction"
  }
}

resource "random_password" "redis" {
  length  = 32
  special = false
}

resource "aws_elasticache_replication_group" "gitlab" {
  replication_group_id = "${var.name_prefix}-valkey"
  description          = "GitLab ElastiCache for Valkey 7.2 (TLS + AUTH enabled)"

  engine               = "valkey"
  engine_version       = "7.2"
  parameter_group_name = aws_elasticache_parameter_group.valkey7.name
  node_type            = var.elasticache_node_type
  port                 = 6379

  num_cache_clusters         = var.multi_az ? 2 : 1
  automatic_failover_enabled = var.multi_az
  multi_az_enabled           = var.multi_az

  subnet_group_name  = aws_elasticache_subnet_group.this.name
  security_group_ids = [var.elasticache_sg_id]

  at_rest_encryption_enabled = true
  kms_key_id                 = var.kms_key_arn
  transit_encryption_enabled = true
  auth_token                 = random_password.redis.result

  apply_immediately = true

  tags = {
    Name = "${var.name_prefix}-valkey"
  }
}

resource "aws_secretsmanager_secret" "redis" {
  name                    = "${var.name_prefix}/elasticache/credentials"
  description             = "GitLab ElastiCache Valkey connection credentials"
  kms_key_id              = var.kms_key_arn
  recovery_window_in_days = var.secret_recovery_window_days
}

resource "aws_secretsmanager_secret_version" "redis" {
  secret_id = aws_secretsmanager_secret.redis.id
  secret_string = jsonencode({
    host       = aws_elasticache_replication_group.gitlab.primary_endpoint_address
    port       = aws_elasticache_replication_group.gitlab.port
    auth_token = random_password.redis.result
  })
}

# ==============================================================================
# GitLab EC2 IAMロールへ Secrets Manager 読み取り最小権限を付与
# ==============================================================================
data "aws_iam_policy_document" "gitlab_secrets_read" {
  statement {
    sid    = "AllowReadDatabaseAndCacheSecrets"
    effect = "Allow"

    actions = [
      "secretsmanager:GetSecretValue",
    ]

    resources = [
      aws_secretsmanager_secret.rds.arn,
      aws_secretsmanager_secret.redis.arn,
    ]
  }
}

resource "aws_iam_role_policy" "gitlab_secrets_read" {
  name   = "${var.name_prefix}-gitlab-secrets-read"
  role   = var.gitlab_ec2_role_name
  policy = data.aws_iam_policy_document.gitlab_secrets_read.json
}
