# 06. GitLab Runner 分離構築 & CI/CD 実践ガイド（AWS 連携・閉域構成対応）

本ドキュメントでは、GitLab の中核機能である **GitLab CI/CD** の仕組みと `.gitlab-ci.yml` の実践的な書き方、および AWS 上で **GitLab Runner を本体 EC2 から安全に分離構築・運用するための設計と手順** を解説します。  
学習環境（単一 EC2＋Docker Executor）だけでなく、本番大規模構成（オートスケール・AWS OIDC・閉域環境でのイメージ取得）との差分まで整理しています。

---

## 1. GitLab CI/CD の全体像と Runner 分離アーキテクチャ

![GitLab CI/CD パイプライン実行フローと AWS 上の GitLab Runner 分離アーキテクチャ](images/gitlab-runner-cicd-architecture.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**（AWS公式アイコン `mxgraph.aws4` 使用）: [`docs/diagrams/gitlab-runner-cicd-architecture.drawio`](diagrams/gitlab-runner-cicd-architecture.drawio)

### なぜ GitLab 本体 EC2 と GitLab Runner を分離するのか？（選定理由）
1. **セキュリティ境界の隔離（最重要）**: CI/CD ジョブは開発者が書いた任意のスクリプトや外部パッケージ（`npm install`, `pip`, `docker build` 等）を実行します。GitLab 本体と同居させると、悪意ある依存ライブラリ等から `/etc/gitlab/gitlab-secrets.json` やリポジトリ本体へ侵害されるリスクが生じます。
2. **リソース干渉の防止**: ビルドやテストは CPU・メモリ・ディスク I/O を瞬間的に 100% 消費するため、同居させると GitLab Web UI や Git 操作（Puma / Gitaly）が道連れで応答不能になります。
3. **インバウンド完全閉鎖のネットワーク設計**: GitLab Runner は **Runner 側から GitLab（ALB: HTTPS 443）へアウトバウンドでポーリング通信** を行う仕組みです。そのため Runner 側 EC2 の Security Group は **インバウンドルールを一切開けず（完全閉鎖）** に運用できます（本リポジトリの `terraform/modules/security/main.tf` で `gitlab_runner` SG として事前定義済み）。

### CI/CD 機能のプラン差と提供形態

| 機能カテゴリ | `Free`（学習環境 CE 含む） | `Premium` | `Ultimate` | 提供形態の補足 |
| :--- | :---: | :---: | :---: | :--- |
| **基本 CI/CD**（`.gitlab-ci.yml`、Docker/K8s/Autoscaler Runner、Artifacts/Cache、Schedule、OIDC） | ○ | ○ | ○ | Self-Managed は自社 Runner で実行時間無制限（AWS EC2課金のみ）。GitLab.com は月間 Compute Minutes 枠あり。 |
| **Pipeline Secret Detection / 基本 SAST** | ○ *(CLI/Artifacts確認)* | ○ | ○ *(MR結果統合・管理画面)* | 閉域 Self-Managed ではスキャナ用コンテナイメージの社内ミラーが必須。 |
| **Merge Trains（連続マージ検証）/ Protected Environments / Multi-project 依存可視化** | ― | ○ | ○ | 大規模チームで `main` のビルド破壊を防止したい場合に有効。 |
| **Pipeline Execution Policies（全社強制セキュリティ検査）/ 脆弱性管理ダッシュボード** | ― | ― | ○ | 各案件の `.gitlab-ci.yml` を改変されても全社セキュリティ検査を強制挿入できる。 |

---

## 2. `.gitlab-ci.yml` の基本構造と主要概念

リポジトリのルートディレクトリに **`.gitlab-ci.yml`** を配置して Push すると、GitLab が自動的に **Pipeline（パイプライン）** を起動します。

### 2.1 Pipeline・Stage・Job の階層構造
- **Pipeline**: 1回の Push や MR 更新、定期スケジュールで起動する自動化処理全体。
- **Stage**: 実行順序のグループ（例：`lint` → `test` → `security` → `build` → `deploy`）。前の Stage の全 Job が成功すると次の Stage へ進む（`needs:` を使うと DAG として Stage を待たず先行実行も可能）。
- **Job**: Runner 上の使い捨てコンテナ内で実際にコマンド（`script:`）を実行する最小単位。同じ Stage 内の複数 Job は並列実行される。

### 2.2 Artifacts と Cache の決定的な違い（AWS S3 連携）

| 項目 | **Artifacts（成果物）** | **Cache（キャッシュ）** |
| :--- | :--- | :--- |
| **用途** | 後続 Stage へのビルド結果引き渡し、テストレポート（JUnit XML）の MR 表示、リリース成果物のダウンロード | `node_modules/`、`.pip-cache/`、`.m2/` などの外部依存ライブラリを再利用して **ビルド時間を短縮** |
| **保存先（AWS）** | **GitLab 経由で Amazon S3（`artifacts` バケット）へ保管** | Runner ローカルディスク、または **Runner から直接 S3 キャッシュバケットへ保存**（複数 Runner 間で共有可能） |
| **欠損時の前提** | 必須データ（取得失敗はジョブ失敗） | あくまで高速化用（消えても再ダウンロードで復旧できる前提） |
| **コスト管理** | 必ず **`expire_in: 7 days`** 等の有効期限を指定し、S3 肥大化を防ぐ | キー（例：`$CI_COMMIT_REF_SLUG`）を適切に設計し肥大化を防ぐ |

### 2.3 CI/CD 変数（Variables）のセキュア管理
Settings ＞ CI/CD ＞ **Variables**（またはグループ単位で一括定義）に環境設定や認証情報を登録します。
- **Masked（マスク）**: ジョブログ画面に値が出力されても `[MASKED]` に伏せ字化する（API トークン等は必須）。
- **Protected（保護）**: **`main` や保護タグ等の保護ブランチで走るパイプラインだけに値を渡す**。これにより一般開発者が作業ブランチの `.gitlab-ci.yml` を書き換えて `echo $PROD_SECRET` で本番シークレットを抜き取る攻撃を完全に防止できます。
- **File 型**: 証明書や設定ファイル等は環境変数文字列ではなく一時ファイルパスとして渡す `File` 型を使用します。

---

## 3. AWS 上での GitLab Runner 分離構築ハンズオン（Docker Executor）

学習環境（[04-aws-lab-deploy.md](04-aws-lab-deploy.md)）で構築した VPC の **Private App Subnet** に別 EC2（例：`t3.medium`、Amazon Linux 2023 または Ubuntu 24.04）を立ち上げ、既存の `gitlab-runner-sg`（インバウンド完全閉鎖）と `gitlab-runner-role`（SSM 接続用）をアタッチして導入する標準手順です。

### Step 1: Runner 用 EC2 への Docker & GitLab Runner 導入（SSM 接続後）

```bash
# Ubuntu 24.04 の場合の例（Amazon Linux 2023 の場合は dnf を使用）
# 1. Docker エンジンのインストールと起動
sudo apt-get update
sudo apt-get install -y docker.io curl
sudo systemctl enable --now docker

# 2. GitLab Runner 公式リポジトリ追加とインストール
curl -L "https://packages.gitlab.com/install/repositories/runner/gitlab-runner/script.deb.sh" | sudo bash
sudo apt-get install -y gitlab-runner

# 3. 稼働確認
sudo gitlab-runner --version
```

### Step 2: 新方式の認証トークン（`glrt-...`）発行と Runner 登録

> [!IMPORTANT]
> **旧 Registration Token（登録トークン）は廃止されました**
> GitLab 16 以降、セキュリティ強化のため従来の共有登録トークン方式は非推奨・廃止となり、**GitLab UI 側で事前に Runner リソースを作成して個別の「認証トークン（`glrt-...`）」を発行する新方式** へ移行しています。

1. GitLab の Web UI で対象スコープの Runner 作成画面を開きます：
   - **全社共通（Instance Runner）**: Admin Area ＞ CI/CD ＞ **Runners** ＞ **New instance runner**
   - **部門単位（Group Runner）**: 対象グループ ＞ Build ＞ **Runners** ＞ **New group runner**
   - **案件専用（Project Runner）**: 対象プロジェクト ＞ Settings ＞ CI/CD ＞ **Runners** ＞ **New project runner**
2. **Tags**（例：`aws-docker`, `linux`）を設定して作成すると、認証トークン（`glrt-xxxxxxxx...`）が表示されます。
3. Runner EC2 上で登録コマンドを実行します（対話なしワンライナー例）：

```bash
sudo gitlab-runner register \
  --non-interactive \
  --url "https://gitlab.example.com/" \
  --token "<発行した_glrt_認証トークン>" \
  --executor "docker" \
  --docker-image "alpine:3.20"
```

### Step 3: `/etc/gitlab-runner/config.toml` のセキュリティ・並列度チューニング

```toml
# /etc/gitlab-runner/config.toml
concurrent = 4 # このEC2で同時に実行するジョブ上限（vCPU・メモリに合わせて調整）
check_interval = 0

[[runners]]
  name = "aws-lab-docker-runner"
  url = "https://gitlab.example.com/"
  token = "<glrt-...>"
  executor = "docker"
  [runners.docker]
    image = "alpine:3.20"
    privileged = false          # ★原則 false（コンテナ脱出リスクを防ぐ）
    disable_entrypoint_overwrite = false
    oom_kill_disable = false
    disable_cache = false
    volumes = ["/cache"]
    shm_size = 0
  # 複数Runner間でCacheを共有したい場合は S3 キャッシュ（IAM Role認証）を有効化
  [runners.cache]
    Type = "s3"
    Shared = true
    [runners.cache.s3]
      ServerAddress = "s3.amazonaws.com"
      BucketName = "<your-gitlab-runner-cache-bucket>"
      BucketLocation = "ap-northeast-1"
      AuthenticationType = "iam" # 静的キー不要でEC2 IAM Roleを利用
```

> [!TIP]
> **学習環境の ALB 許可 IP に関する注意点**
> Private Subnet 上の Runner が公開 ALB（`https://gitlab.<ドメイン>`）へポーリングする際、通信元 IP は **NAT Gateway の EIP** になります。本リポジトリの `terraform/modules/security/` はあらかじめ NAT Gateway の EIP を ALB SG へ自動許可しているため、追加の穴開けなしでそのまま疎通します。

---

## 4. 実践 `.gitlab-ci.yml` テンプレート（MR 品質ゲート）

MR 作成・更新時に自動で「Lint → テスト → 機密情報検査」を実行し、`main` へのマージ時のみ成果物をビルドする実務向けの基本構成です。

```yaml
# .gitlab-ci.yml
stages:
  - lint
  - test
  - security
  - build

# 全ジョブ共通設定（shallow clone で Gitaly 負荷を軽減）
variables:
  GIT_DEPTH: "1"

# MR パイプラインと main ブランチのみ実行し、二重実行（Branch + MR）を防ぐ標準ワークフロー
workflow:
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH

# 1. Markdown / 静的構文チェック（例）
markdown_lint:
  stage: lint
  tags:
    - aws-docker
  image: node:20-alpine
  script:
    - echo "Markdown / 規約チェックを実行"
    - test -f README.md

# 2. 単体テスト + MR 画面への JUnit テスト結果レポート表示
unit_test:
  stage: test
  tags:
    - aws-docker
  image: python:3.12-slim
  script:
    - python3 -m unittest discover -s tests || echo "サンプルテスト確認"
  artifacts:
    when: always
    expire_in: 7 days
    reports:
      junit: report.xml

# 3. シフトレフト：認証情報の混入検知（Free プラン以上で利用可能）
include:
  - template: Security/Secret-Detection.gitlab-ci.yml

secret_detection:
  stage: security
  tags:
    - aws-docker

# 4. main マージ時のみビルドを実行し、成果物を S3 (Artifacts) へ保存
package_build:
  stage: build
  tags:
    - aws-docker
  image: alpine:3.20
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - mkdir -p dist
    - echo "Built at $(date -u) from ${CI_COMMIT_SHORT_SHA}" > dist/build-info.txt
  artifacts:
    paths:
      - dist/
    expire_in: 30 days
```

- **MR 品質ゲートとの連動**: プロジェクトの Settings ＞ Merge requests ＞ **Merge checks** で **「Pipelines must succeed（パイプライン成功をマージ必須条件にする）」** を ON にすることで、テスト失敗や機密情報検知が出た MR のマージをシステム側で確実にブロックできます。

---

## 5. AWS 認証連携（OIDC vs 閉域環境）と本番スケーリング設計

### 5.1 CI/CD から AWS へ安全にアクセスする方式（長期アクセスキーの排除）

CI/CD 変数に IAM ユーザーの静的キー（`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`）を登録するのは漏洩時の被害が大きいため、本番設計では以下の方式を選定します。

| 環境パターン | 推奨する AWS 認証方式 | 仕組みとメリット・注意点 |
| :--- | :--- | :--- |
| **公開 Self-Managed / 学習環境 / GitLab.com** | **GitLab OIDC × AWS IAM Role（`AssumeRoleWithWebIdentity`）**【最推奨】 | ジョブ実行時に GitLab が発行する短命 JWT（`id_tokens`）で AWS STS から一時認証情報を取得。**IAM 信頼ポリシーの `sub` 条件で「特定プロジェクトの `main` ブランチのみ許可」** といった超厳格な制御が可能。 |
| **完全閉域の Self-Managed 環境（インターネットから到達不可）** | **環境別・用途別 Runner EC2 ＋ IAM Instance Profile（または別アカウント Role へ `sts:AssumeRole`）** | **【重要な落とし穴】** AWS STS の OIDC 検証は、AWS 側がインターネット経由で `https://<gitlab>/.well-known/openid-configuration`（JWKS）を取得する仕様のため、**完全閉域 GitLab ではそのまま OIDC が動作しません**。閉域では「本番デプロイ専用 Runner（Protected ブランチ限定タグ＋専用 IAM Role）」を分離する構成が現実的です。 |

#### 参考：GitLab OIDC を使う `.gitlab-ci.yml` の記述例（AWS 公式推奨パターン）
```yaml
deploy_to_aws:
  stage: deploy
  image:
    name: amazon/aws-cli:2.22.0
    entrypoint: [""]
  id_tokens:
    GITLAB_OIDC_TOKEN:
      aud: https://sts.amazonaws.com
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    # 必要なジョブの中だけで一時認証ファイルを作成（全ジョブ共通の before_script には書かないのが最小権限の鉄則）
    - mkdir -p ~/.aws
    - echo "${GITLAB_OIDC_TOKEN}" > /tmp/web_identity_token
    - |
      cat <<EOF > ~/.aws/config
      [profile oidc]
      role_arn = ${AWS_DEPLOY_ROLE_ARN}
      web_identity_token_file = /tmp/web_identity_token
      EOF
    - AWS_PROFILE=oidc aws sts get-caller-identity
```

### 5.2 本番大規模構成での Runner スケーリング方式比較

| Runner 実行方式 | 規模・適性 | 特徴・トレードオフ |
| :--- | :--- | :--- |
| **① 固定 EC2 ＋ Docker Executor** | 学習環境〜小規模（数チーム） | 構築が最も簡単（本ドキュメント第3章）。ただしジョブが無い夜間も課金が続き、同時ビルド急増時に待ち行列が発生する。 |
| **② Docker Autoscaler Executor（Fleeting ＋ AWS ASG ＋ Spot）**【AWS 本番推奨】 | 中〜大規模（数十〜数千人） | 旧 `docker+machine` の後継となる GitLab 公式推奨方式。軽量な Manager EC2 1台がジョブ負荷に応じて **AWS Auto Scaling Group（Spot Instance 活用可）で Worker EC2 を自動起動・終了** するため、コスト効率とスケーラビリティが極めて高い。 |
| **③ Kubernetes Executor（Amazon EKS）** | コンテナ基盤導入済み組織 | ジョブごとに EKS Pod を動的に生成・破棄。Karpenter との組み合わせで高速起動できる一方、EKS クラスタ自体の運用・アップデート負荷が発生する。 |

### 5.3 閉域 AWS 環境で CI/CD を動かす際の必須対策（イメージ＆コンテナビルド）

1. **ベースイメージとスキャナイメージの社内ミラーリング**:
   - 閉域網の Runner は Docker Hub（`docker.io`）や `registry.gitlab.com` へ直接 Pull できません。
   - **Amazon ECR（プライベートリポジトリ ＋ VPC Interface Endpoint `ecr.api` / `ecr.dkr` ＋ S3 Gateway Endpoint）** または **GitLab Container Registry** へ、事前に検証済みのベースイメージ（`python`, `node`, `alpine`, Secret Detection スキャナ等）を配置し、`.gitlab-ci.yml` や変数（`SECURE_ANALYZERS_PREFIX`）で社内レジストリ URL を指すように統一します。
2. **特権モード（`privileged = true`）なしのコンテナイメージビルド**:
   - Docker-in-Docker（`dind`）は `privileged = true` が必要でセキュリティリスクが高いため、閉域・エンタープライズ環境でコンテナビルドを行う場合は **rootless で動作する `Buildah` や `Kaniko`（または専用ビルド用隔離 Runner）** の採用を検討します。

---

## 6. AWS ネイティブ CI/CD との比較と選定方法

AWS 上で Self-Managed GitLab を運用する場合、「CI/CD も GitLab Runner で完結させるか」「AWS ネイティブの CI/CD サービス（CodePipeline 系）を使うか」はアーキテクチャ設計で必ず議論になる重要論点です。

### 6.1 AWS ネイティブ CI/CD サービス群と Self-Managed GitLab 連携の仕組み

| AWS サービス | 役割 | Self-Managed GitLab との連携・注意点（AWS 公式仕様） |
| :--- | :--- | :--- |
| **AWS CodeConnections**（旧 CodeStar Connections） | 外部 Git リポジトリと AWS サービスを接続する認証・通信ブリッジ | **GitLab Self-Managed に対応**。**Host リソースに VPC 設定を行うことで、プライベート VPC 内の GitLab とも接続可能**。<br>※**リージョン制約に注意**: 東京リージョン（`ap-northeast-1`）では利用可能だが、**大阪リージョン（`ap-northeast-3`）では GitLab Self-Managed 接続が非対応**。 |
| **AWS CodePipeline（V2）** | パイプライン全体のオーケストレーション（ソース取得 → ビルド → 手動承認 → マルチアカウントデプロイ） | CodeConnections 経由で Self-Managed GitLab のブランチ／タグ更新をトリガーに起動可能。クロスアカウントでの本番デプロイ統制に非常に強い。 |
| **AWS CodeBuild** | フルマネージドのビルド・テスト実行環境（`buildspec.yml`） | 通常のビルドエンジンとしての利用に加え、**CodeBuild-hosted GitLab Runner** 機能を使えば自前 EC2 管理なしで GitLab の CI ジョブを CodeBuild 上でサーバーレス実行する構成も選択可能（IAM・VPC・CloudTrail 連携）。 |
| **AWS CodeDeploy** | EC2 / ECS / Lambda 向けの安全なデプロイ実行（`appspec.yml`） | **Blue/Green デプロイ・Canary（段階切替）・異常検知時の自動ロールバック** を標準提供。 |

### 6.2 GitLab CI/CD vs AWS ネイティブ CI/CD 比較表

| 比較観点 | **GitLab CI/CD（GitLab Runner on AWS）** | **AWS ネイティブ CI/CD（CodePipeline / CodeBuild / CodeDeploy）** |
| :--- | :--- | :--- |
| **開発者体験・MR 統合** | **◎ 非常に高い**。MR 画面上で Lint・JUnit テスト・SAST・Secret Detection・承認ゲートがワンストップ完結する。 | △ ビルド詳細やエラーログ確認のために AWS コンソールへ画面遷移が必要（MR 画面への細かなセキュリティ結果統合は弱い）。 |
| **インフラ・Runner 管理負荷** | △ 自前 Runner EC2（または Fleeting ASG / EKS）の OS パッチ・Docker 管理が必要（※CodeBuild-hosted Runner 利用時は軽減）。 | **◎ フルマネージド**。サーバー管理・OS パッチが不要。 |
| **AWS 権限・マルチアカウント展開** | ○ 公開環境は OIDC、完全閉域環境は用途別 Runner＋IAM Role 分離で対応。 | **◎ ネイティブ統合**。IAM Role・KMS・CloudTrail・クロスアカウントデプロイと最も親和性が高い。 |
| **安全なリリース制御（Blue/Green等）** | △ AWS CLI / Terraform / Helm 等をジョブ内スクリプトで記述して制御する。 | **◎ CodeDeploy 標準機能** で Blue/Green・Canary・CloudWatch Alarm 連動の自動ロールバックが容易。 |
| **閉域網・マルチクラウド・オンプレ適性** | **◎ 非常に高い**。Runner は閉域 AWS・大阪リージョン・オンプレミス・他クラウド問わずどこでも稼働可能。 | △ AWS 専有サービス。また CodeConnections のリージョン制約や VPC 接続要件を事前検証する必要がある。 |
| **コスト構造** | 実行頻度が高い場合は **EC2 Spot Instance（Fleeting ASG）** で非常に安く抑えられる。低頻度だと常時起動 EC2 が割高。 | **完全従量課金**（CodeBuild 分単位＋CodePipeline 課金）。実行頻度が少ないプロジェクトはほぼ無料だが、大量ビルド時は割高になりやすい。 |

### 6.3 実務における選定方法（3つのアーキテクチャパターン）

案件の特性に応じて、以下の **3パターン** から最適な方式を選定します。

#### パターン①：GitLab CI/CD 完結型（One DevSecOps Platform）
- **構成**: ソース管理〜ビルド・検査〜デプロイまでをすべて `.gitlab-ci.yml` ＋ GitLab Runner（Docker / Fleeting ASG）で統一。
- **向いている案件**:
  - **MR 画面でのテスト・セキュリティ検査（シフトレフト）と品質ゲート統合を最優先** したい
  - 完全閉域網、大阪リージョン利用、オンプレミス／マルチクラウド（AWS 以外）へのデプロイ要件がある
  - 開発者が AWS コンソールへログインせず、GitLab だけで開発サイクルを完結させたい

#### パターン②：GitLab（ソース管理）＋ AWS CI/CD 委譲型
- **構成**: GitLab はリポジトリ・MR 承認（SSOT）に専念し、CodeConnections 経由で CodePipeline / CodeBuild / CodeDeploy を起動。
- **向いている案件**:
  - **Runner EC2 の構築・パッチ適用・監視といったインフラ運用負荷を極力増やしたくない**
  - デプロイ先が 100% AWS（ECS / Lambda / EC2）で、既存の AWS 運用標準（CodePipeline / CodeDeploy）が社内に確立されている
  - CI/CD の実行頻度が低く、サーバーレス従量課金の方がコストメリットが大きい

#### パターン③：ハイブリッド型（CI＝GitLab CI/CD、CD＝AWS CodePipeline / CodeDeploy）【エンタープライズ推奨】
- **構成**:
  - **CI（継続的インテグレーション）は GitLab CI/CD**: MR 時の Lint・単体テスト・Secret Detection・コンテナビルドを実行し、合格品だけを **Amazon ECR** または **Amazon S3** へ出力。
  - **CD（継続的デプロイ）は AWS CodePipeline + CodeDeploy**（または EKS なら Argo CD）: ECR / S3 へのイメージ・成果物登録をトリガーに、本番 AWS アカウントへ Blue/Green デプロイを実行。
- **選定理由（最強のトレードオフ解消）**:
  - **「MR 上での優れた開発者体験・品質ゲート（GitLab の強み）」** と **「本番 AWS アカウントへの厳格な IAM 権限分離・自動ロールバック（AWS の強み）」** を両立できます。
  - CI 用 Runner に本番 AWS 環境の変更権限（Administrator 等）を一切持たせず、ECR Push 権限だけに絞れるため、**セキュリティ統制面でもエンタープライズ案件で最も推奨される構成** です。

### 6.4 選定判断チェックリスト（5つの質問）

設計初期に以下の5問を確認するだけで、採用すべき CI/CD 方式を論理的に決定できます。

1. **MR 画面での自動テスト結果表示・Secret Detection・マージ前品質ゲート（Pipelines must succeed）が必要か？**
   → YES なら **パターン①（GitLab完結）** または **パターン③（ハイブリッド）** を選定。
2. **デプロイ先にオンプレミス・他クラウド・大阪リージョンが含まれる、または完全閉域で CodeConnections が使えないか？**
   → YES なら **パターン①（GitLab Runner）** を選定。
3. **CI 実行基盤（Runner EC2 / ASG）の運用保守人員を確保できるか？**
   → NO なら **パターン②（AWS CI/CD）** または **CodeBuild-hosted GitLab Runner** を選定。
4. **本番 AWS アカウント（ECS / Lambda / EC2）への Blue/Green 展開・自動ロールバック・CI/CD 間の厳格な IAM 権限分離が求められるか？**
   → YES なら **パターン③（ハイブリッド：CI=GitLab / CD=CodePipeline+CodeDeploy）** または **パターン②** を選定。
5. **日次のビルド・テスト実行回数が多いか（コスト最適化）？**
   → 多いなら **GitLab Runner（Fleeting + AWS Spot）** が安価、少ないなら **CodeBuild 従量課金** が安価。

---

▶ 次のステップ（Part 3 本番設計へ）: [07-system-method-and-governance.md](07-system-method-and-governance.md)（エンタープライズ方式設計・ガバナンス実装ガイド）へ進む
