# 04. ネットワーク & セキュリティ基盤の設計と確認（Terraform）

このステップでは、GitLab本体やRDSを載せる土台となる **VPC・暗号化（KMS）・セキュリティグループ・IAMロール** を Terraform で構築します。

---

## 1. 構築されるAWSリソースと設計ポイント

![ネットワーク & セキュリティ基盤構成図](images/phase1-network-security.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**（AWS公式アイコン `mxgraph.aws4` 使用）: [`docs/diagrams/phase1-network-security.drawio`](diagrams/phase1-network-security.drawio)

### AWSベストプラクティスの学習ポイント

1. **3層サブネット分離 + Multi-AZ**
   - `Public`（ALB・NAT GW）、`Private App`（GitLab EC2・Runner）、`Private DB`（RDS・ElastiCache）を明確に分離しています。
   - `Private DB` のルートテーブルには **NAT Gateway への経路すら置かない完全閉域設計** です。
2. **NAT GatewayのコストとHAの切り替え（`single_nat_gateway`）**
   - 学習時は `single_nat_gateway = true`（1台）でコストを半減しつつ、本番では `false` に変更するだけで全AZ冗長構成に切り替えられる設計にしています。
3. **S3 Gateway Endpoint の配置**
   - GitLabは Artifacts / LFS / Backups で大容量データをS3とやり取りします。S3 Gateway Endpoint（無料）を App ルートテーブルに紐づけることで、**NAT Gateway のデータ処理料金を回避しつつ AWS 内部ネットワークで高速転送** できます。
4. **SSH 22番の完全閉鎖 + SSM Session Manager**
   - 踏み台サーバー（Bastion）や SSH 鍵ペアの管理リスクをなくすため、EC2 には `AmazonSSMManagedInstanceCore` を付与し、SG 上もポート 22 は一切開きません。
5. **SG参照チェーン & アウトバウンド最小権限**
   - IPアドレスではなく **セキュリティグループID同士の参照**（`ALB SG → GitLab App SG → RDS/ElastiCache SG`）で制御します。
   - アウトバウンドも無制限（`0.0.0.0/0` 全許可）にせず、HTTPS/HTTP・VPC DNS(53)・Amazon Time Sync(123)・DB/Cache ポートのみに絞っています。
   - **実務ポイント**: Private Subnet の Runner が Public ALB へアクセスする際は NAT Gateway の EIP 経由になるため、ALB SG には「自分の許可IP」に加えて「NAT Gateway の EIP」も自動で許可する設計にしています。
6. **KMS 暗号化 + 自動鍵ローテーション + VPC Flow Logs**
   - カスタマー管理の KMS キー（自動ローテーション有効）を作成し、CloudWatch Logs（VPC Flow Logs）や次のステップ（`05`）の EBS / RDS / S3 / Secrets Manager で横断的に利用します。

---

## 2. 事前準備（`terraform.tfvars` の作成）

実際のAWSへ適用する前に、`terraform/terraform.tfvars.example` をコピーして自分のグローバルIPを設定します。

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
```

自分の現在のグローバルIPアドレスを確認します：

```bash
curl -s https://checkip.amazonaws.com
```

取得したIP（例: `203.0.113.10`）を `terraform/terraform.tfvars` の `allowed_cidr_blocks` に `/32` 付きで設定してください。

> [!NOTE]
> `terraform.tfvars` は `.gitignore` で除外されているため、Gitに誤ってコミットされることはありません。

---

## 3. 実行手順（AWSへデプロイして確認する場合）

> [!IMPORTANT]
> 現在 `terraform/` ディレクトリには **GitLab本体デプロイ（`05`: ACM・RDS・ElastiCache・S3・ALB・GitLab EC2）まで統合済み** です。  
> - **GitLab本体まで一括でデプロイする場合（推奨）**: [05-gitlab-deploy.md](05-gitlab-deploy.md) の手順（Step 1: ACM検証 → Step 2: 全体apply）に従って実行してください。
> - **ネットワーク・セキュリティ基盤（VPC・KMS・SG・IAM）のみを単体で先行デプロイして確認したい場合**: 以下の通り `-target` オプションを指定して実行できます。

```bash
cd terraform

# 1. プロバイダとモジュールの初期化
terraform init

# 2. ネットワーク・セキュリティ基盤のみの作成プラン確認
terraform plan -target=module.kms -target=module.network -target=module.security

# 3. ネットワーク・セキュリティ基盤のみをデプロイ（NAT Gateway等で約10円/時間の課金が開始されます）
terraform apply -target=module.kms -target=module.network -target=module.security
```

### AWSコンソールでの確認ポイント
- **VPC → リソースマップ**: 3層 × 2AZ のサブネットと、ルートテーブル・S3 Endpoint・NAT GW の接続関係が視覚的に確認できます。
- **EC2 → セキュリティグループ**: 各 SG のインバウンド／アウトバウンドが最小権限になっていることを確認します。
- **CloudWatch → ロググループ**: `/aws/vpc/gitlab-lab-dev/flow-logs` が KMS 暗号化付きで作成されていることを確認します。

### 検証終了時のクリーンアップ
```bash
terraform destroy
```
> [!NOTE]
> KMSキーは削除保護のため `destroy` 実行後に「削除保留（7日間）」ステータスになります（削除保留中は課金されません）。
