# 03. GitLab内部構造とAWSベストプラクティス設計ガイド

このドキュメントでは、AWS上にGitLabを構築する前に押さえておくべき **「GitLabのアーキテクチャ」** と **「AWSベストプラクティスとの対応関係」**、さらに **「本番大規模構成への発展ポイント」** を整理します。

---

## 0. AWS全体構成図（学習環境 完成形）

![GitLab on AWS ベストプラクティス構成図](images/gitlab-aws-architecture.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**（AWS公式アイコン `mxgraph.aws4` 使用）も用意しています：
> [`docs/diagrams/gitlab-aws-architecture.drawio`](diagrams/gitlab-aws-architecture.drawio)（[diagrams.net](https://app.diagrams.net/) や VS Code の Draw.io Integration 拡張機能で開いて編集・エクスポートできます）

---

## 1. GitLabの内部アーキテクチャを理解する

GitLabは単なる1つのWebアプリではなく、役割の異なる複数のコンポーネントの集合体です。
Linuxパッケージ版（通称 **Omnibus GitLab**）をEC2にインストールすると、これらが一括で導入されます。

![GitLab 内部アーキテクチャと AWS マネージドサービス分離構成（Web 三層構造）](images/gitlab-internal-architecture.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**（AWS公式アイコン `mxgraph.aws4` 使用）: [`docs/diagrams/gitlab-internal-architecture.drawio`](diagrams/gitlab-internal-architecture.drawio)

### 各コンポーネントの役割と「AWSでの置き換え方針」

| コンポーネント           | 役割                                                          | Omnibusデフォルト   | 本学習（AWSベストプラクティス）での配置                         |
| :----------------------- | :------------------------------------------------------------ | :------------------ | :-------------------------------------------------------------- |
| **NGINX**          | 内部リバースプロキシ                                          | EC2内同梱           | EC2内でALBからのHTTPを受信（HTTPS終端はALB＋ACMが標準）         |
| **Workhorse**      | リクエスト高速振り分け・大容量I/Oの肩代わり                   | EC2内同梱           | EC2内（Pumaの負荷を軽減する重要プロセス）                       |
| **Puma (Rails)**   | GitLabのWeb UI・REST/GraphQL API本体                          | EC2内同梱           | EC2内（ステートレス。大規模時はAuto Scaling/EKS化）             |
| **Sidekiq**        | 非同期バックグラウンドジョブ実行                              | EC2内同梱           | EC2内（ステートレス。大規模時は専用ノード分離）                 |
| **Gitaly**         | Gitリポジトリ（`.git`）への読み書きを一元管理               | EC2内同梱（EBS）    | EC2内 **暗号化gp3 EBS** に保存（※NFS/EFSは公式非推奨！） |
| **PostgreSQL**     | ユーザー・権限・Issue・MR・CI履歴等の全メタデータ             | EC2内同梱           | **Amazon RDS for PostgreSQL（v17）へ外部化**              |
| **Redis / Valkey** | セッション・キャッシュ・Sidekiqのジョブキュー                 | EC2内同梱           | **Amazon ElastiCache (Valkey/Redis) へ外部化**            |
| **Object Storage** | CI Artifacts・Git LFS・添付ファイル・パッケージ・バックアップ | EC2ローカルディスク | **Amazon S3（用途別バケット）へ外部化**                   |
| **GitLab Runner**  | CI/CDパイプライン（ジョブ）の実行エージェント                 | 別ホスト推奨        | **別EC2（Private Subnet）へ完全分離**                     |

> [!IMPORTANT]
> **現場で頻出する落とし穴①：GitリポジトリにEFS（NFS）を使ってはいけない**
> GitLab公式は、Gitリポジトリ保存先としてのNFS / Amazon EFSの利用を**非推奨（Deprecated/Unsupported）**としています。ランダムI/O性能の劣化やファイルロック不整合が起きるためです。Gitデータは必ず **Gitaly + ローカルブロックストレージ（EBS gp3）** で管理し、HA化したい場合は **Gitaly Cluster（Praefect）** を使用します。

> [!IMPORTANT]
> **現場で頻出する落とし穴②：ALBと「Git over SSH」の関係**ALB（Application Load Balancer）は **Layer 7（HTTP/HTTPS専用）** のため、`git clone git@gitlab.example.com:...` のような **SSH（TCP 22番）通信はALBを通せません**。
>
> - HTTPSでのGit操作（`git clone https://...` + Personal Access Token）のみ許可するなら **ALBのみ** でOK（セキュアかつ運用がシンプル）。
> - Git over SSH が必須のプロジェクトでは、**NLB（Network Load Balancer: L4）** を採用するか、「Web/HTTPSはALB、SSH(22)はNLB」の併用構成にします。

> [!IMPORTANT]
> **現場で頻出する落とし穴③：Amazon Aurora（PostgreSQL互換）と RDS Proxy は使わない**
>
> - **Amazon Aurora は公式非対応（Incompatible）**: GitLab公式は「完全なPostgreSQLのみサポート」と明言しており、Auroraは内部のWAL・システムビュー構造の違いにより、Database Load BalancingやGitLab Geo等で `PG::FeatureNotSupported` 等のエラーが発生します。必ず **Amazon RDS for PostgreSQL** を選定します。
> - **AWS RDS Proxy は公式未検証**: 大規模環境でDB接続プーリングが必要になった場合は、**PgBouncer** を使用します。

> [!NOTE]
> **本番環境でのメール送信（SMTP / Amazon SES）について**
> 本番運用では、ユーザー招待・パスワードリセット・MR/CI通知のためにメール送信が必須です。AWSではEC2上に自前SMTPを立てず、**Amazon SES**（TCP 587 / STARTTLS、SPF/DKIM/DMARC設定、サンドボックス解除、認証情報はGitLab Encrypted SettingsまたはSecrets Manager管理）を利用するのがベストプラクティスです。本リポジトリのセキュリティグループは `enable_ses_egress` 変数でいつでもTCP 587を開放できる設計にしています。

---

## 2. AWS Well-Architected Framework との対応表

本プロジェクトでは、AWS Well-Architectedの6本の柱に沿って以下のベストプラクティスを実装します。

| 柱                           | 本プロジェクトで採用する設計（学習環境）                                                                                                                                                                                                                                                                                              | 本番環境への拡張ポイント                                                                                                                                 |
| :--------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **セキュリティ**       | ・EC2/RDS/ElastiCacheをすべて **Private Subnet** に配置・SSHポート22を完全閉鎖し **SSM Session Manager** で接続・静的AWSキーを排除し **IAM Instance Profile** でS3接続・**IMDSv2強制**、EBS/RDS/ElastiCache/S3の**暗号化（KMS）**・ALBに**許可IP制限**、パスワードは**Secrets Manager**管理 | ・Route 53 + ACM による **HTTPS強制（TLS 1.3）**・AWS WAF導入・SAML/OIDC（IdP連携）とMFA必須化・VPC Interface Endpoint（完全閉域化）               |
| **信頼性**             | ・**Multi-AZ** サブネット設計（`ap-northeast-1a`, `1c`）・RDS/ElastiCache/S3へのステート分離・S3への定期バックアップ＆リストア手順確立                                                                                                                                                                                      | ・RDS Multi-AZ、ElastiCache Multi-AZ（レプリカ）・NAT Gatewayを各AZへ配置（`single_nat_gateway = false`）・EKS/ASGによるアプリ層冗長化・Gitaly Cluster |
| **運用上の優秀性**     | ・全インフラを **Terraform（モジュール分割）** でコード管理・CloudWatch Logs（VPC Flow Logs / GitLabログ）集約・User Dataによる再現可能な自動セットアップ                                                                                                                                                                       | ・Terraform StateのS3＋ロック管理・GitLab Environment Toolkit (GET) の活用・Prometheus + Grafana / CloudWatch Alarms監視                                 |
| **パフォーマンス効率** | ・EBSに **gp3** を採用（容量とIOPSを独立設計）・S3 Gateway EndpointでS3通信をNAT GW迂回・高速化・DB/Cacheをマネージドサービスへオフロード                                                                                                                                                                                       | ・バースト系（`t3`/`t4g`）を避け `m6i`/`r6i` 系を選定・大規模時は **PgBouncer** でDB接続プーリング（※RDS ProxyはGitLab未検証のため注意）  |
| **コスト最適化**       | ・学習時は `single_nat_gateway = true` でNAT課金を半減・検証時のみ `terraform apply`、終了後 `terraform destroy`・S3 Lifecycleルールで古いArtifacts/Backupsを自動削除                                                                                                                                                           | ・Compute Savings Plans / Reserved Instances・S3 Intelligent-Tiering / Glacier移行・GitLab Runnerのスポットインスタンス＋オートスケール                  |
| **持続可能性**         | ・不要時の環境停止・削除によるアイドルリソース削減・Graviton（`t4g`）のRDS/ElastiCache採用                                                                                                                                                                                                                                          | ・アプリ層・RunnerへのAWS Graviton（ARM64）適用検討                                                                                                      |

---

## 3. 本番・大規模構成（GitLab Reference Architecture / GET）との違い

実際の本番プロジェクトでは、想定ユーザー数に応じてGitLab公式の **Reference Architecture（リファレンスアーキテクチャ）** を選択します。

| ユーザー規模   | 推奨構成                                                                                                          | 今回の学習との位置づけ                                                                                                        |
| :------------- | :---------------------------------------------------------------------------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------------- |
| 〜500〜1,000人 | **シングルノード + マネージドサービス分離**（EC2 + RDS + ElastiCache + S3）                                 | **★今回構築する構成**。小〜中規模の本番でもそのまま通用する実用的な設計。                                              |
| 1,000〜3,000人 | **Multi-Node Omnibus** または **Cloud Native Hybrid（EKS + Gitaly on EC2 + RDS + ElastiCache + S3）** | アプリ層（Webservice/Sidekiq）をEKS（Helm Chart）でスケールさせ、Gitデータ（Gitaly）はEC2に置くハイブリッド構成が現在の主流。 |
| 5,000人〜      | **GET（GitLab Environment Toolkit）** によるフルスケール自動構築                                            | Terraform + Ansible を使ったGitLab公式の構築ツールキット。Gitaly ClusterやPgBouncer、複数Redis（Cache/Queue分離）等を構成。   |

今回学ぶ **「VPC3層分離・IAM Role連携・RDS/ElastiCache/S3外出し・Runner分離・`gitlab.rb`/バックアップ運用」** は、小規模から大規模（EKS/GET）まで共通する**土台の知識**です。

---

## 4. 検証時の注意点とコスト目安

- **リージョン**: 東京リージョン（`ap-northeast-1`）
- **HTTPS化（お名前.com DNS + AWS ACM）**:
  - 既存のドメイン（お名前.com）のサブドメイン（例：`gitlab.yourdomain.com`）に対し、AWS ACMで無料のSSL証明書を発行します。
  - お名前.com側のDNSレコードに **ACM検証用CNAME（1件）** と **ALB向けCNAME（1件）** を登録するだけで、Route 53の追加料金なし・既存ドメインへの影響ゼロで完全なHTTPS構成（TLS 1.3 + HTTP→HTTPS 301リダイレクト）を実現します。
- **時間あたりコスト目安（全リソース稼働時）**:
  - ネットワーク・KMS基盤のみ先行検証時（NAT GW 1台 + KMS 1キー）: 約 **$0.065/時間**（約10円/時間）
  - [04-aws-lab-deploy.md](04-aws-lab-deploy.md) 全体稼働時（+ EC2 `t3.large` + RDS `db.t4g.medium` + ElastiCache `cache.t4g.micro` + ALB）: 約 **$0.28〜$0.35/時間**（約45〜55円/時間）
  - 検証終了後は必ず `terraform destroy` を実行し、意図しない継続課金を防ぎます。
