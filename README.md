# GitLab on AWS 学習プロジェクト（AWSベストプラクティス準拠）

AWS上でGitLabをホスト・運用するプロジェクト参画に向けた、段階的ハンズオン学習リポジトリです。  
Terraformを用いてAWS Well-Architected FrameworkおよびGitLab公式の推奨構成に沿って構築し、実機での管理・バックアップ・CI/CD運用までを一通り習得します。

## 学習ロードマップ

| No | パート | テーマ | ドキュメント | ステータス |
| :-: | :--- | :--- | :--- | :--- |
| **01** | Part 1: 基礎・全体設計 | DevSecOps と GitLab の開発スタイル（MR中心開発・GitLab Flow） | [docs/01-devsecops-and-gitlab-style.md](docs/01-devsecops-and-gitlab-style.md) | 完了 |
| **02** | Part 1: 基礎・全体設計 | Git の基本概念と実践操作ガイド（4領域・ブランチ・MR・コンフリクト・Git LFS） | [docs/02-git-fundamentals-and-gitlab-workflow.md](docs/02-git-fundamentals-and-gitlab-workflow.md) | 完了 |
| **03** | Part 1: 基礎・全体設計 | GitLab内部構造 & AWSベストプラクティス設計 | [docs/03-architecture-and-roadmap.md](docs/03-architecture-and-roadmap.md) | 完了 |
| **04** | Part 2: 学習ハンズオン | AWS 学習環境の設計と Terraform デプロイ（VPC・セキュリティ基盤〜GitLab本体・ACM HTTPS化・クリーンアップ） | [docs/04-aws-lab-deploy.md](docs/04-aws-lab-deploy.md) | 実装済み |
| **05** | Part 2: 学習ハンズオン | デプロイ後の初期設定・基本運用ガイド（SSL/TLS・SES・Registry・SSO・バックアップ・監視） | [docs/05-post-deploy-operations.md](docs/05-post-deploy-operations.md) | 完了 |
| **06** | Part 2: 学習ハンズオン | GitLab Runner 分離構築 & CI/CD 実践（`.gitlab-ci.yml`・AWS OIDC・閉域対策・AWS CI/CD比較と選定方法） | [docs/06-gitlab-runner-and-cicd.md](docs/06-gitlab-runner-and-cicd.md) | 完了 |
| **07** | Part 3: 本番設計・運用 | エンタープライズ方式設計・ガバナンス実装ガイド（階層グループ・RBAC・MR統制・LFS・検索・AD/LDAP・監査・閉域連携） | [docs/07-system-method-and-governance.md](docs/07-system-method-and-governance.md) | 完了 |
| **08** | Part 3: 本番設計・運用 | 大規模システム構成設計 & Ansible版GET構築実践ガイド（3k RA・RDS/ElastiCache/S3置換・Gitaly Cluster・通信ポート一覧） | [docs/08-architecture-sizing-and-ansible-get.md](docs/08-architecture-sizing-and-ansible-get.md) | 完了 |
| **09** | Part 3: 本番設計・運用 | 大規模運用保守・セキュリティ強化・移行設計ガイド（Vault Lock・監視・棚卸API・無停止更新・Hardening・移行チェックリスト） | [docs/09-enterprise-operations-and-migration.md](docs/09-enterprise-operations-and-migration.md) | 完了 |

## AWS構成図（学習環境 完成形）

![GitLab on AWS ベストプラクティス構成図](docs/images/gitlab-aws-architecture.png)

- 編集用 draw.io ファイル: [docs/diagrams/gitlab-aws-architecture.drawio](docs/diagrams/gitlab-aws-architecture.drawio)

## ディレクトリ構成

```text
.
├── docs/                  # 学習ガイド・アーキテクチャ設計書・手順書（01〜09連番）
│   ├── 01-devsecops-and-gitlab-style.md
│   ├── 02-git-fundamentals-and-gitlab-workflow.md
│   ├── 03-architecture-and-roadmap.md
│   ├── 04-aws-lab-deploy.md
│   ├── 05-post-deploy-operations.md
│   ├── 06-gitlab-runner-and-cicd.md
│   ├── 07-system-method-and-governance.md
│   ├── 08-architecture-sizing-and-ansible-get.md
│   ├── 09-enterprise-operations-and-migration.md
│   ├── diagrams/          # draw.io 構成図（AWS公式アイコン）
│   └── images/            # 構成図PNG画像
└── terraform/             # Terraform IaCコード
    ├── modules/
    │   ├── kms/           # 共有KMSキー（自動ローテーション・最小権限ポリシー）
    │   ├── network/       # VPC / 3層サブネット / NAT GW / S3 Endpoint / Flow Logs
    │   ├── security/      # 最小権限SG / IAMロール（SSM・CloudWatch・KMS）
    │   ├── acm/           # お名前.com等の外部DNS検証用ACM証明書
    │   ├── storage/       # 用途別S3バケット×5（SSE-KMS・TLS強制・Lifecycle）
    │   ├── database/      # RDS PostgreSQL 17 + ElastiCache Valkey 7.2 + Secrets Manager
    │   └── gitlab/        # ALB（TLS 1.3）+ Omnibus GitLab EC2（IMDSv2・自動構築）
    ├── versions.tf
    ├── providers.tf
    ├── main.tf
    ├── variables.tf
    ├── outputs.tf
    └── terraform.tfvars.example
```

## 前提ツール

- Terraform (`>= 1.6.0`)
- AWS CLI v2
- AWS Session Manager Plugin（任意。未導入でもAWSマネジメントコンソールから接続可能）
