# 05. デプロイ後の初期設定・基本運用ガイド（Day-1 / Day-2 オペレーション）

[04-aws-lab-deploy.md](04-aws-lab-deploy.md) で GitLab を AWS 上に構築した後に実施すべき **「初期セキュリティ設定」「SSL/TLS暗号化」「メール送信（SES）」「Container Registry」「SSO連携」「バックアップ＆リストア」「アップグレード」「監視・ガバナンス」** を網羅した実践ガイドです。

---

## 1. 初回ログイン直後の必須セキュリティ設定（Day-1 ハードニング）

デプロイ直後のデフォルト状態には、インターネット公開・社内運用の観点で必ず閉じるべき設定があります。ログイン後 **最優先** で以下を実施します。

### ① 初期 `root` パスワード取得と変更・2FA有効化

SSM Session Manager で GitLab EC2 に接続し、初期パスワードを確認します（生成後24時間で自動削除されます）：

```bash
sudo cat /etc/gitlab/initial_root_password
```

1. ブラウザで `https://gitlab.<あなたのドメイン>` にユーザー名 **`root`** でログインします。
2. 右上アイコン → **Edit profile → Password** から強固なパスワードへ変更します。
3. **Edit profile → Account → Two-factor authentication (2FA)** を有効化します（本番では **Admin → Settings → General → Sign-in restrictions** で全ユーザーに 2FA を必須化するのが推奨）。

### ② 新規サインアップ（Sign-up）の無効化【超重要】

デフォルトでは「誰でもトップページからアカウント作成できる」設定になっています。プライベートな企業環境では必ず無効化します。

- **Admin Area → Settings → General → Sign-up restrictions**
  - `Sign-up enabled` のチェックを **外す** → Save changes

### ③ デフォルト可視性（Visibility）の制限

誤って社内リポジトリを `Public` にしてしまう事故を防ぎます。

- **Admin Area → Settings → General → Visibility and access controls**
  - Default project visibility: **`Private`**
  - Restricted visibility levels: 必要に応じて `Public` にチェックを入れて一般ユーザーの公開作成を禁止

### ④ HTTPS での Git 操作確認（Personal Access Token）

本構成（ALB L7）では SSH ではなく **HTTPS + Personal Access Token (PAT)** で Git 操作を行います。

1. **Edit profile → Access tokens** → 新規トークン発行（スコープ: `read_repository`, `write_repository`、有効期限を必ず設定）。
2. ローカルPCから `git clone` / `git push` を確認します：
   ```bash
   git clone https://gitlab.<あなたのドメイン>/<group>/<project>.git
   # Username: ユーザー名 / Password: 発行したPAT
   ```

---

## 2. Webポータルの暗号化（SSL/TLS証明書・Let's Encrypt・NGINXリロード）

GitLab の HTTPS 化には **3つの代表パターン** があります。本学習環境では AWS ベストプラクティスの **パターン①（ALB + ACM）** を採用していますが、現場の要件（End-to-End 暗号化や NLB/単体EC2構成）に応じてパターン②・③も求められるため、すべて押さえておきましょう。

| パターン                                      | TLS終端の場所        | 証明書管理                                      | 適したケース                                                                            |
| :-------------------------------------------- | :------------------- | :---------------------------------------------- | :-------------------------------------------------------------------------------------- |
| **① ALB + AWS ACM（本構成・AWS推奨）** | ALB（Public Subnet） | **ACMが完全自動更新（無料）**             | AWS上の標準構成。EC2側の証明書管理負荷ゼロ                                              |
| **② Let's Encrypt（Omnibus標準）**     | EC2内 NGINX          | Omnibusが自動発行・自動更新（無料）             | ALBを使わずEC2単体／NLB後ろで公開する構成                                               |
| **③ 手動SSL証明書配置 + NGINX**        | EC2内 NGINX          | 商用CA / 社内プライベートCAの証明書を配置・更新 | 金融・官公庁等の **End-to-End暗号化（ALB⇔EC2間もHTTPS）** や閉域網での独自CA利用 |

---

### パターン①: ALB + AWS ACM（本構成の仕組み）

- ALB の HTTPS (443) リスナーに ACM 証明書を紐づけ（TLS 1.3 ポリシー `ELBSecurityPolicy-TLS13-1-2-2021-06`）、HTTP (80) は 301 リダイレクトします。
- EC2 側の `/etc/gitlab/gitlab.rb` では以下のように設定します（`04` の Terraform User Data で設定済み）：
  ```ruby
  external_url 'https://gitlab.yourdomain.com'
  nginx['listen_port'] = 80
  nginx['listen_https'] = false
  nginx['proxy_set_headers'] = {
    "X-Forwarded-Proto" => "https",
    "X-Forwarded-Ssl" => "on"
  }
  ```

---

### パターン②: Omnibus 同梱 Let's Encrypt による自動暗号化（EC2単体 / NLB構成向け）

ALB で TLS 終端せず、**インターネットからポート 80/443 が直接 EC2 の NGINX に到達する構成** では、Omnibus 標準の Let's Encrypt 連携が使えます。

```ruby
# /etc/gitlab/gitlab.rb
external_url 'https://gitlab.yourdomain.com'

letsencrypt['enable'] = true
letsencrypt['contact_emails'] = ['infra-admin@yourdomain.com'] # 有効期限アラート通知先
letsencrypt['auto_renew'] = true
letsencrypt['auto_renew_hour'] = 3
letsencrypt['auto_renew_minute'] = 0
letsencrypt['auto_renew_day_of_month'] = "*/7" # 毎週チェックし、残30日未満で自動更新
```

適用と手動更新テスト：

```bash
sudo gitlab-ctl reconfigure
# 強制更新確認（必要時）
sudo gitlab-ctl renew-le-certs
```

> [!WARNING]
> **ALBの後ろで Let's Encrypt を使う場合の注意点**
> 本構成のように ALB の Security Group でアクセス元IPを絞っている場合、Let's Encrypt の認証サーバー（HTTP-01チャレンジ）がポート80へ到達できず発行に失敗します。IP制限のあるAWS環境では **パターン①（ALB + ACM の DNS検証）** が圧倒的にセキュアで安定します。

---

### パターン③: 独自SSL/TLS証明書の配置と無停止 NGINX リロード

商用CA証明書や社内プライベートCA証明書を使う場合、または **ALB ⇔ EC2 間も暗号化（End-to-End TLS）** する場合は、EC2 上に証明書を直接配置します。

#### 1. 証明書・秘密鍵の配置（パーミッション厳守）

中間証明書を含む **フルチェーン証明書（サーバー証明書＋中間CA証明書）** を配置します。

```bash
sudo mkdir -p /etc/gitlab/ssl
sudo chmod 755 /etc/gitlab/ssl

# 証明書(.crt)と秘密鍵(.key)を配置
sudo cp fullchain.pem /etc/gitlab/ssl/gitlab.yourdomain.com.crt
sudo cp privkey.pem   /etc/gitlab/ssl/gitlab.yourdomain.com.key

# 秘密鍵は必ず root のみ読み取り可能(0600)にする
sudo chmod 600 /etc/gitlab/ssl/gitlab.yourdomain.com.key
sudo chmod 644 /etc/gitlab/ssl/gitlab.yourdomain.com.crt
```

#### 2. `/etc/gitlab/gitlab.rb` の設定

```ruby
external_url 'https://gitlab.yourdomain.com'

letsencrypt['enable'] = false
nginx['redirect_http_to_https'] = true
nginx['ssl_certificate'] = "/etc/gitlab/ssl/gitlab.yourdomain.com.crt"
nginx['ssl_certificate_key'] = "/etc/gitlab/ssl/gitlab.yourdomain.com.key"
nginx['ssl_protocols'] = "TLSv1.2 TLSv1.3"
```

初回設定の反映：

```bash
sudo gitlab-ctl reconfigure
```

#### 3. 証明書更新時の「無停止 NGINX リロード」と確認

年次の証明書差し替え時は、`reconfigure` や `restart`（一時的な通信断が発生）ではなく、**`hup` シグナルで接続を切らずに NGINX だけリロード** するのが実務の定石です。

```bash
# 1. NGINX設定ファイルの構文チェック（リロード前に必ず実行！）
sudo /opt/gitlab/embedded/sbin/nginx -p /var/opt/gitlab/nginx -t

# 2. 無停止リロード（Graceful Reload）
sudo gitlab-ctl hup nginx

# 3. 反映された証明書の有効期限を確認
echo | openssl s_client -servername gitlab.yourdomain.com -connect 127.0.0.1:443 2>/dev/null \
  | openssl x509 -noout -dates -subject -issuer
```

---

## 3. メール送信設定（Amazon SES / SMTP）

本番運用では、ユーザー招待・パスワードリセット・MR/CI通知のために **Amazon SES（TCP 587 / STARTTLS）** を設定します。

### Step 1: AWS 側の事前準備

1. **Terraform の SG 更新**: `terraform.tfvars` で `enable_ses_egress = true` に変更して `terraform apply`（GitLab EC2 からのアウトバウンド TCP 587 を許可）。
2. **Amazon SES コンソール（`ap-northeast-1`）**:
   - ドメイン（例：`yourdomain.com`）の ID を作成し、表示された **Easy DKIM 用 CNAME（3件）** と **SPF/DMARC 用 TXT レコード** をお名前.comのDNS画面へ登録。
   - 検証完了後、本番送信を行う場合は **SES サンドボックス解除（本番アクセスリクエスト）** を申請（※学習時は自分の宛先メールアドレスを1件検証すればサンドボックスのままテスト送信可能）。
   - **SMTP 設定 → SMTP 認証情報の作成** から専用の SMTP ユーザー名・パスワードを発行。

### Step 2: `/etc/gitlab/gitlab.rb` の設定（接続先のみ記述）

```ruby
gitlab_rails['smtp_enable'] = true
gitlab_rails['smtp_address'] = "email-smtp.ap-northeast-1.amazonaws.com"
gitlab_rails['smtp_port'] = 587
gitlab_rails['smtp_domain'] = "yourdomain.com"
gitlab_rails['smtp_authentication'] = "login"
gitlab_rails['smtp_enable_starttls_auto'] = true
gitlab_rails['smtp_tls'] = false
gitlab_rails['smtp_openssl_verify_mode'] = 'peer'

gitlab_rails['gitlab_email_enabled'] = true
gitlab_rails['gitlab_email_from'] = 'gitlab@yourdomain.com'
gitlab_rails['gitlab_email_display_name'] = 'GitLab'
gitlab_rails['gitlab_email_reply_to'] = 'noreply@yourdomain.com'
```

### Step 3: SMTPパスワードの暗号化保存（Encrypted Settings）【ベストプラクティス】

`gitlab.rb` に SMTP パスワードを平文で書かず、GitLab 標準の **Encrypted Settings** へ暗号化保存します。

```bash
# エディタが起動するので user_name と password のみを記述して保存
sudo gitlab-rake gitlab:smtp:secret:edit EDITOR=vi
```

記述内容（YAML形式）：

```yaml
user_name: 'AKIA...（SES SMTPユーザー名）'
password: '（SES SMTPパスワード）'
```

保存後、設定を反映します：

```bash
sudo gitlab-ctl reconfigure
```

### Step 4: テストメール送信と確認

```bash
sudo gitlab-rails runner "Notify.test_email('your-verified-email@example.com', 'GitLab SES Test', 'Hello from GitLab on AWS!').deliver_now"
```

エラーが出た場合は、TCP 587 疎通・SES送信元アドレスの検証状態・Sidekiqログを確認します：

```bash
sudo gitlab-ctl tail sidekiq
```

---

## 4. GitLab Container Registry の有効化と AWS S3 連携

DevSecOps で Docker イメージをビルド・スキャン・保管するには、**GitLab Container Registry** を有効化し、イメージ保存先を **Amazon S3（専用バケット）** に向けます。

### 公開方式の選び方

- **方式A（本番推奨）：専用サブドメイン**（例：`https://registry.yourdomain.com`）
  - ポート 443 で完結するため、企業プロキシやファイアウォール（5050番ブロック）に引っかからない。
  - お名前.com に `registry` の CNAME（ALB向け）を追加し、ACM証明書に `registry.yourdomain.com`（またはワイルドカード `*.yourdomain.com`）を含め、ALB の **ホストヘッダーベースのリスナールール** でポート 5050 のターゲットグループへ転送する。
- **方式B（簡易）：別ポート**（例：`https://gitlab.yourdomain.com:5050`）
  - ALB に HTTPS 5050 リスナーと SG 許可ルールを追加して転送する。

### AWS 側の準備

1. 用途別 S3 バケットを1つ追加（例：`gitlab-lab-dev-registry-<suffix>`、SSE-KMS + Public Access Block + TLS強制）し、GitLab EC2 IAMロールへ読み書き権限を付与。
2. ALB に Container Registry 用ターゲットグループ（EC2 TCP `5050` 向け、ヘルスチェックパス `/v2/`・期待ステータス `200,401`）とリスナールールを作成。

### `/etc/gitlab/gitlab.rb` の設定例（ALB TLS終端 ＋ S3 IAM Role連携）

```ruby
registry_external_url 'https://registry.yourdomain.com'

# ALBでTLS終端し、EC2内のRegistry NGINXはHTTP 5050で受ける
registry_nginx['enable'] = true
registry_nginx['listen_port'] = 5050
registry_nginx['listen_https'] = false
registry_nginx['proxy_set_headers'] = {
  "X-Forwarded-Proto" => "https",
  "X-Forwarded-Ssl" => "on"
}

# 保存先を専用S3バケットへ（accesskey/secretkeyを省略してEC2のIAM Roleを自動使用！）
registry['storage'] = {
  's3' => {
    'bucket'  => 'gitlab-lab-dev-registry-<suffix>',
    'region'  => 'ap-northeast-1',
    'v4auth'  => true,
    'encrypt' => true,
    'keyid'   => 'arn:aws:kms:ap-northeast-1:<ACCOUNT_ID>:key/<KEY_ID>'
  }
}
```

反映コマンド：

```bash
sudo gitlab-ctl reconfigure
sudo gitlab-ctl status registry
```

### 動作確認（Docker Push テスト）

```bash
# 発行したPAT（スコープ: read_registry, write_registry）でログイン
docker login registry.yourdomain.com

# イメージをタグ付けしてPush
docker pull alpine:latest
docker tag alpine:latest registry.yourdomain.com/<group>/<project>/sample:1.0
docker push registry.yourdomain.com/<group>/<project>/sample:1.0
```

GitLab プロジェクトの **Deploy → Container Registry** にイメージが表示され、AWS コンソールの S3 バケットにもレイヤーファイルが暗号化保存されていれば成功です！

---

## 5. SSO / 外部IdP 認証連携（SAML 2.0 / OIDC）の設計【企業案件で必須】

企業の本番プロジェクトでは、個別パスワード管理を廃止して **AWS IAM Identity Center / Microsoft Entra ID / Okta** 等の IdP と **SSO（SAML 2.0 または OpenID Connect）** 連携するのが標準です。

### `/etc/gitlab/gitlab.rb` の基本構成（OIDC 例）

```ruby
gitlab_rails['omniauth_enabled'] = true
gitlab_rails['omniauth_allow_single_sign_on'] = ['openid_connect']
gitlab_rails['omniauth_block_auto_created_users'] = false # 厳格運用時は true（管理者承認後に有効化）
gitlab_rails['omniauth_auto_link_user'] = ['openid_connect']

gitlab_rails['omniauth_providers'] = [
  {
    name: "openid_connect",
    label: "Company SSO",
    args: {
      name: "openid_connect",
      scope: ["openid", "profile", "email"],
      response_type: "code",
      issuer: "https://<idp-issuer-url>",
      discovery: true,
      client_auth_method: "query",
      uid_field: "preferred_username",
      client_options: {
        identifier: "<CLIENT_ID>",
        secret: "<CLIENT_SECRET>", # 本番では Encrypted Settings 等で保護
        redirect_uri: "https://gitlab.yourdomain.com/users/auth/openid_connect/callback"
      }
    }
  }
]
```

> [!IMPORTANT]
> **SSO導入時の現場の鉄則（ロックアウト防止）**
> IdP 障害時に管理者までログイン不能にならないよう、**「一般ユーザーはSSO強制、緊急時用のローカル管理者（Break-glassアカウント）のみ別URLや標準ログイン＋2FAで入れる運用」** を必ず設計します。また、退職者の即時アクセス遮断のため **SCIM** または **SAML Group Sync** の要否も要件定義で確認します。

---

## 6. グループ・権限モデル（RBAC）・AWS連携の動作確認

### ① 5つの基本ロールの使い分け

| ロール               | 主な権限                                                               | 想定する利用者                   |
| :------------------- | :--------------------------------------------------------------------- | :------------------------------- |
| **Guest**      | Issue作成・コメント閲覧（原則コード閲覧不可）                          | ステークホルダー・問い合わせ窓口 |
| **Reporter**   | コード閲覧・`git clone`・Issue管理（Push不可）                       | QA・監査・閲覧専用ユーザー       |
| **Developer**  | Feature Branch への Push・MR作成・CI実行（保護ブランチへのマージ不可） | 一般開発者                       |
| **Maintainer** | **保護ブランチへのマージ**・CI変数管理・プロジェクト設定変更     | テックリード・リポジトリ管理者   |
| **Owner**      | グループ/プロジェクトの削除・メンバー権限管理・請求/統制設定           | プロジェクト責任者・基盤管理者   |

### ② Protected Branches の設定

各プロジェクトの **Settings → Repository → Protected branches** で、`main` ブランチを以下に設定します：

- **Allowed to merge**: `Maintainers`
- **Allowed to push and merge**: `No one`（直Push完全禁止・MR経由のみ強制！）
- **Allowed to force push**: `OFF`

### ③ AWS マネージドサービス分離の動作確認

SSM Session Manager で EC2 に接続し、設計通りに動作しているか検証します：

```bash
# 1. 同梱 PostgreSQL / Redis が起動していないことを確認（一覧に出ないのが正常！）
sudo gitlab-ctl status

# 2. GitLab全体のヘルスチェック（DB / Redis / Gitaly / S3 設定の整合性確認）
sudo gitlab-rake gitlab:check SANITIZE=true
```

さらにブラウザでテスト用 Issue を作成し、**任意の画像をドラッグ＆ドロップで添付** してみてください。
その後 AWS コンソールで **`gitlab-lab-dev-uploads-<suffix>` S3 バケット** を開くと、画像ファイルが **SSE-KMS 暗号化付き** で自動保存されていることが確認できます！

---

## 7. バックアップ & リストア運用（最重要 Day-2 オペレーション）

GitLab のバックアップで現場の初心者が最もやりがちな致命的ミスは、**「`gitlab-backup create` だけ取っておけば復旧できると思い込むこと」** です。

> [!CAUTION]
> **GitLab バックアップの絶対ルール：必ず「2点セット」で退避する！**
>
> 1. **データ本体**（`gitlab-backup create` → S3 `backups` バケットへ自動アップロード）
>    - RDS の DB ダンプ、Gitaly の Git リポジトリ、各種メタデータが含まれる
> 2. **設定＆暗号鍵ファイル（自動バックアップに含まれない！）**
>    - **`/etc/gitlab/gitlab.rb`**（構成ファイル）
>    - **`/etc/gitlab/gitlab-secrets.json`**（DB内のCI変数・2FAシークレット・Runnerトークン等を復号するための暗号鍵！これを失うとバックアップを復元してもログインやCIが壊れます）

### ① バックアップの実行と暗号鍵の退避

```bash
# 1. データ本体のバックアップ取得（設定済みの S3 backups バケットへ SSE-KMS で自動アップロード）
sudo gitlab-backup create

# 2. 設定ファイル＆暗号鍵のバックアップ（ローカル退避後、別S3やSecrets Manager等へ安全に保管）
sudo gitlab-ctl backup-etc
# → /etc/gitlab/config_backup/gitlab_config_<timestamp>.tar が生成されます
```

※本番では cron / systemd timer（または AWS Systems Manager Maintenance Windows）で毎日深夜に自動実行します。

### ② リストア（復旧）手順の基本フロー

**前提**: リストア先の GitLab は、**バックアップ取得時と完全に同一のバージョン** である必要があります。

```bash
# 1. 設定ファイルと gitlab-secrets.json を復元し反映
sudo gitlab-ctl reconfigure

# 2. DBへ書き込むプロセスのみ停止（Gitaly等は動かしたまま）
sudo gitlab-ctl stop puma
sudo gitlab-ctl stop sidekiq
sudo gitlab-ctl status

# 3. バックアップから復元（S3から /var/opt/gitlab/backups/ へ取得後、ファイル名のタイムスタンプ部を指定）
sudo gitlab-backup restore BACKUP=<timestamp_gitlab_version>

# 4. 再起動と整合性・復号チェック
sudo gitlab-ctl reconfigure
sudo gitlab-ctl restart
sudo gitlab-rake gitlab:check SANITIZE=true
sudo gitlab-rake gitlab:doctor:secrets
```

> [!TIP]
> **AWS RDS 自動スナップショットとの役割分担**
>
> - **RDS スナップショット + EBS スナップショット（AWS Backup）**: インフラ丸ごとの高速復旧（RTO短縮）に強い。ただし厳密な同時点整合性を取るには静止点（書き込み停止）が望ましい。
> - **`gitlab-backup`（S3）**: GitLab アプリケーションレベルで整合性の取れた論理バックアップ。別環境への移行やバージョン統一復旧に強い。
>   本番では **両方を併用** するのが AWS ベストプラクティスです。

---

## 8. アップグレード戦略（Upgrade Path）

GitLab は毎月21日前後にマイナーバージョンがリリースされます。**いきなり最新版へ飛ばすと DB マイグレーションが壊れる** ため、以下のルールを厳守します。

1. **公式 Upgrade Path Tool を必ず確認**:
   - 例：`17.5.x → 17.8.x → 17.11.x → 18.2.x` のように、必須中継バージョン（Required Stops）を順番に踏んで段階的にアップグレードします。
2. **アップグレード前の3大チェック**:
   - **Background Migrations がすべて完了しているか確認**（Admin Area → Monitoring → Background Migrations、または `sudo gitlab-rake gitlab:background_migrations:status`）。未完了のまま次へ進めると失敗します！
   - **RDS 手動スナップショット + EBS スナップショット + `gitlab-backup` + `gitlab-secrets.json`** を事前取得。
   - 外部 RDS PostgreSQL / ElastiCache Valkey のバージョンが、アップグレード先 GitLab の最小要件を満たしているか確認（例：GitLab 18系は PG 16+、19系は PG 17+）。
3. **Ubuntu でのバージョン指定アップグレード例**:
   ```bash
   sudo apt-get update
   sudo apt-get install gitlab-ce=18.x.y-ce.0
   sudo gitlab-ctl status
   sudo gitlab-rake gitlab:check SANITIZE=true
   ```

---

## 9. セキュリティガバナンス・トークン管理・レートリミット

運用開始後に放置しがちなガバナンス設定を、Admin Area で最初にルール化しておきます。

- **アクセストークンの有効期限強制**:
  - **Admin → Settings → General → Account and limit** で、PAT / Project Access Token の最大有効期限を設定（例：90日〜365日、無期限トークン禁止）。
- **レートリミット設定（可用性保護）**:
  - **Admin → Settings → Network → User and IP rate limits**
  - バグのある CI スクリプトや大量クローンによる自己DoSから GitLab（Puma/Gitaly）を保護するため、認証済み/未認証の API・Git リクエスト上限を設定。
- **監査ログ（Audit Events）の確認**:
  - **Admin → Monitoring → Audit Events**（権限変更・ログイン失敗・SSH/トークン操作等の追跡。Ultimate では外部 SIEM / CloudWatch へのストリーミングも可能）。

---

## 10. 日常監視・ログ集約・トラブルシュート早見表

### AWS CloudWatch で必ず監視・アラート設定すべき主要メトリクス

| 対象                         | 監視メトリクス                                                    | アラート目安・理由                                                                        |
| :--------------------------- | :---------------------------------------------------------------- | :---------------------------------------------------------------------------------------- |
| **EC2 (GitLab)**       | **EBS ディスク使用率**（CW Agent）                          | **80%超で警告**。Gitaly のディスクが100%になると Git Push/UI が即座に全停止します   |
| **EC2 (GitLab)**       | **メモリ使用率 / Swap使用率**                               | **85%超で警告**。Puma/Sidekiq が OOM Killer で落ちると 502 Bad Gateway が頻発します |
| **ALB**                | `HTTPCode_ELB_5XX_Count`, `UnHealthyHostCount`                | 1件以上継続で即時通知（`/-/health` 異常検知）                                           |
| **RDS PostgreSQL**     | `CPUUtilization`, `FreeStorageSpace`, `DatabaseConnections` | ストレージ枯渇・接続数枯渇の事前検知                                                      |
| **ElastiCache Valkey** | `DatabaseMemoryUsagePercentage`, `Evictions`                  | `noeviction` 設定のため、メモリ90%到達前にスケールアップが必要                          |
| **GitLab 内部**        | Sidekiq キュー滞留数・失敗ジョブ数                                | Push後にCIが動かない・通知が届かない障害の早期検知                                        |

### 主要ログファイルの場所（CloudWatch Agent で集約推奨）

- `/var/log/gitlab/gitlab-rails/production_json.log` — Web UI / エラー詳細（JSON形式）
- `/var/log/gitlab/gitlab-rails/api_json.log` — REST / GraphQL API ログ
- `/var/log/gitlab/gitlab-rails/auth_json.log` — ログイン・SSO・認証エラー
- `/var/log/gitlab/sidekiq/current` — 非同期ジョブ（CI生成・メール送信・マージ）
- `/var/log/gitlab/gitaly/current` — Gitリポジトリ操作・I/Oエラー
- `/var/log/gitlab/gitlab-workhorse/current` — Git HTTP・S3 Direct Upload・プロキシ
- `/var/log/gitlab/nginx/gitlab_error.log` — NGINX エラー・502/504 の一次切り分け

### 運用でよく使うコマンド早見表

```bash
# 全コンポーネントの稼働状態確認
sudo gitlab-ctl status

# 特定コンポーネントのリアルタイムログ確認
sudo gitlab-ctl tail gitlab-rails
sudo gitlab-ctl tail sidekiq
sudo gitlab-ctl tail gitaly

# gitlab.rb 変更の反映
sudo gitlab-ctl reconfigure

# SSL証明書差し替え時の無停止NGINXリロード
sudo gitlab-ctl hup nginx

# 環境情報・バージョン・設定のヘルスチェック
sudo gitlab-rake gitlab:env:info
sudo gitlab-rake gitlab:check SANITIZE=true

# DB内暗号化データと gitlab-secrets.json の整合性チェック
sudo gitlab-rake gitlab:doctor:secrets

# Rails コンソール起動（調査・テスト用）
sudo gitlab-rails console
```

---

▶ 次のステップ: [07-system-method-and-governance.md](07-system-method-and-governance.md)（エンタープライズ方式設計・ガバナンス実装ガイド）へ進む
