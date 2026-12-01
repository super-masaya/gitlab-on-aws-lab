output "bucket_names" {
  description = "用途別S3バケット名のマップ"
  value = {
    for k, b in aws_s3_bucket.gitlab : k => b.bucket
  }
}

output "bucket_arns" {
  description = "用途別S3バケットARNのマップ"
  value = {
    for k, b in aws_s3_bucket.gitlab : k => b.arn
  }
}
