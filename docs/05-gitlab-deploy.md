# 05. GitLab本体 + マネージドサービス分離構成のデプロイ手順（お名前.com + ACM HTTPS化）

このステップでは、[04-network-security.md](04-network-security.md) のネットワーク・セキュリティ基盤の上に以下を構築し、**`https://gitlab.<あなたのドメイン>`** でアクセスできる本番準拠の GitLab 環境を立ち上げます。

- **AWS ACM**: お名前.comのサブドメイン向け無料SSL証明書
- **Amazon S3（5バケット分離）**: `artifacts` / `lfs` / `uploads` / `packages` / `backups`（SSE-KMS + IAM Role接続・静的キーゼロ）
- **Amazon RDS for PostgreSQL 17**: Private DB Subnet / KMS暗号化 / Secrets Manager管理
- **Amazon ElastiCache for Valkey 7.2**: Private DB Subnet / TLS + AUTH / Secrets Manager管理
- **ALB + GitLab Omnibus EC2**: TLS 1.3 HTTPS終端・HTTP→HTTPS 301リダイレクト・IMDSv2強制・User Dataによる完全自動セットアップ

---

## Step 0: `terraform.tfvars` の作成とAWS認証確認

### 1. AWS CLI認証の確認
```bash
aws sts get-caller-identity
```
意図した検証用AWSアカウントに接続されていることを確認してください。

### 2. 自分のグローバルIPを確認
```bash
curl -s https://checkip.amazonaws.com
```

### 3. `terraform/terraform.tfvars` を作成
```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
```

`terraform/terraform.tfvars` を開き、以下の2か所を自分の環境に合わせて書き換えます：
- `allowed_cidr_blocks`: 確認した自分のグローバルIP（例：`["203.0.113.10/32"]`）
- `gitlab_domain_name`: お名前.com で保有しているドメインのサブドメイン（例：`"gitlab.example.com"`）

---

## Step 1: ACM証明書の作成とお名前.comでのDNS検証（約5分）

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

### お名前.com での登録手順（ハマりポイントに注意！）
1. お名前.com Navi にログイン → **ドメイン → DNS関連機能の設定 → DNSレコード設定を利用する** を開きます。
2. 新規レコードとして以下を追加します：
   - **ホスト名**: `record_name` から **`.example.com.`（ルートドメインと末尾ドット）を除いた部分** を入力
     - 例：`_a1b2c3d4e5.gitlab.example.com.` の場合 → **`_a1b2c3d4e5.gitlab`**
   - **TYPE**: **`CNAME`**
   - **TTL**: `300`（またはデフォルト `3600`）
   - **VALUE**: `record_value` の値（お名前.com の入力欄が末尾ドットを弾く場合は末尾の `.` を除く）
3. 「追加」→「確認画面へ進む」→「設定する」で反映します。

### 証明書の発行完了を確認
数分後、以下のコマンド（または AWS コンソールの Certificate Manager 画面）でステータスが **`ISSUED`** になったことを確認します：

```bash
aws acm describe-certificate \
  --region ap-northeast-1 \
  --certificate-arn "$(terraform output -raw acm_certificate_arn)" \
  --query 'Certificate.Status'
```

`"ISSUED"` と表示されたら Step 2 へ進みます！

---

## Step 2: 全リソースの一括デプロイ（約10〜15分）

```bash
cd terraform
terraform plan
terraform apply
```

> [!NOTE]
> RDS と ElastiCache のプロビジョニングに約8〜12分かかります。  
> `terraform apply` 完了後、さらに EC2 内部の User Data（GitLab Omnibus のインストールと初回 `gitlab-ctl reconfigure`）に **約8〜10分** かかります。

---

## Step 3: お名前.com へ ALB 向け CNAME レコードを登録

`terraform apply` 完了後、出力された `alb_dns_name` を確認します：

```bash
terraform output alb_dns_name
```

お名前.com の「DNSレコード設定」で、もう1件レコードを追加します：
- **ホスト名**: サブドメイン部分のみ（例：`gitlab.example.com` なら **`gitlab`**）
- **TYPE**: **`CNAME`**
- **TTL**: `300`
- **VALUE**: 出力された `alb_dns_name`（例：`gitlab-lab-dev-alb-123456789.ap-northeast-1.elb.amazonaws.com`）

---

## Step 4: SSM Session Manager で EC2 へ接続＆構築状況を確認

SSH ポート 22 は完全閉鎖しているため、**AWS Systems Manager Session Manager** で接続します。

- **方法A（AWSコンソール・プラグイン不要）**:  
  EC2 コンソール → `gitlab-lab-dev-gitlab-ec2` を選択 → **接続** → **セッションマネージャー** → **接続**
- **方法B（ローカルCLI）**:  
  ※未導入の場合は `brew install --cask session-manager-plugin`
  ```bash
  aws ssm start-session --region ap-northeast-1 --target "$(terraform output -raw gitlab_instance_id)"
  ```

EC2 に接続できたら、以下でブートストラップの進捗を確認します：

```bash
# セットアップログの確認（"=== GitLab bootstrap completed successfully ===" が出れば完了！）
sudo tail -f /var/log/gitlab-bootstrap.log
```

完了後、初期 `root` パスワードを確認します（24時間で自動削除される仕様です）：

```bash
sudo cat /etc/gitlab/initial_root_password
```

さらに、GitLab の全コンポーネントが正常に RDS / ElastiCache / S3 と接続できているかチェックします：

```bash
sudo gitlab-ctl status
sudo gitlab-rake gitlab:check SANITIZE=true
```

---

## Step 5: ブラウザで HTTPS アクセス＆動作確認

1. ブラウザで `https://gitlab.<あなたのドメイン>` を開きます（`http://...` で開くと自動で `https://...` に301リダイレクトされることも確認できます！）。
2. アドレスバーに **鍵マーク（ACM証明書・TLS 1.3）** が表示されることを確認します。
3. ユーザー名 **`root`** と Step 4 で取得した初期パスワードでログインし、すぐにパスワードを変更します。
4. AWS コンソールで **EC2 → ターゲットグループ（`gitlab-lab-dev-tg`）** を開き、`/-/health` ヘルスチェックが **`healthy`** になっていることを確認します。

---

## 検証終了時のクリーンアップ（課金停止）

検証が終わったら、以下で全リソースを削除できます：

```bash
cd terraform
terraform destroy
```

> [!TIP]
> - 学習用設定（`force_destroy = true`, `skip_final_snapshot = true`, `secret_recovery_window_days = 0`）にしているため、1コマンドで綺麗に全削除できます。
> - お名前.com に追加した CNAME レコード2件も、不要であれば削除しておくとクリーンです（再検証でまた使う予定がある場合はそのままでも課金は発生しません）。
