# ------------------------------------------------------------------------------
# 用途別 S3 バケット群（GitLab公式ベストプラクティス：データ種別ごとに分離）
# - Public Access 完全ブロック
# - SSE-KMS 暗号化 + S3 Bucket Key（KMS APIコスト最適化）
# - TLS (HTTPS) 通信強制バケットポリシー
# - Lifecycle ルール（古いArtifacts / Backups の自動削除）
# - 静的アクセスキー不使用（GitLab EC2 IAMロールへ最小権限付与）
# ------------------------------------------------------------------------------
locals {
  bucket_types = toset([
    "artifacts",
    "lfs",
    "uploads",
    "packages",
    "backups",
  ])

  bucket_names = {
    for k in local.bucket_types :
    k => "${var.name_prefix}-${k}-${var.bucket_suffix}"
  }
}

resource "aws_s3_bucket" "gitlab" {
  for_each = local.bucket_names

  bucket        = each.value
  force_destroy = var.force_destroy

  tags = {
    Name    = each.value
    Purpose = "gitlab-${each.key}"
  }
}

resource "aws_s3_bucket_public_access_block" "gitlab" {
  for_each = aws_s3_bucket.gitlab

  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "gitlab" {
  for_each = aws_s3_bucket.gitlab

  bucket = each.value.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "gitlab" {
  for_each = aws_s3_bucket.gitlab

  bucket = each.value.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

# HTTP（非暗号化）でのS3アクセスを全面拒否
data "aws_iam_policy_document" "enforce_tls" {
  for_each = aws_s3_bucket.gitlab

  statement {
    sid    = "DenyInsecureTransport"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]

    resources = [
      each.value.arn,
      "${each.value.arn}/*",
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "enforce_tls" {
  for_each = aws_s3_bucket.gitlab

  bucket = each.value.id
  policy = data.aws_iam_policy_document.enforce_tls[each.key].json

  depends_on = [aws_s3_bucket_public_access_block.gitlab]
}

# 古い CI Artifacts と Backups を自動期限切れにしてコスト最適化
resource "aws_s3_bucket_lifecycle_configuration" "expiration" {
  for_each = toset(["artifacts", "backups"])

  bucket = aws_s3_bucket.gitlab[each.key].id

  rule {
    id     = "expire-old-${each.key}"
    status = "Enabled"

    filter {}

    expiration {
      days = each.key == "backups" ? var.backup_retention_days : var.artifacts_retention_days
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# GitLab EC2 IAMロールへ対象5バケットのみの最小権限ポリシーを付与
data "aws_iam_policy_document" "gitlab_s3_access" {
  statement {
    sid    = "AllowGitLabObjectStorageAccess"
    effect = "Allow"

    actions = [
      "s3:PutObject",
      "s3:GetObject",
      "s3:DeleteObject",
      "s3:ListBucket",
      "s3:GetBucketLocation",
      "s3:AbortMultipartUpload",
      "s3:ListMultipartUploadParts",
      "s3:ListBucketMultipartUploads",
    ]

    resources = flatten([
      for b in aws_s3_bucket.gitlab : [b.arn, "${b.arn}/*"]
    ])
  }
}

resource "aws_iam_role_policy" "gitlab_s3_access" {
  name   = "${var.name_prefix}-gitlab-s3-access"
  role   = var.gitlab_ec2_role_name
  policy = data.aws_iam_policy_document.gitlab_s3_access.json
}
