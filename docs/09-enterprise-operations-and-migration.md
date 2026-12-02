# 09. 大規模運用保守・セキュリティ強化・移行設計ガイド（Self-Managed on AWS）

本ドキュメントでは、AWS 上の **Self-Managed GitLab**（特に 3,000ユーザー規模以上の HA 構成および閉域エンタープライズ環境）を長期にわたり安全・安定的に維持するための **「運用保守設計」「セキュリティ強化（Hardening）」「移行方式」** を解説します。  
基本の単一ノード運用手順（[05-post-deploy-operations.md](05-post-deploy-operations.md)）から一歩踏み込み、大規模構成特有の課題と解決策を整理しています。

---

## 1. バックアップ・リストアと大規模構成の改ざん防止設計

### 1.1 標準バックアップの前提と「含まれないもの」の再確認

GitLab 標準の `gitlab-backup create` コマンドを利用する場合も、クラウドスナップショットを利用する場合も、以下の **2つの鉄則** はすべての Self-Managed 環境で共通です。

1. **バックアップアーカイブに「含まれないもの」（別途保護が必須）**:
   - **`/etc/gitlab/gitlab-secrets.json`**（DB内の暗号化カラム・2FAシークレット・CI/CD変数・Runnerトークンの復号鍵。**これを失うとDBを復元してもGitLabが起動・復号不能になる最重要ファイル**）
   - **`/etc/gitlab/gitlab.rb`**（構成定義ファイル ※Ansible GET 管理時は `vars.yml` + Vault が正本となる）
   - **`/etc/gitlab/ssl/`・`/etc/gitlab/trusted-certs/`**（独自証明書・社内ルート CA 証明書）
   - **`/etc/ssh/ssh_host_*`**（EC2 再作成時にクライアント側で `REMOTE HOST IDENTIFICATION HAS CHANGED` 警告を出さないための SSH ホスト鍵）
2. **リストア成立の必須前提**:
   - リストア先の GitLab は、バックアップ取得時と **「完全に同一のバージョン（パッチ番号まで一致）かつ同一エディション（CE/EE）」** である必要があります（例：`17.8.2-ee` のバックアップは `17.8.2-ee` にしかリストアできません。古いバージョンのパッケージ `.rpm`/`.deb` も閉域 S3 に必ず保管しておきます）。

### 1.2 大規模 Reference Architecture（3k〜）のコンポーネント別保護方式

リポジトリや S3 オブジェクトが数百 GB 〜 数 TB に達する大規模構成では、`gitlab-backup create` で全データを単一の `.tar` に固めると **数時間以上のバックアップ時間・膨大な一時ディスク消費・リストア時の長時間停止（RTO超過）** が発生します。  
そのため、GitLab 公式の *Backup large reference architectures* 指針および AWS ベストプラクティスに従い、**ストレージ層ごとのネイティブ機能で保護** します。

| 保護対象データ | 保存場所（AWS） | 大規模構成での推奨保護方式 | リストア・整合性のポイント |
| :--- | :--- | :--- | :--- |
| **メイン DB / Praefect DB** | Amazon RDS for PostgreSQL ×2 | **RDS 自動バックアップ（PITR：秒単位のポイントインタイムリカバリ）＋ AWS Backup スナップショット** | RPO（目標復旧時点）を数分以内に短縮可能。メインDBとPraefect DBは同一時刻へ揃えてPITR復元する。 |
| **Git リポジトリ実体** | Gitaly EC2 の EBS `gp3`（×3台） | **AWS Backup（または DLM）による EBS スナップショット定期取得** | 書き込みが少ない深夜帯に取得。復旧時はスナップショットから EBS を復元し、Praefect の `reconcile` / `dataloss` で整合性を揃える。 |
| **LFS / Artifacts / Uploads / Packages** | Amazon S3 用途別バケット | **S3 バージョニング有効化 ＋ S3 Cross-Region / Same-Region Replication（別バケット複製）** | `gitlab-backup` で毎回 S3 からダウンロード＆再アップロードする無駄（`SKIP=lfs,artifacts,uploads,packages,registry`）を省き、S3 自体で版保護する。 |
| **設定・暗号鍵（`gitlab-secrets.json` 等）** | 各 EC2 `/etc/gitlab/` ＋ Ansible Vault | **AWS Secrets Manager または専用暗号化 S3 バケットへ厳重保管** | GET 利用時は Ansible が生成したシークレットと実機 `/etc/gitlab/gitlab-secrets.json` の双方を世代保管する。 |

### 1.3 バックアップの改ざん防止（AWS Backup Vault Lock & S3 Object Lock）

ランサムウェア感染や万一の特権アカウント侵害時でも「バックアップまで暗号化・全削除される」事態を防ぐため、**WORM（Write Once, Read Many：一度書き込んだら削除・上書き不可）保護** を適用します。

![大規模構成のコンポーネント別バックアップと改ざん防止（Vault Lock / S3 Object Lock）](images/phase6-immutable-backup-vault-lock.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**（AWS公式アイコン `mxgraph.aws4` 使用）: [`docs/diagrams/phase6-immutable-backup-vault-lock.drawio`](diagrams/phase6-immutable-backup-vault-lock.drawio)

- **AWS Backup Vault Lock の2つのモード（AWS 公式仕様）**:
  1. **Governance モード（ガバナンスモード）**: 特定の特別な IAM 権限（`backup:DeleteRecoveryPoint` 等の明示許可）を持つ特権管理者以外は保持期間の変更や削除ができないモード。検証期間や柔軟性を残したい場合に適する。
  2. **Compliance モード（コンプライアンスモード）【厳格な改ざん防止推奨】**: 設定した猶予期間（Grace time / Cooling-off period：例 3〜7日）が経過してロックが確定すると、**顧客の AWS ルートユーザーはおろか AWS サポートに依頼しても、指定保持期間が満了するまで絶対にバックアップの削除・保持期間短縮ができなくなる完全不変（Immutable）モード**。
- **本番導入時の注意点**: Compliance モードで誤って「保持期間 10年」などをロック確定させると誰も消せなくなりストレージ課金が止まらなくなるため、**必ず最初は Governance モードまたは十分な Grace Period（例：7日間）を設けて運用検証してからロックを確定** させます。

---

## 2. 監視設計（Prometheus / CloudWatch 使い分け）とログ管理

### 2.1 取得できるメトリクスとヘルスチェックエンドポイント

- **死活監視（Health Check）エンドポイント（全プラン / Self-Managed）**:
  - `/-/readiness`（ALB ターゲットグループのヘルスチェック推奨先：Puma がリクエスト受付可能かを確認。`/-/readiness?all=1` にすると DB・Redis・Gitaly 疎通まで一括検証するが、ALB からは軽量なデフォルト `/-/readiness` を使い、監視システムから `?all=1` を叩くのが定石＝DB瞬断時に全ALBターゲットが一斉切り離しされる連鎖を防ぐため）
  - `/-/liveness`（Rails プロセス自体のハングアップ検知）
  - `/-/health`（基本的な HTTP 200 生存応答）
  - **セキュリティ注意**: 詳細ヘルスチェック（トークンなしアクセス）は許可 IP リスト（`gitlab_rails['monitoring_whitelist'] = ['10.20.0.0/16', '127.0.0.0/8']`）に登録された内部 IP（ALB や監視サーバ）からのみ応答します。
- **Omnibus 同梱 Exporters で取得できる内部メトリクス**:
  - `node_exporter` (9100): OS CPU・メモリ・ディスク I/O・iowait
  - `gitlab-workhorse` (9229): リクエスト処理時間・Git HTTP セッション数
  - `puma` (9228 / Web Exporter): スレッド使用率・リクエストキュー待ち時間
  - `sidekiq` (8082): バックグラウンドジョブのキュー滞留数（Queue Latency）・失敗率
  - `gitaly` (9236) / `praefect` (9652): Git RPC 呼び出しレイテンシ・レプリケーション遅延キュー数

### 2.2 Prometheus + Grafana と Amazon CloudWatch の使い分け

すべてを1つのツールに寄せるのではなく、**「AWS マネージド層と通報基盤＝CloudWatch」「GitLab 内部アプリの深掘り診断＝Prometheus + Grafana」** と役割分担するのが最も運用しやすい設計です。

| 監視対象・観点 | **Amazon CloudWatch**（Metrics / Alarms / Synthetics） | **Prometheus + Grafana**（GET 監視ノードで稼働） |
| :--- | :--- | :--- |
| **主たる役割** | **24/365 死活監視・インフラ閾値アラート発報（SNS → メール/運用窓口連携）** | **GitLab 内部パフォーマンス分析・ボトルネック特定・キャパシティ傾向把握** |
| **監視する対象** | ・ALB `HTTPCode_ELB_5XX_Count` / `HealthyHostCount` / `TargetResponseTime`<br>・RDS `CPUUtilization` / `FreeStorageSpace` / `DatabaseConnections` / Multi-AZ Failover Event<br>・ElastiCache `EngineCPUUtilization` / `DatabaseMemoryUsagePercentage` / `Evictions`<br>・EC2 StatusCheckFailed / EBS ディスク使用率（CloudWatch Agent）<br>・CloudWatch Synthetics Canary による外形監視（ログイン画面表示確認） | ・Puma ワーカー飽和度・リクエストレイテンシ内訳<br>・Sidekiq キュー別滞留時間（メール通知やMRマージ処理の詰まり検知）<br>・Gitaly gRPC メソッド別応答時間・Praefect レプリケーション遅延<br>・GitLab 公式 Grafana ダッシュボード群による可視化 |

### 2.3 ログの種類・ローテーション・外部転送

| ログ種別 | EC2 内の出力パス | 記録内容（構造化 JSON 形式） |
| :--- | :--- | :--- |
| **アプリケーションログ** | `/var/log/gitlab/gitlab-rails/production_json.log` | Web リクエスト処理時間、ステータスコード、コントローラ、ユーザーID、例外スタックトレース |
| **API アクセスログ** | `/var/log/gitlab/gitlab-rails/api_json.log` | REST / GraphQL API の呼び出し元・エンドポイント・応答時間 |
| **認証ログ** | `/var/log/gitlab/gitlab-rails/auth_json.log` | ログイン成功・失敗、LDAP認証結果、トークン認証履歴 |
| **監査イベントログ** | `/var/log/gitlab/gitlab-rails/audit_json.log` | 権限変更、保護設定変更、プロジェクト作成・削除等の全監査イベント |
| **Git / バックグラウンド / Web** | `/var/log/gitlab/gitaly/current`、`sidekiq/current`、`nginx/gitlab_access.log` | Gitaly gRPC 操作ログ、非同期ジョブ実行結果、HTTP アクセスログ |

- **ローテーション（EC2 ディスク枯渇防止）**: Omnibus GitLab 同梱の `logrotate` および `svlogd` により標準で日次ローテーション・gzip 圧縮・30世代保持（`logging['logrotate_rotate'] = 30` 等で調整可）が自動実行されます。
- **外部転送（長期保全・集中検索）**: 各 EC2 に導入した **Amazon CloudWatch Agent** で上記 JSON ログをリアルタイムに **CloudWatch Logs**（ロググループ単位で KMS 暗号化＋保持期間設定）へ転送し、数年単位の監査保管要件があるログは **Amazon Data Firehose → 長期保管用 S3（Glacier Instant Retrieval）** へ自動アーカイブします。

---

## 3. キャパシティ可視化・棚卸 API・定期運用ジョブ

### 3.1 キャパシティ・コスト可視化（Usage Quotas）

どの部門・どのプロジェクトがストレージを大量消費しているかを **Usage Quotas（使用量クォータ：全プラン利用可 / Self-Managed & GitLab.com）** で可視化します。

- **確認できる階層と内訳**:
  - **グループ単位**: グループメニュー ＞ Settings ＞ **Usage Quotas** ＞ **Storage** タブを開くと、配下プロジェクトごとの合計使用量および **Repository（Git本体）／LFS objects（設計書バイナリ等）／Build artifacts（CI成果物）／Packages／Wiki／Containers** の内訳がグラフ・一覧で表示されます（CSV エクスポートや REST/GraphQL API 取得も可能）。
  - **インスタンス全体**: Admin Area ＞ Overview ＞ **Projects** をストレージサイズ順でソートすることで、肥大化している上位プロジェクトを即座に特定できます。
- **AWS コスト管理との連携**: AWS リソース側には共通タグ（`System: GitLab`, `Environment: Prod`）を付与して AWS Cost Explorer でインフラ総額を把握し、部門別の内部賦課（チャージバック／ショーバック）が必要な場合は「ライセンス利用ユーザー数（部門グループ所属数）＋ Usage Quotas のグループ別ストレージ使用量比率」を月次 API バッチで集計して按分します。

### 3.2 ユーザー・プロジェクト定期棚卸用の GitLab REST API

人事異動後の権限消し忘れや休眠アカウント・放置プロジェクトを月次／四半期で棚卸するため、管理者または監査トークン（`read_api`、ユーザー詳細取得時は Admin の `read_api`）で以下の **GitLab REST API（`/api/v4`）** を活用します。

| 棚卸の目的 | 使用する REST API エンドポイント | 主に確認・抽出する JSON フィールド |
| :--- | :--- | :--- |
| **① 全ユーザーの最終利用日・状態一覧**（休眠アカウント・退職者残存チェック） | `GET /api/v4/users?per_page=100` | `username`, `name`, `email`, `state` (`active` / `blocked` / `ldap_blocked` / `deactivated`), **`last_activity_on`**（最終操作日）, **`current_sign_in_at`**（最終ログイン日時）, `is_admin` |
| **② ライセンス消費（課金対象）ユーザーの確定** | `GET /api/v4/users?without_project_bots=true&active=true`（またはグループ `/billable_members`） | Guest（Ultimateでは非課金）や Bot を除いた実シート消費ユーザーの一覧抽出 |
| **③ 部門・案件グループ別の所属メンバーと権限レベル監査** | `GET /api/v4/groups/:id/members/all`（継承メンバー含む） / `GET /api/v4/projects/:id/members/all` | `username`, **`access_level`** (`10`:Guest, `20`:Reporter, `30`:Developer, `40`:Maintainer, `50`:Owner), `expires_at`（権限有効期限） |
| **④ 最終更新から長期間経過した放置プロジェクト抽出** | `GET /api/v4/projects?last_activity_before=2026-06-01T00:00:00Z&archived=false` | `path_with_namespace`, `last_activity_at`, `statistics.storage_size`（アーカイブ候補の洗い出し、※`statistics=true` 付与で容量も同時取得可！） |

```bash
# 棚卸データ抽出の実行例：全ユーザーのログイン・最終活動日一覧を CSV 形式で出力
curl --silent --header "PRIVATE-TOKEN: <ADMIN_READ_API_TOKEN>" \
  "https://gitlab.corp.example.internal/api/v4/users?per_page=100" | \
  jq -r '["id","username","state","is_admin","last_sign_in_at","last_activity_on"], (.[] | [.id, .username, .state, .is_admin, .current_sign_in_at, .last_activity_on]) | @csv'
```

### 3.3 定期実行（スクリプト化）すべき運用ジョブ（Rake タスク・Praefect チェック）

OS の Systemd Timer（または Cron / Ansible 定期ジョブ）として週次・月次の深夜帯に自動実行し、終了コード異常（`!= 0`）時に CloudWatch Logs メトリクスフィルタ経由でアラート発報させる推奨タスク一覧です。

| 実行頻度 | 実行ノード | コマンド | 確認・メンテナンス内容 |
| :--- | :--- | :--- | :--- |
| **週次** | GitLab Rails（代表1台） | `sudo gitlab-rake gitlab:doctor:secrets` | `gitlab-secrets.json` で DB 内の全暗号化データ（CI変数・トークン等）が正常に復号できるかを検証（鍵不整合の早期発見）。 |
| **週次** | Praefect（代表1台） | `sudo /opt/gitlab/embedded/bin/praefect -config /var/opt/gitlab/praefect/config.toml dataloss` | Gitaly Cluster 内の全リポジトリについて、3ノード間でレプリケーション欠損（Outdated なレプリカ）が残っていないかを検査。 |
| **月次** | GitLab Rails（代表1台） | `sudo gitlab-rake gitlab:git:fsck` | 全 Git リポジトリに対するオブジェクト破損・整合性チェック。 |
| **月次** | GitLab Rails（代表1台） | `sudo gitlab-rake gitlab:lfs:check` / `gitlab:uploads:check` / `gitlab:artifacts:check` | PostgreSQL メタデータと S3 上の実オブジェクトとの間に欠損・不整合がないかを検証。 |
| **日次（自動）** | GitLab Sidekiq 内部 Cron | 標準組み込み（休眠ユーザー自動無効化設定時） | Admin Area ＞ Account and limit ＞ *Deactivate dormant users after a period of inactivity*（例：90日）を ON にしておけば、自前スクリプト不要で自動 `Deactivated` 化が毎日実行される。 |

---

## 4. パッチ・アップグレード戦略と SSL/TLS 証明書更新

### 4.1 アップグレードパス（Upgrade Path）の確認手順

GitLab は複数マイナーバージョンを一気に飛び越えてアップデートすると DB マイグレーションエラーが発生するため、公式が定める **Required Upgrade Stops（必須経由バージョン：例 `17.3.x` → `17.5.x` → `17.8.x`）** を順番に踏む必要があります。

1. 計画時に必ず GitLab 公式 **Upgrade Path Tool**（`gitlab-com.gitlab.io/support/toolbox/upgrade-path/`）へ「現在のバージョン」「目標バージョン」「Edition（EE）」「OS」を入力し、経由ステップを確認します。
2. 閉域環境では、経由するすべてのステップの `.rpm`/`.deb` パッケージを事前ダウンロードして S3 バケットへ配置します。

### 4.2 ゼロダウンタイムアップグレードの前提と「計画停止」の要否判断

| 構成パターン / 更新内容 | ゼロダウンタイム（無停止）可否 | 理由と推奨運用方針 |
| :--- | :---: | :--- |
| **シングルノード構成**（検証環境・1k以下） | **不可（数分〜十数分の停止あり）** | 1台しか Puma/Gitaly がないため、パッケージ更新と再起動中に `502` / メンテナンス画面となる。夜間・休日の計画停止で実施。 |
| **3k 以上のマルチノード HA 構成（マイナー／パッチ更新）** | **可能（GET 公式 Playbook 対応）** | 下記の前提を満たせば無停止更新が可能。ただし **業務影響を確実にゼロにするため、実運用では「休日の変更窓口時間（計画メンテナンス枠）を確保した上でゼロダウンタイム手順を実行する」のが最も安全**。 |
| **PostgreSQL メジャー更新 / OS メジャー更新 / 破壊的変更を伴うアップデート** | **計画停止を推奨** | RDS のメジャーバージョンアップグレードや大規模なデータ構造変換時は、書き込み整合性保護のため 30分〜2時間程度の計画停止ウィンドウ（Maintenance Mode 有効化）を設ける。 |

#### ゼロダウンタイムアップグレード成立の3つの技術的前提（GET `zero_downtime_upgrade.yml` が自動化）
1. **1マイナーバージョンずつの更新であること**（複数マイナーの一括ジャンプ時は無停止非対応）。
2. **DB マイグレーションを2段階に分離すること**: 先に旧コードと互換性のある通常マイグレーションだけを **`SKIP_POST_DEPLOYMENT_MIGRATIONS=true`** 付きで実行し、全 Rails/Sidekiq ノードのパッケージを1台ずつローリング更新（ALB から Drain → 更新 → ヘルスチェック復帰）し終えた **最後** に、破壊的な Post-deployment migrations を実行します。
3. **GET を使う場合のコマンド**: `vars.yml` の `gitlab_version` を次のバージョンへ書き換え、通常の `all.yml` ではなく専用の **`ansible-playbook -i environments/prod-3k/inventory playbooks/zero_downtime_upgrade.yml`** を実行するだけで、上記順序（Gitaly → Praefect → Rails 1台目先行マイグレーション → 残りローリング更新 → Post-migration）をすべて自動制御してくれます。

### 4.3 TLS 終端の位置による証明書更新対象の整理

採用したネットワーク構成（[08-architecture-sizing-and-ansible-get.md](08-architecture-sizing-and-ansible-get.md) セクション 5.1）によって、年1回（または数ヶ月ごと）の SSL/TLS 証明書更新作業の対象がまったく異なります。

| TLS 終端パターン | 更新対象コンポーネント | 更新手順とサービス停止有無 |
| :--- | :--- | :--- |
| **① ALB 終端 ＋ AWS ACM 発行証明書**（パブリックDNS検証） | **更新作業不要（AWS完全自動更新）** | 有効期限の60日前に ACM が自動更新し ALB へ無停止反映する。 |
| **② ALB 終端 ＋ 社内プライベート CA 証明書の ACM インポート**（閉域環境で最多） | **AWS ACM（証明書の再インポート）のみ** | 社内 CA から新証明書を発行し、ACM の既存証明書 ARN に対して **「証明書を再インポート（Reimport）」** を実行するだけで、ALB 上で **完全無停止** で新しい証明書へ切り替わる（EC2 側の作業は一切ゼロ）。 |
| **③ EC2 内 NGINX 終端（NLB パススルー構成 または ALB〜NGINX 再暗号化構成）** | **全 GitLab Rails EC2 の `/etc/gitlab/ssl/`** | 新しい `.crt` と `.key` を全 Rails ノードへ Ansible で配布後、各ノードで `sudo gitlab-ctl hup nginx`（Graceful Reload）を実行することで **無停止反映** 可能。 |
| **④ 連携先（AD LDAPS 等）の社内ルート CA 証明書更新** | **全 GitLab EC2 の `/etc/gitlab/trusted-certs/`** | 新ルート／中間 CA 証明書（`.crt`）を `/etc/gitlab/trusted-certs/` へ配置し、`sudo gitlab-ctl reconfigure` を実行して OpenSSL 信頼ストアへリンク反映させる。 |

---

## 5. 利用支援ポータル運営（Wiki・Issue・閉域での Service Desk 判断）

全社数千人のユーザーからの「操作方法がわからない」「新規案件プロジェクトを作ってほしい」「特例承認を申請したい」といった問い合わせを一元処理するポータルを GitLab 自身の上に構築します。

### 5.1 Wiki ＋ Issue テンプレートによる社内利用支援ポータル

全ログインユーザーが閲覧できる（`Internal`、または全社員グループを `Guest`/`Reporter` で招待した `Private`）専用の **`gitlab-support-portal` プロジェクト** を1つ作成します。

- **GitLab Wiki（マニュアル・FAQ 掲載）**:
  - 初回ログイン手順、Git / VS Code 初期設定（閉域プロキシ・証明書設定含む）、ブランチ・MR 標準運用ルール、よくあるエラーと対処法を Markdown で公開します。
- **GitLab Issues ＋ Description Templates（定型申請ワークフロー）**:
  - `.gitlab/issue_templates/` に `01_新規プロジェクト払出申請.md`、`02_グループ権限変更申請.md`、`03_操作質問・トラブル相談.md` を用意します。
  - 利用者がテンプレートを選んで起票すると、Quick Actions（テンプレート末尾の `/label ~"status::受付待ち" ~"種別::払出申請"` や `/assign @infra-admin-group`）により **起票と同時にラベル付与と運用担当アサインが自動完了** し、メールや Excel 申請書をやり取りする手間がなくなります。

### 5.2 Service Desk（メール窓口機能）の前提と閉域環境での採否判断

- **Service Desk とは（`Free` 以上 / Self-Managed & GitLab.com）**: 利用者が特定のメールアドレス宛てにメールを送るだけで自動的に GitLab Issue が起票され、運用担当が Issue にコメントすると質問者へメール返信されるヘルプデスク機能です。
- **成立の必須前提（閉域環境でのハードル）**:
  1. GitLab から **IMAP（TCP 993）または Microsoft Graph API で常時ポーリング接続できる「受信専用メールボックス」** が必要です。
  2. さらに標準では **`support+project-slug@corp.example.internal` のような「サブアドレス拡張（`+` 記法）」を同一メールボックスへ配送できるメールサーバ仕様**（または Catch-all ドメイン）が求められます。
- **閉域 AWS 環境での設計判断**:
  - 送信メール（Amazon SES / 社内 SMTP リレー）は簡単に用意できますが、**社内メール基盤（Exchange 等）側でサブアドレス有効化や AWS VPC からの IMAP 接続許可を得るには高いセキュリティ調整コストがかかるケースが大半** です。
  - そもそも GitLab 利用者は全員ブラウザから GitLab にアクセスできるため、**閉域環境では無理に Service Desk（受信メール連携）を構築せず、「上記 5.1 の利用支援プロジェクトの Issue テンプレート画面（Web フォーム）からの起票」に一本化する** のが、インフラ構成もシンプルで最も推奨される方式です。

---

## 6. セキュリティ強化（Hardening）と既存環境からの移行（Migration）

### 6.1 方式・構成設計で織り込むべきセキュリティ強化（Hardening）項目

GitLab 公式の *Security hardening recommendations* のうち、後から変更すると利用者影響が大きいため **初期の方式設計・基本設計時点で必ず決定しておくべき7項目** です。

| # | 強化項目 | 設定箇所 | 推奨設定値と防御効果 |
| :-: | :--- | :--- | :--- |
| 1 | **Admin Mode の有効化** | Admin Area ＞ Settings ＞ General ＞ **Sign-in restrictions** ＞ *Admin Mode* | **有効（ON）**。管理者アカウントであっても通常時は一般権限で動作し、Admin Area に入る際だけ再認証（パスワード＋2FA）を要求することで、セッション乗っ取りや誤操作を防止。 |
| 2 | **アクセストークン最大有効期限の強制** | Admin Area ＞ Settings ＞ **Access tokens**（`Premium` 以上で上限強制・自動失効制御が充実） | PAT / Project / Group Access Token の最大有効期限を **365日以内（推奨 90〜180日）** に強制し、「無期限トークン」の作成をシステムレベルで禁止。 |
| 3 | **Webhook / インポートによる内部通信（SSRF）の遮断** | Admin Area ＞ Settings ＞ Network ＞ **Outbound requests** | *Allow requests to the local network from webhooks and integrations* を **OFF（既定のまま維持）**。悪意ある Webhook 設定経由で **AWS IMDS（`169.254.169.254`）や VPC 内 RDS/管理サーバを探索される SSRF 攻撃を完全遮断**（社内連携システムのみ個別ホワイトリスト登録）。 |
| 4 | **EC2 IMDSv2 の強制と Hop Limit 制限** | AWS EC2 メタデータオプション | **`HttpTokens = required`（IMDSv2 必須）** かつ **`HttpPutResponseHopLimit = 1`** を全 EC2 で徹底。 |
| 5 | **レートリミット（Rate Limits）の有効化** | Admin Area ＞ Settings ＞ Network ＞ **User and IP rate limits** | 認証試行、API リクエスト、Git HTTP 操作の秒間・分間上限を設定し、暴走スクリプトやブルートフォースによるシステム全体ダウン（DoS）を防止。 |
| 6 | **公開サインアップ無効化とメール確認・ドメイン制限** | Admin Area ＞ Settings ＞ General ＞ **Sign-up restrictions** | **Sign-up enabled を OFF**（AD/LDAP 連携による自動生成または管理者作成のみ許可）。 |
| 7 | **脆弱な SSH 鍵種別・サイズ制限** | Admin Area ＞ Settings ＞ General ＞ **Visibility and access controls** | DSA 鍵や短い RSA 鍵（2048bit未満）の登録を **禁止（Forbidden）** し、`ED25519` または `RSA 3072/4096bit` 以上を必須化。 |

### 6.2 既存システムからの移行（Migration）方式の選定

既存の別 GitLab インスタンス、GitHub Enterprise、Subversion、またはファイルサーバから AWS 上の新 GitLab へ資産を移行する際の代表的な4手法です。

| 移行手法 | 移行元 | 移行される範囲 | 特徴・推奨ユースケース |
| :--- | :--- | :--- | :--- |
| **① Direct Transfer（直接転送 / Group Migration）** | 別 GitLab（14.x以降推奨） | グループ階層、プロジェクト、Gitリポジトリ、**Issue、MR、コメント、ラベル、マイルストーン、Wiki、Releases** | **GitLab → GitLab 移行の第一選択（標準機能）**。移行元URLとトークンを指定するだけでネットワーク経由でグループ丸ごと一括転送でき、手動ファイル受け渡しが不要（※双方間のHTTPS疎通が必要）。 |
| **② Project File Export / Import** | 別 GitLab（ネットワーク非接続の隔離環境） | プロジェクト単体の Git、Issue、MR、Wiki 等（`.tar.gz` ファイル） | 移行元と新環境の間で直接 HTTPS 通信ができない閉域環境向け。小〜中規模（数十プロジェクト程度）の段階移行に適する。 |
| **③ Repository Mirroring（リポジトリミラーリング）** | 任意の Git サーバ（GitHub / Bitbucket / 旧Git等） | **Git リポジトリ（コミット履歴・ブランチ・タグ）のみ**（※Issue/MRは対象外） | **`Premium` 以上で Pull ミラーリング（新GitLab側から旧Gitを定期自動同期）** が利用可（Pushミラーは `Free`+）。切り替え日（カットオーバー）まで旧環境と新環境を自動同期し続け、ダウンタイムを最小化したい場合に最適。 |
| **④ Congregate（GitLab 公式移行自動化ツール）** | 大規模 GitLab / GitHub Enterprise / Bitbucket Server 等 | ユーザー紐付けマッピング、グループ、大量プロジェクト、権限、変数等のバッチ移行 | 数百〜数千リポジトリ規模の大規模マイグレーションで GitLab Professional Services も使用する OSS Python ツール。ステージング環境でのリハーサル実行や失敗プロジェクトの再試行制御に強みがある。 |

---

## 7. 本番稼働・移行前 最終チェックリスト

本番環境（AWS 3k RA / 閉域エンタープライズ構成）のカットオーバー直前に、構築・方式・運用保守の全観点が揃っているかを確認する最終ゲートです。

### インフラ・高可用性（構成設計：[08](08-architecture-sizing-and-ansible-get.md)）
- [ ] 全データ層（メイン RDS、Praefect RDS、ElastiCache 非Cluster、Gitaly Cluster ×3）が **Multi-AZ 冗長構成** になっていること
- [ ] Gitaly データ領域が EFS/NFS ではなく **暗号化 EBS `gp3`（複製係数 3 ＝ 3倍容量見込み）** で構成されていること
- [ ] Amazon RDS が Aurora ではなく **標準 Amazon RDS for PostgreSQL** であること
- [ ] Ansible + GET の `vars.yml` およびインベントリがバージョン管理され、機密値が **Ansible Vault** で暗号化されていること
- [ ] 閉域環境向けのオフライン資材（対象バージョンの `.rpm`/`.deb`・旧バージョン復元用含む）が社内 S3 / リポジトリに保全されていること

### セキュリティ・ガバナンス（方式設計：[07](07-system-method-and-governance.md)）
- [ ] 公開サインアップ（Sign-up）が無効化され、可視性レベルが **`Private` 強制** になっていること
- [ ] AD / LDAPS 認証（`user_filter` による SG 限定・`ldap_block` 同期）および **Admin Mode** が有効であること
- [ ] 保護ブランチ（直接 Push / Force Push 禁止）、Push Rules、MR 必須承認（自己承認禁止・再 Push 承認リセット）、保護タグが全社テンプレート／上位グループで適用されていること
- [ ] Outbound Requests のローカルネットワーク宛て SSRF ブロック、EC2 IMDSv2 強制、アクセストークン最大有効期限強制が有効であること
- [ ] 外部連携用トークンに個人 PAT ではなく **最小権限（`Reporter` / `read_api`, `read_repository`）の Project / Group Access Token** が使われていること

### 運用保守・BCP（運用保守設計：[09](09-enterprise-operations-and-migration.md)）
- [ ] **`gitlab-secrets.json`** と設定ファイルが本体ストレージとは独立して暗号化・世代保管されていること
- [ ] RDS・Gitaly EBS の AWS Backup 計画と **Vault Lock（WORM 改ざん防止）**、および S3 バージョニング／Object Lock が有効であること
- [ ] ステージング環境で **バックアップからの実リストア訓練** を最低1回完了し、RPO / RTO を実測済みであること
- [ ] CloudWatch Alarms（死活・リソース・Multi-AZ イベント）と Prometheus / Grafana、および `audit_json.log` の外部ログ転送が稼働していること
- [ ] 棚卸用 REST API バッチ、定期 Rake タスク、四半期ごとの Upgrade Path 更新計画、および証明書更新手順が運用手順書化されていること
