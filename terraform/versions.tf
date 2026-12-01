terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # 学習環境ではローカルステートを使用します。
  # 本番環境では以下のように S3 Backend + ネイティブロック (use_lockfile = true) または DynamoDB ロックを使用します。
  # backend "s3" {
  #   bucket       = "your-terraform-state-bucket"
  #   key          = "gitlab/terraform.tfstate"
  #   region       = "ap-northeast-1"
  #   encrypt      = true
  #   use_lockfile = true
  # }
}
