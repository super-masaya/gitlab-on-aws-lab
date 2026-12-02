# 04. AWS 学習環境の設計と Terraform デプロイ手順（ネットワーク基盤〜GitLab本体・ACM HTTPS化）

このステップでは、Terraform を使って AWS 上に **ネットワーク・セキュリティ基盤（VPC・KMS・最小権限SG・IAM）** と **マネージドサービス分離型の GitLab 環境（ACM・S3・RDS・ElastiCache・ALB・Omnibus GitLab EC2）** を構築し、**`https://gitlab.<あなたのドメイン>`** で安全にアクセスできる学習環境を立ち上げます。

---

## 1. ネットワーク・セキュリティ基盤の設計ポイント

![ネットワーク & セキュリティ基盤構成図](images/phase1-network-security.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**（AWS公式アイコン `mxgraph.aws4` 使用）: [`docs/diagrams/phase1-network-security.drawio`](diagrams/phase1-network-security.drawio)

### AWS ベストプラクティスの学習ポイント
1. **3層サブネット分離 + Multi-AZ**
   - `Public`（ALB・NAT GW）、`Private App`（GitLab EC2・Runner）、`Private DB`（RDS・ElastiCache）を明確に分離しています。
   - `Private DB` のルートテーブルには **NAT Gateway への経路すら置かない完全閉域設計** です。
2. **NAT Gateway のコストと HA の切り替え（`single_nat_gateway`）**
   - 学習時は `single_nat_gateway = true`（1台）でコストを半減しつつ、本番では `false` に変更するだけで全 AZ 冗長構成に切り替えられる設計にしています。
3. **S3 Gateway Endpoint の配置**
   - GitLab は Artifacts / LFS / Backups で大容量データを S3 とやり取りします。S3 Gateway Endpoint（無料）を App ルートテーブルに紐づけることで、**NAT Gateway のデータ処理料金を回避しつつ AWS 内部ネットワークで高速転送** できます。
4. **SSH 22番の完全閉鎖 + SSM Session Manager**
   - 踏み台サーバー（Bastion）や SSH 鍵ペアの管理リスクをなくすため、EC2 には `AmazonSSMManagedInstanceCore` を付与し、SG 上もポート 22 は一切開きません。
5. **SG 参照チェーン & アウトバウンド最小権限**
   - IP アドレスではなく **セキュリティグループ ID 同士の参照**（`ALB SG → GitLab App SG → RDS/ElastiCache SG`）で制御し、アウトバウンドも必要最小限ポートのみに絞っています。
   - **実務ポイント**: Private Subnet の Runner が Public ALB へアクセスする際は NAT Gateway の EIP 経由になるため、ALB SG には「自分の許可 IP」に加えて「NAT Gateway の EIP」も自動で許可する設計にしています。
6. **KMS 暗号化 + 自動鍵ローテーション + VPC Flow Logs**
   - カスタマー管理の KMS キー（自動ローテーション有効）を作成し、CloudWatch Logs（VPC Flow Logs）・EBS・RDS・S3・Secrets Manager で横断的に利用します。

### デプロイされる GitLab 本体・マネージドサービス
- **AWS ACM**: 独自ドメイン（お名前.com 等）のサブドメイン向け無料 SSL 証明書
- **Amazon S3（5バケット分離）**: `artifacts` / `lfs` / `uploads` / `packages` / `backups`（SSE-KMS + IAM Role 接続・静的キーゼロ）
- **Amazon RDS for PostgreSQL 17**: Private DB Subnet / KMS 暗号化 / Secrets Manager 管理
- **Amazon ElastiCache for Valkey 7.2**: Private DB Subnet / TLS + AUTH / Secrets Manager 管理
- **ALB + GitLab Omnibus EC2**: TLS 1.3 HTTPS 終端・HTTP→HTTPS 301 リダイレクト・IMDSv2 強制・User Data による完全自動セットアップ

---

## 2. デプロイ手順（お名前.com + ACM HTTPS化）

### Step 0: `terraform.tfvars` の作成と AWS 認証確認

1. **AWS CLI 認証の確認**（意図した検証用 AWS アカウントに接続されていることを確認）:
   ```bash
   aws sts get-caller-identity
   ```
2. **自分のグローバル IP を確認**:
   ```bash
   curl -s https://checkip.amazonaws.com
   ```
3. **`terraform/terraform.tfvars` を作成**:
   ```bash
   cd terraform
   cp terraform.tfvars.example terraform.tfvars
   ```
   `terraform/terraform.tfvars` を開き、以下の2か所を自分の環境に合わせて書き換えます：
   - `allowed_cidr_blocks`: 確認した自分のグローバル IP（例：`["203.0.113.10/32"]`）
   - `gitlab_domain_name`: 保有ドメインのサブドメイン（例：`"gitlab.example.com"`）

> [!NOTE]
> `terraform.tfvars` は `.gitignore` で除外されているため、Git に誤ってコミットされることはありません。

### Step 1: ACM 証明書の作成と DNS 検証（約5分）

ALB の HTTPS リスナーを作成する前に、まず **ACM 証明書だけ** を先行作成して発行済み（`ISSUED`）にします。

```bash
cd terraform
terraform init
terraform apply -target='module.acm[0]'
```

完了すると `acm_dns_validation_records` に以下のような値が出力されます：
```hcl
acm_dns_validation_records = [
  {
    domain_name  = "gitlab.example.com"
    record_name  = "_a1b2c3d4e5.gitlab.example.com."
    record_type  = "CNAME"
    record_value = "_x9y8z7w6v5.jkddzztszm.acm-validations.aws."
  },
]
```

#### お名前.com での登録手順（ハマりポイントに注意！）
1. お名前.com Navi にログイン → **ドメイン → DNS関連機能の設定 → DNSレコード設定を利用する** を開きます。
2. 新規レコードとして以下を追加します：
   - **ホスト名**: `record_name` から **`.example.com.`（ルートドメインと末尾ドット）を除いた部分** を入力
     - 例：`_a1b2c3d4e5.gitlab.example.com.` の場合 → **`_a1b2c3d4e5.gitlab`**
   - **TYPE**: **`CNAME`**
   - **TTL**: `300`（またはデフォルト `3600`）
   - **VALUE**: `record_value` の値（入力欄が末尾ドットを弾く場合は末尾の `.` を除く）
3. 「追加」→「確認画面へ進む」→「設定する」で反映します。

#### 証明書の発行完了を確認
数分後、ステータスが **`ISSUED`** になったことを確認します：
```bash
aws acm describe-certificate \
  --region ap-northeast-1 \
  --certificate-arn "$(terraform output -raw acm_certificate_arn)" \
  --query 'Certificate.Status'
```

### Step 2: 全リソースの一括デプロイ（約10〜15分）

```bash
cd terraform
terraform plan
terraform apply
```

> [!NOTE]
> - RDS と ElastiCache のプロビジョニングに約8〜12分、`terraform apply` 完了後の EC2 内 User Data（GitLab Omnibus のインストールと初回 `gitlab-ctl reconfigure`）にさらに **約8〜10分** かかります。
> - **補足（ネットワーク・セキュリティ基盤のみ先行確認したい場合）**: 学習用に VPC・KMS・SG・IAM だけ単体で確認したい場合は `terraform apply -target=module.kms -target=module.network -target=module.security` で段階適用も可能です（NAT GW 等で約10円/時間）。

### Step 3: DNS へ ALB 向け CNAME レコードを登録

`terraform apply` 完了後、出力された `alb_dns_name` を確認し、お名前.com の「DNSレコード設定」へもう1件登録します。

```bash
terraform output alb_dns_name
```

- **ホスト名**: サブドメイン部分のみ（例：`gitlab.example.com` なら **`gitlab`**）
- **TYPE**: **`CNAME`** / **TTL**: `300`
- **VALUE**: 出力された `alb_dns_name`

### Step 4: AWS コンソール＆ SSM Session Manager で構築状況を確認

1. **AWS コンソールでの基盤確認**:
   - **VPC → リソースマップ**: 3層 × 2AZ のサブネット、ルートテーブル、S3 Endpoint、NAT GW の接続関係を確認。
   - **EC2 → セキュリティグループ**: 各 SG のインバウンド／アウトバウンドが最小権限になっていることを確認。
   - **CloudWatch → ロググループ**: `/aws/vpc/gitlab-lab-dev/flow-logs` が KMS 暗号化付きで作成されていることを確認。
2. **SSM Session Manager で GitLab EC2 へ接続**:
   - **AWS コンソール**: EC2 → `gitlab-lab-dev-gitlab-ec2` → **接続** → **セッションマネージャー**
   - **ローカル CLI**:
     ```bash
     aws ssm start-session --region ap-northeast-1 --target "$(terraform output -raw gitlab_instance_id)"
     ```
3. **ブートストラップ完了・初期パスワード・全コンポーネント疎通確認**:
   ```bash
   # "=== GitLab bootstrap completed successfully ===" が出れば完了
   sudo tail -f /var/log/gitlab-bootstrap.log

   # 初期 root パスワードを確認（24時間で自動削除）
   sudo cat /etc/gitlab/initial_root_password

   # 全コンポーネントの稼働状態と RDS / ElastiCache / S3 整合性チェック
   sudo gitlab-ctl status
   sudo gitlab-rake gitlab:check SANITIZE=true
   ```

### Step 5: ブラウザで HTTPS アクセス＆動作確認

1. ブラウザで `https://gitlab.<あなたのドメイン>` を開きます（`http://...` が自動で `https://...` に301リダイレクトされることも確認）。
2. アドレスバーに **鍵マーク（ACM 証明書・TLS 1.3）** が表示されることを確認します。
3. ユーザー名 **`root`** と Step 4 で取得した初期パスワードでログインし、すぐにパスワードを変更します。
4. AWS コンソールで **EC2 → ターゲットグループ（`gitlab-lab-dev-tg`）** を開き、`/-/health` ヘルスチェックが **`healthy`** になっていることを確認します。

---

## 3. 検証終了時のクリーンアップ（課金停止）

[05-post-deploy-operations.md](05-post-deploy-operations.md) 等のハンズオン検証が完了したら、意図しない継続課金を防ぐため以下で全リソースを削除します：

```bash
cd terraform
terraform destroy
```

> [!TIP]
> - 学習用設定（`force_destroy = true`, `skip_final_snapshot = true`, `secret_recovery_window_days = 0`）にしているため、1コマンドで綺麗に全削除できます。
> - KMS キーは削除保護のため `destroy` 実行後に「削除保留（7日間）」ステータスになります（削除保留中は課金されません）。
> - DNS 側へ追加した CNAME レコード2件も不要であれば削除しておくとクリーンです。

---

▶ 次のステップ: [05-post-deploy-operations.md](05-post-deploy-operations.md)（デプロイ後の初期設定・基本運用ガイド）へ進む
