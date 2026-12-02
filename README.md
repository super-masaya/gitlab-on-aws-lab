# GitLab on AWS 学習プロジェクト（AWSベストプラクティス準拠）

AWS上でGitLabをホスト・運用するプロジェクト参画に向けた、段階的ハンズオン学習リポジトリです。  
Terraformを用いてAWS Well-Architected FrameworkおよびGitLab公式の推奨構成に沿って構築し、実機での管理・バックアップ・CI/CD運用までを一通り習得します。

## 学習ロードマップ

| No | 分類 | テーマ | ドキュメント | ステータス |
| :-: | :--- | :--- | :--- | :--- |
| **01** | 基礎 | DevSecOps と GitLab の開発スタイル（MR中心開発・GitLab Flow） | [docs/01-devsecops-and-gitlab-style.md](docs/01-devsecops-and-gitlab-style.md) | 完了 |
| **02** | 基礎 | Git の基本概念と実践操作ガイド（4領域・ブランチ・MR・コンフリクト・Git LFS） | [docs/02-git-fundamentals-and-gitlab-workflow.md](docs/02-git-fundamentals-and-gitlab-workflow.md) | 完了 |
| **03** | 設計 | GitLab内部構造 & AWSベストプラクティス設計 | [docs/03-architecture-and-roadmap.md](docs/03-architecture-and-roadmap.md) | 完了 |
| **04** | 学習構築 | ネットワーク & セキュリティ基盤（Terraform） | [docs/04-network-security.md](docs/04-network-security.md) | 実装済み |
| **05** | 学習構築 | GitLab本体 + RDS / ElastiCache / S3 / ALB + ACM HTTPS化 | [docs/05-gitlab-deploy.md](docs/05-gitlab-deploy.md) | 実装済み |
| **06** | 基本運用 | デプロイ後の初期設定・基本運用ガイド（SSL/TLS・SES・Registry・SSO・バックアップ・監視） | [docs/06-post-deploy-operations.md](docs/06-post-deploy-operations.md) | 完了 |
| **07** | 本番設計 | エンタープライズ方式設計・ガバナンス実装ガイド（階層グループ・RBAC・MR統制・LFS・検索・AD/LDAP・監査・閉域連携） | [docs/07-system-method-and-governance.md](docs/07-system-method-and-governance.md) | 完了 |
| **08** | 本番設計 | 大規模システム構成設計 & Ansible版GET構築実践ガイド（3k RA・RDS/ElastiCache/S3置換・Gitaly Cluster・通信ポート一覧） | [docs/08-architecture-sizing-and-ansible-get.md](docs/08-architecture-sizing-and-ansible-get.md) | 完了 |
| **09** | 本番運用 | 大規模運用保守・セキュリティ強化・移行設計ガイド（AWS Backup Vault Lock・監視・棚卸API・無停止更新・Hardening・移行） | [docs/09-enterprise-operations-and-migration.md](docs/09-enterprise-operations-and-migration.md) | 完了 |
| **10** | 拡張 | GitLab Runner分離構築 & CI/CD実践 | （作成予定） | 未着手 |
| **11** | 仕上げ | クリーンアップ & 本番移行チェックリスト | （作成予定） | 未着手 |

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
│   ├── 04-network-security.md
│   ├── 05-gitlab-deploy.md
│   ├── 06-post-deploy-operations.md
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
