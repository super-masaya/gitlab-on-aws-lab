# 08. 大規模システム構成設計 & Ansible 版 GET 構築実践ガイド（AWS 3k RA 準拠）

本ドキュメントでは、AWS 上に高可用性（HA）を備えた本番用 **Self-Managed GitLab** を構築するための **「システム構成設計」** と、顧客環境の制約により **Terraform が利用できない環境において Ansible + GET（GitLab Environment Toolkit）で構築する具体的手順** を解説します。

---

## 1. サイジング手法と Reference Architecture の選定

### 1.1 RPS（Requests Per Second）からの構成選定方法

GitLab 公式の **Reference Architectures（リファレンスアーキテクチャ：RA）** は、単なる登録ユーザー数ではなく **ピーク時の秒間リクエスト数（RPS）** を基準に定義されています（全プラン共通 / Self-Managed）。

| 規模区分 | 想定ユーザー数上限 | 想定ピーク負荷（RPS内訳） | アーキテクチャ特徴 |
| :--- | :--- | :--- | :--- |
| **Up to 20 RPS** | 〜1,000人 | API: 20 / Web: 2 / Git Pull: 2 / Git Push: 1 | **シングルノード**（非HA）。小規模環境や検証環境向け（本リポジトリ [04-aws-lab-deploy.md](04-aws-lab-deploy.md) の構成に近い）。 |
| **Up to 40 RPS** | 〜2,000人 | API: 40 / Web: 4 / Git Pull: 4 / Git Push: 1 | アプリ層冗長化の入り口だが、Gitaly 単一障害点が残る中間構成。 |
| **Up to 60 RPS（3k RA）** | **〜3,000人** | **API: 60 / Web: 6 / Git Pull: 6 / Git Push: 1** | **★最小の完全 HA（高可用性）推奨構成**。Gitaly Cluster（3重化）を含む全層で単一障害点（SPOF）を排除可能。 |
| **Up to 100 RPS（5k RA）〜** | 〜5,000人以上 | API: 100 / Web: 10 / Git Pull: 10 / Git Push: 2〜 | Webservice と Sidekiq の完全ノード分離、Redis の用途別（Cache / Persistent）分割、PgBouncer 多段化を行う大規模構成。 |

#### サイジング確認ポイントの考え方
1. **自動化トラフィック（CI/CD・API連携）の加算**: 人間のブラウザ操作だけでなく、CI パイプラインのポーリングや社内AI・棚卸バッチ等の API 呼び出しが多い場合は、実ユーザー数が 1,500人でも **3,000ユーザー（60 RPS）構成** を選定します。
2. **大規模リポジトリ（モノレポ）・大容量ファイルの影響**:
   - 1リポジトリあたり数 GB を超えるモノレポや履歴の深いリポジトリがある場合、`git clone` / `git blame` / MR 差分計算を担う **Gitaly ノードの CPU とメモリ消費が急増** します。この場合は Gitaly のインスタンスサイズを1〜2段階引き上げ（vCPU 8以上、メモリ 32GB以上）、EBS `gp3` のプロビジョンド IOPS（例：6,000〜12,000 IOPS）およびスループット（250〜500 MB/s）を個別増強します。
   - 設計書（Office / PDF 等）は必ず **Git LFS → Amazon S3** へ逃がすことで、Gitaly への負荷とディスク消費を劇的に抑制できます。
3. **上位構成（5k / 10k）への拡張パス**:
   - 最初から AWS マネージドサービス（RDS / ElastiCache / S3）＋ Gitaly Cluster で 3k 構成を組んでおけば、将来のユーザー増に対して **GitLab Rails EC2 の台数追加（スケールアウト）** と **Sidekiq 専用 EC2 グループの切り出し**、および **RDS / ElastiCache のインスタンスタイプ変更** だけでスムーズに 5k 相当へ拡張できます。

---

## 2. 3,000ユーザー Reference Architecture と AWS マネージド置換

### 2.1 AWS 公式インストール手順（POC用）と本番構成（RA + GET）の違い

- `docs.gitlab.com/install/aws/` に記載されている「公式 Marketplace AMI から EC2 を1台起動する手順」は **評価・POC 用（単一障害点あり・非HA）** と明記されています。
- **本番環境（Production）** では、GitLab 公式が定める **Reference Architecture（3k 以上）** をベースに、ステートフル層を AWS マネージドサービス（RDS / ElastiCache / S3）へ置き換え、構成管理を **GET（GitLab Environment Toolkit）** で自動化する方式が公式推奨です。

### 2.2 標準 3k RA コンポーネントと AWS マネージド置換の対応表

Omnibus 自前構築の 3k RA（計20台超のEC2）をそのまま立てると運用負荷が高すぎます。AWS のマネージドサービスを最大限活用することで、**自前管理する EC2 を「アプリ層」「Gitaly Cluster層」「管理・監視踏み台」のみに半減** できます。

![GitLab 3,000ユーザー Reference Architecture + AWS マネージド置換構成](images/phase5-aws-3k-ra-architecture.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**（AWS公式アイコン `mxgraph.aws4` 使用）: [`docs/diagrams/phase5-aws-3k-ra-architecture.drawio`](diagrams/phase5-aws-3k-ra-architecture.drawio)

| 標準 3k RA コンポーネント | 標準台数 | AWS 本番設計での配置・置換方針 | 推奨スペック目安（現行世代例） | 選定理由・注意点 |
| :--- | :---: | :--- | :--- | :--- |
| **External Load Balancer**（HAProxy） | 2 | **AWS ALB（＋SSH利用時はNLB）へ置換** | マネージド | EC2でのHAProxy管理を排除。ACM証明書でTLS終端も自動化。 |
| **GitLab Rails**（Puma / Workhorse / NGINX） | 2〜3 | **EC2 × 2〜3台**（Multi-AZ配置） | `c7i.2xlarge`（8 vCPU / 16 GB） | Web/APIを処理するステートレス層。3kではSidekiq同居も可だが、負荷分離重視ならSidekiq専用EC2（`c7i.xlarge` ×2）を別出し可能。 |
| **PostgreSQL + Patroni + Consul + PgBouncer** | 3 + 3 + 3 | **Amazon RDS for PostgreSQL（Multi-AZ）へ置換** | `db.m7i.xlarge`（4 vCPU / 16 GB）以上 | 計9台の自前DBクラスタ運用を完全排除。3k規模ならRailsからRDSへ直接接続可（5k超で接続数逼迫時のみPgBouncer EC2を追加）。 |
| **Redis + Sentinel** | 3 | **Amazon ElastiCache（Valkey / Redis OSS）へ置換** | `cache.r7g.large`（Multi-AZ レプリケーション） | **【超重要】Cluster Mode Disabled（非クラスターモード）** を必ず選択すること（GitLabはRedis Clusterモード非対応箇所あり）。 |
| **Internal Load Balancer**（Praefect前段） | 1〜2 | **AWS Internal NLB（内部TCP LB）へ置換** | マネージド（クロスゾーン有効） | RailsからPraefect群（TCP 2305）へのgRPC長寿命コネクションを安定分散。 |
| **Praefect**（Gitaly Clusterルーター） | 3 | **EC2 × 3台**（3つのAZに1台ずつ分散） | `c7i.large`（2 vCPU / 4 GB） | クォーラム維持・可用性確保のため3台構成。 |
| **Praefect PostgreSQL** | 1〜3 | **Amazon RDS for PostgreSQL（Multi-AZ）へ置換** | `db.t4g.medium` または `db.m7i.large` | Praefectのリポジトリ配置メタデータ管理専用。**メインDBとは別のRDSインスタンス（最低でも別論理DB、公式推奨は別インスタンス）** に分離する。 |
| **Gitaly**（Gitストレージ本体） | 3 | **EC2 × 3台 ＋ 大容量 EBS `gp3`**（3AZ分散） | `m7i.xlarge`（4 vCPU / 16 GB）＋ EBS `gp3` | **EFS/NFSは非対応**。リポジトリ実容量の **3倍** が各ノードに複製保持される。 |
| **Object Storage** | ― | **Amazon S3（VPC Gateway Endpoint経由）** | 用途別バケット（SSE-KMS） | LFS、CI Artifacts、添付ファイル、バックアップ等をすべてS3へ集約。 |
| **Monitoring / Admin Bastion** | 1〜2 | **EC2 × 1台**（Ansible実行 兼 Prometheus/Grafana） | `m7i.large`（2 vCPU / 8 GB） | SSM Session Managerでログインし、GET Ansible実行や内部メトリクス収集を担う。 |

---

## 3. Terraform 不可環境における Ansible + GET 構築実践ガイド

### 3.1 GET（GitLab Environment Toolkit）の仕組みと責務分担

GET は本来「① Terraform（AWSインフラ作成）」と「② Ansible（OS設定・GitLabパッケージ導入・`gitlab.rb` 生成・DBマイグレーション・クラスタ結成）」の **2つの完全に独立したレイヤー** で構成されています。  
したがって、顧客環境のルールで **Terraform が使用禁止（CloudFormation、AWSコンソール手順書、または別基盤チームによるインフラ提供）であっても、GET の Ansible レイヤーだけを単体で100%活用して公式推奨の HA 構成を構築・保守することが可能** です。

| 工程 | 担当ツール／方式 | 具体的な実施内容 |
| :--- | :--- | :--- |
| **① AWS 基盤構築**（GET 外で事前実施） | CloudFormation / AWS CLI / 手動構築 | VPC、サブネット、Security Group、IAM Role（S3/SSM/KMS権限）、KMSキー、RDS×2、ElastiCache、S3バケット群、ALB/Internal NLB、各ロール用EC2起動とデータ用EBSアタッチ、AnsibleノードからのSSH鍵登録 |
| **② GitLab 構成自動構築**（**GET Ansible が自動化**） | **GET `ansible-playbook`** | ・OSカーネルパラメータ最適化、データ用EBSのファイルシステム作成・マウント（設定時）<br>・全ノードへの指定バージョン `gitlab-ee` パッケージ一括導入<br>・ロール別 `/etc/gitlab/gitlab.rb` と共通 `gitlab-secrets.json` の自動生成・配布<br>・RDS / ElastiCache / S3（IAM Role）接続設定、DB初期マイグレーション実行<br>・Praefect ＋ Gitaly Cluster（3台）の認証トークン連携・クラスタ結成<br>・以後の設定変更反映や **ゼロダウンタイムアップグレード** の自動オーケストレーション |
| **③ 構築後の手動／API初期設定**（GET の対象外） | Web UI（Admin Area）または GitLab API / Rake | ・Enterprise ライセンスの適用<br>・第4章で設計したインスタンス統制設定（可視性制限、デフォルト保護、Push Rules、カスタムテンプレート登録）<br>・AD/LDAP グループ同期マッピング設定、初期トップグループ作成<br>・ALB / CloudWatch アラーム閾値設定、AWS Backup スケジュール登録 |

### 3.2 AWS 側で事前準備すべきインフラ要件（Ansible 実行前の前提）

GET の Ansible Playbook をエラーなく完走させるため、インフラ構築時に以下の6点を満たしておきます。

1. **OS（AMI）の統一**: GitLab 公式サポート OS（例：Amazon Linux 2023、RHEL 8/9、AlmaLinux/Rocky 8/9、Ubuntu 22.04/24.04 LTS）で統一し、Python 3.9 以上が導入されていること。
2. **Ansible 管理ノードから各 GitLab EC2 への内部 SSH（TCP 22）疎通**:
   - 外部からの SSH は完全閉鎖したまま、VPC 内部の「Ansible 実行用 EC2 の Security Group」からのみ、各 GitLab EC2（Rails / Praefect / Gitaly）への TCP 22 を許可し、`sudo` 権限を持つ OS ユーザー（`ec2-user` / `ubuntu` 等）の公開鍵を登録しておきます。
3. **Gitaly 用データディスクの用意**: Gitaly EC2 には OS ルートボリュームとは別に、リポジトリ格納用の暗号化 EBS `gp3`（例：`/dev/sdf` → `/var/opt/gitlab` または `/mnt/gitlab`）をアタッチ・XFS/ext4 マウントし、`fstab` へ永続化しておきます。
4. **IAM Instance Profile の付与**: GitLab Rails（および Sidekiq / Toolbox）EC2 の IAM ロールに、対象 S3 バケット群への読み書き権限（`s3:GetObject`, `s3:PutObject`, `s3:DeleteObject`, `s3:ListBucket`）および KMS キー利用権限（`kms:Decrypt`, `kms:GenerateDataKey`）を付与します（アクセスキーのハードコード不要）。
5. **RDS PostgreSQL の拡張機能有効化**: メイン用 RDS に接続し、GitLab 必須拡張である `pg_trgm` と `btree_gist` を作成可能なユーザー（RDS マスターユーザー等）を用意します（GET Ansible が初回実行時にデータベースと拡張を自動セットアップします）。
6. **S3 バケットの事前作成**: 用途別バケット（例：`proj-gitlab-artifacts`, `proj-gitlab-lfs`, `proj-gitlab-uploads`, `proj-gitlab-packages`, `proj-gitlab-mr-diffs`, `proj-gitlab-terraform-state`, `proj-gitlab-dependency-proxy`, `proj-gitlab-backups` 等）をパブリックアクセス完全ブロック＋SSE-KMSで作成しておきます。

### 3.3 Ansible インベントリ設計：2つの方式（Dynamic vs Static）

Terraform を使わない場合、GET の `ansible/environments/<環境名>/inventory/` 配下に配置するホスト定義には **2通りの方法** があります。顧客環境の IAM 権限ポリシーに合わせて選択します。

```text
gitlab-environment-toolkit/
└── ansible/
    ├── ansible.cfg
    ├── playbooks/                  # GET公式Playbook群（書き換え不要）
    └── environments/
        └── prod-3k/
            └── inventory/
                ├── inventory.yml   # 【方式B】静的インベントリ（または【方式A】prod.aws_ec2.yml）
                └── vars.yml        # 環境全体の構成パラメータ（機密値は ansible-vault で暗号化）
```

#### 【方式A】AWS Dynamic Inventory 方式（EC2 タグによる自動認識）
CloudFormation 等で EC2 を作成する際、各インスタンスに GET 規約の AWS タグを付与し、Ansible 実行ノードの IAM Role（`ec2:DescribeInstances` 権限）でプライベート IP を自動取得する方式です。

- **各 EC2 に付与する必須 AWS タグ**:
  - `gitlab_node_prefix`: `prod-3k`
  - `gitlab_node_type`: ロールに応じて `gitlab_rails` / `sidekiq` / `praefect` / `gitaly` のいずれかを設定

```yaml
# ansible/environments/prod-3k/inventory/prod.aws_ec2.yml
plugin: amazon.aws.aws_ec2
regions:
  - ap-northeast-1
filters:
  tag:gitlab_node_prefix: prod-3k
  instance-state-name: running
keyed_groups:
  # EC2タグ gitlab_node_type の値をそのまま Ansible グループ名（gitlab_rails 等）にマッピング
  - key: tags.gitlab_node_type
    separator: ""
hostnames:
  # 【重要】閉域AWS環境ではパブリックIPを持たないため、必ずプライベートIPで接続させる
  - private-ip-address
```

#### 【方式B】Static Inventory 方式（固定プライベート IP 直書き・AWS API 不要）
顧客環境の統制により EC2 への参照 IAM 権限すら最小化したい場合や、オンプレミス同等の手順書管理が求められる場合に最も確実な方式です。GET が期待するグループ名（`gitlab_rails`, `praefect`, `gitaly` 等）をそのまま YAML で定義します。

```yaml
# ansible/environments/prod-3k/inventory/inventory.yml
all:
  children:
    gitlab_rails:
      hosts:
        prod-rails-1: # グループ先頭ホストがDBマイグレーション等の代表（Primary）ノードとして動作
          ansible_host: 10.20.11.11
        prod-rails-2:
          ansible_host: 10.20.12.11
        prod-rails-3:
          ansible_host: 10.20.13.11

    praefect:
      hosts:
        prod-praefect-1:
          ansible_host: 10.20.11.21
        prod-praefect-2:
          ansible_host: 10.20.12.21
        prod-praefect-3:
          ansible_host: 10.20.13.21

    gitaly:
      hosts:
        prod-gitaly-1:
          ansible_host: 10.20.11.31
        prod-gitaly-2:
          ansible_host: 10.20.12.31
        prod-gitaly-3:
          ansible_host: 10.20.13.31
```

### 3.4 AWS マネージド連携用 `vars.yml` の実践設定例

RDS・ElastiCache・S3（IAM Role 認証）・ALB TLS終端・Gitaly Cluster を組み合わせた `vars.yml` の構成例です（※パスワード類は平文で置かず、必ず `ansible-vault encrypt_string` で暗号化して記述します）。

```yaml
# ansible/environments/prod-3k/inventory/vars.yml
all:
  vars:
    # --- 1. 接続設定・基本識別子 ---
    ansible_user: ec2-user
    ansible_ssh_private_key_file: ~/.ssh/gitlab_internal_deploy_key
    prefix: prod-3k
    cloud_provider: aws
    aws_region: ap-northeast-1

    # --- 2. GitLab エディション・バージョン固定（勝手なメジャー更新防止のため必ずバージョン指定） ---
    gitlab_edition: gitlab-ee
    gitlab_version: "17.8.2"
    external_url: "https://gitlab.corp.example.internal"

    # ALB で HTTPS(443) を終端し、EC2 の NGINX へは HTTP(80) で転送する構成
    external_ssl_source: user_provided # ALB側ACMで終端する場合はカスタム設定と併用
    gitlab_rails_custom_config: |
      nginx['listen_port'] = 80
      nginx['listen_https'] = false
      gitlab_rails['trusted_proxies'] = ['10.20.0.0/16']

    # --- 3. 各種シークレット（本番では !vault で暗号化した文字列を設定） ---
    gitlab_root_password: "<ANSIBLE_VAULT_ENCRYPTED_PASSWORD>"
    postgres_password: "<ANSIBLE_VAULT_ENCRYPTED_RDS_PASSWORD>"
    praefect_postgres_password: "<ANSIBLE_VAULT_ENCRYPTED_PRAEFECT_RDS_PASSWORD>"
    redis_password: "<ANSIBLE_VAULT_ENCRYPTED_ELASTICACHE_TOKEN>"
    gitaly_token: "<ANSIBLE_VAULT_ENCRYPTED_GITALY_TOKEN>"
    praefect_internal_token: "<ANSIBLE_VAULT_ENCRYPTED_PRAEFECT_INTERNAL_TOKEN>"
    praefect_external_token: "<ANSIBLE_VAULT_ENCRYPTED_PRAEFECT_EXTERNAL_TOKEN>"

    # --- 4. 外部マネージド DB / Cache / Internal LB エンドポイント指定 ---
    # インベントリに postgres / redis グループを定義しないことで、外部PaaS接続モードとして動作する
    postgres_host: "prod-gitlab-main.cluster-xxxx.ap-northeast-1.rds.amazonaws.com" # ※AuroraではなくRDS標準エンドポイント
    postgres_port: 5432
    postgres_user: "gitlab"

    praefect_postgres_host: "prod-gitlab-praefect.xxxx.ap-northeast-1.rds.amazonaws.com"
    praefect_postgres_port: 5432
    praefect_postgres_user: "praefect"

    redis_host: "master.prod-gitlab-valkey.xxxx.apne1.cache.amazonaws.com"
    redis_port: 6379
    redis_ssl: true # ElastiCache の転送中暗号化（TLS）を有効にした場合

    int_lb_host: "prod-gitlab-praefect-nlb-xxxx.elb.ap-northeast-1.amazonaws.com"

    # --- 5. Amazon S3 オブジェクトストレージ（IAM Instance Profile 利用） ---
    object_storage_aws_iam_profile: true
    gitlab_object_storage_prefix: "corp-prod-gitlab" # 各バケット名のプレフィックス
```

### 3.5 Ansible + GET による構築実行ステップ

Ansible 実行用ノード（踏み台 EC2）に SSM Session Manager で接続し、以下の手順でデプロイを実行します。

```bash
# 1. Python 仮想環境の作成と GET 依存ライブラリの導入
python3 -m venv ~/get-venv
source ~/get-venv/bin/activate
cd ~/gitlab-environment-toolkit
pip install -r ansible/requirements.txt
ansible-galaxy install -r ansible/requirements.yml

# 2. インベントリ認識テストと全ノードへの SSH 疎通確認（変更は加えない安全な確認）
cd ~/gitlab-environment-toolkit/ansible
ansible-inventory -i environments/prod-3k/inventory --graph
ansible all -i environments/prod-3k/inventory -m ping

# 3. GET Playbook の一括実行（べき等性があるため途中失敗時も再実行可能）
ansible-playbook -i environments/prod-3k/inventory playbooks/all.yml --ask-vault-pass
```

> [!TIP]
> **`playbooks/all.yml` の内部実行順序**:
> `common`（共通OS設定・`gitlab-secrets.json` 生成共有） → `praefect`（Praefect導入・Praefect RDS接続） → `gitaly`（Gitaly導入） → `gitlab_rails`（Rails導入・RDS初期マイグレーション・S3/ElastiCache接続） → `post_configure` の順に、依存関係を守って自動実行されます。

### 3.6 閉域 AWS 環境（オフライン／インターネット遮断）で GET を動かす際の事前取得物一覧

閉域網環境でインターネットへの直接通信が遮断されている場合、GET Ansible 実行前に以下の **4カテゴリの資材** を社内リポジトリまたは S3 バケット（VPC Endpoint 経由）へ事前配置します。

| カテゴリ | 必要な取得元・資材 | 閉域環境での GET 対応方法 |
| :--- | :--- | :--- |
| **① GitLab EE パッケージ本体** | `packages.gitlab.com/gitlab/gitlab-ee` から対象 OS・バージョンの `.rpm` または `.deb` ファイル（約 1.2 GB） | S3 バケット経由で Ansible 実行ノード（または各対象 EC2 の `/tmp/`）へ配布し、`vars.yml` に **`gitlab_deb_host_path`** / **`gitlab_rpm_host_path`**（または社内 YUM/APT ミラー URL `gitlab_repo_script_url`）を指定してオフラインインストールさせる。 |
| **② OS 標準依存パッケージ** | OS リポジトリ（Amazon Linux 2023 なら S3 リポジトリへの VPC Endpoint で閉域取得可！ RHEL 等は RHUI / 社内 Satellite） | `openssh-server`, `perl`, `tzdata`, `policycoreutils-python-utils`（SELinux環境時）, `jq`, `unzip` 等が閉域リポジトリから `dnf`/`apt` で解決できることを確認。**Amazon Linux 2023 は S3 Gateway Endpoint さえあればインターネット不要で標準 `dnf` が動作するため閉域AWSと非常に相性が良い**。 |
| **③ Ansible 本体 & Python パッケージ** | PyPI（`pypi.org`）から `ansible-core`, `boto3`, `botocore`, `jmespath`, `packaging` 等の `.whl` 一式 | インターネット接続可能な端末で `pip download -r ansible/requirements.txt -d ./wheels` を実行して固め、S3 経由で踏み台へ持ち込み `pip install --no-index --find-links=./wheels -r ansible/requirements.txt` で導入。 |
| **④ Ansible Galaxy コレクション** | `galaxy.ansible.com` および GitLab GET リポジトリ本体（`gitlab.gitlab_environment_toolkit`, `amazon.aws`, `community.general`, `ansible.posix`） | 外部端末で `ansible-galaxy collection download -r ansible/requirements.yml -p ./collections` で `.tar.gz` 化し、踏み台でオフラインインストールする。 |

---

## 4. ストレージ詳細設計（RDS・S3）と Gitaly Cluster（Praefect）

### 4.1 Amazon RDS for PostgreSQL 利用時の必須要件

- **サポートバージョンとエンジン**: GitLab 17.x 時点の推奨 PostgreSQL メジャーバージョン（PostgreSQL 14 / 16 等、GET 対象バージョンの公式要件表に準拠）の **Amazon RDS for PostgreSQL** を選定します（**Amazon Aurora PostgreSQL は Database Load Balancing 等の非互換があるため使用不可**）。
- **必須 DB 拡張機能**: `pg_trgm`（曖昧テキスト検索用）および `btree_gist`（インデックス用）、将来的な AI 機能を見据える場合は `vector`（pgvector）。RDS の `rds_superuser` ロールを持つ初期ユーザーであれば `CREATE EXTENSION` をそのまま実行可能です。
- **パラメータグループ・暗号化**:
  - `rds.force_ssl = 1`（Rails / Praefect からの DB 接続を TLS 暗号化強制）
  - `max_connections`: Puma ワーカー数 × スレッド数 ＋ Sidekiq 並列数 × 台数 に対して十分な余裕（例：500〜1,000以上）を確保。
  - ストレージ暗号化（AWS KMS CMK）を有効化。

### 4.2 Amazon S3 に保存されるデータの種類と統合設定

GitLab では **Consolidated Object Storage（統合オブジェクトストレージ設定）** を使うことで、1組の IAM Role 設定で以下の全オブジェクトデータを S3 バケットへオフロードできます。

| S3 バケット用途 | 保存される中身 | ライフサイクル・保護設計のポイント |
| :--- | :--- | :--- |
| **`artifacts`** | CI/CD ジョブ成果物・パイプラインログ | 肥大化しやすいため、GitLab側の有効期限（例：30日）＋ S3 Lifecycle での古いオブジェクト整理を検討。 |
| **`lfs`** | **Git LFS で管理する設計書（Office/PDF/画像）や大型バイナリ実体** | **正本データの一部！ 削除ライフサイクルを設定してはいけない**。バージョニング有効化を強く推奨。 |
| **`uploads`** | Issue / MR / Wiki にドラッグ＆ドロップ添付された画像・エビデンスファイル | 正本証跡の一部。削除禁止・バージョニング有効化。 |
| **`packages`** | Maven / npm / PyPI / Generic Packages 等の社内パッケージ | 利用する場合のみ増加。バージョニング推奨。 |
| **`external-diffs`** | 巨大な Merge Request の差分キャッシュデータ | MR レビュー高速化・DB肥大化防止に寄与。 |
| **`terraform-state`** | GitLab Managed Terraform State 利用時の `.tfstate` | 利用しない場合も空バケットを用意しておくと設定が統一できる。 |
| **`dependency-proxy`** | コンテナイメージ等のプロキシキャッシュ | キャッシュ用途のため一定期間後の自動削除可。 |
| **`pages`** | GitLab Pages（静的ドキュメントサイト公開機能）のビルド成果物 | 利用する場合のみ使用。 |
| **`backups`** | `gitlab-backup create` で出力されるアーカイブ tar | 別途 S3 Object Lock / Glacier 移行ライフサイクルを設定（[09-enterprise-operations-and-migration.md](09-enterprise-operations-and-migration.md) 参照）。 |
| **`registry`** | Container Registry のレイヤーデータ（※統合設定とは別ブロックで指定） | コンテナレジストリ有効化時に使用。 |

### 4.3 Gitaly Cluster（Praefect）の複製・容量・フェイルオーバー設計

3,000ユーザー以上の構成で Git リポジトリ自体の SPOF をなくすコンポーネントが **Gitaly Cluster** です。

![Gitaly Cluster（Praefect）の3重複製・トランザクション投票と自動フェイルオーバー](images/phase5-gitaly-cluster-praefect.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**（AWS公式アイコン `mxgraph.aws4` 使用）: [`docs/diagrams/phase5-gitaly-cluster-praefect.drawio`](diagrams/phase5-gitaly-cluster-praefect.drawio)

- **複製数と必要ディスク容量（3倍の法則）**:
  - 既定の複製係数（Replication Factor）は **`3`** です。すべてのリポジトリが 3台の Gitaly ノードすべてにフルコピーされます。
  - **容量計算式**: 想定リポジトリ総量が **500 GB** の場合、安全率（`git gc` / パックファイル一時領域として最低 30〜40% の空き容量確保が必要）を加えて各 Gitaly ノードに **800 GB 〜 1 TB の EBS `gp3`** を割り当てます。したがって 3台合計の EBS 課金容量は **`1 TB × 3台 = 3 TB`（実データの3倍以上）** を見込む必要があります。
- **フェイルオーバーの挙動**:
  - 書き込み（`git push` / MR マージ）時は Praefect が gRPC トランザクション投票（クォーラム）を行い、過半数（3台中2台以上）の Gitaly ノードで書き込みが一致した時点で成功を返します（強整合性）。
  - 万が一 AZ 障害等で Gitaly 1台がダウンしても、Praefect が数秒以内に異常を検知し、残る健全な 2台で **ダウンタイムゼロかつデータ欠損ゼロ** で読み書きを継続します。復旧後は遅れたノードへ自動的に差分レプリケーションが行われます。
- **Gitaly Cluster 採用時の重要な注意事項（トレードオフ）**:
  - Gitaly Cluster は **「高可用性（耐障害性）と Read 分散」のための仕組みであり、ストレージ容量を水平シャーディング（分割）する仕組みではありません**（1台あたりのディスク上限を超える場合は、別 Gitaly シャード／クラスタの追加が必要）。
  - 単一 Gitaly に比べて Praefect 中継＋ネットワーク投票のわずかなレイテンシと Praefect 専用 RDS が追加で必要になるため、RPO=0・無停止要件が必須の本番環境で採用します。

---

## 5. ネットワーク・アクセス経路・TLS 終端・通信ポート一覧

### 5.1 TLS 終端位置の設計と HTTPS／Git over SSH のアクセス経路

| 方式 | Web / Git HTTPS (443) | Git over SSH (22) | 特徴・推奨度 |
| :--- | :--- | :--- | :--- |
| **パターン①：HTTPS 一本化（ALB のみ）** | **ALB で TLS 終端**（ACM / インポート証明書） | **無効化（閉鎖）** | **【閉域・統制環境で人気】** クライアントの SSH 鍵管理（退職時の公開鍵消し忘れ等）が不要になり、PAT／OAuth による HTTPS 通信のみに統一できる。WAF 適用やアクセスログ取得も ALB 1箇所で完結。 |
| **パターン②：ALB（HTTPS）＋ NLB（SSH）併用** | **ALB で TLS 終端** | **NLB（TCP 22 パススルー）** → Rails EC2 の GitLab Shell (sshd) | 開発者が SSH 鍵による `git@gitlab...:group/proj.git` 操作を強く求める場合の標準構成。社内 DNS で同一ドメイン解決または SSH 専用ホスト名（`ssh.gitlab...`）を割り当てる。 |
| **パターン③：End-to-End TLS（ALB 再暗号化 または NLB パススルー）** | ALB(443) → NGINX(443) **VPC内も再暗号化** | NLB(22) → Rails(22) | 金融・重要インフラ等で「VPC 内部の LB〜EC2 間も平文 HTTP(80) を一切流してはならない」セキュリティ基準がある場合に採用。EC2 内の NGINX にも内部 CA 証明書を配置する（`09` の証明書更新対象が増えるトレードオフあり）。 |

### 5.2 通信要件定義用：主要ポート一覧表

Security Group および社内ファイアウォール申請書の基礎資料となるポートマトリクスです。

| 送信元（Source） | 宛先（Destination） | プロトコル / ポート | 用途・通信内容 |
| :--- | :--- | :--- | :--- |
| クライアント端末 / VDI | External ALB | TCP **`443`**（およびリダイレクト用 `80`） | Web UI 閲覧、REST/GraphQL API、Git over HTTPS、Git LFS 送受信 |
| クライアント端末 / VDI | External NLB（※SSH採用時のみ） | TCP **`22`** | Git over SSH（`gitlab-sshd` / OpenSSH） |
| External ALB | GitLab Rails EC2（NGINX） | TCP **`80`**（End-to-End TLS時は **`443`**） | リバースプロキシ転送、ヘルスチェック（`/-/readiness`） |
| External NLB | GitLab Rails EC2 | TCP **`22`**（または `2222`） | SSH パススルー転送 |
| GitLab Rails / Sidekiq EC2 | Internal NLB → Praefect EC2 | TCP **`2305`**（TLS時は **`3305`**） | Praefect ルーターへの gRPC リクエスト |
| Praefect EC2 | Gitaly EC2（および Gitaly 相互間） | TCP **`8075`**（TLS時は **`9999`**） | Git リポジトリ操作 gRPC およびノード間レプリケーション |
| GitLab Rails / Sidekiq EC2 | メイン RDS PostgreSQL | TCP **`5432`** | アプリケーション DB 接続（SSL/TLS 暗号化） |
| Praefect EC2 | Praefect 専用 RDS PostgreSQL | TCP **`5432`** | Praefect メタデータ DB 接続（SSL/TLS 暗号化） |
| GitLab Rails / Sidekiq EC2 | Amazon ElastiCache (Valkey/Redis) | TCP **`6379`** | セッション・キャッシュ・Sidekiq キュー通信（TLS 有効可） |
| GitLab Rails / Sidekiq / Gitaly | S3 VPC Gateway Endpoint | TCP **`443`** | LFS・Artifacts・Uploads・Backups 等の S3 API 通信 |
| GitLab Rails / Sidekiq EC2 | 社内 Active Directory（DC） | TCP **`636`**（LDAPS）または **`389`**（StartTLS） | AD ユーザー認証・LDAP グループ定期同期 |
| GitLab Rails / Sidekiq EC2 | Amazon SES（または社内 SMTP） | TCP **`587`**（STARTTLS）または **`465`** | 通知メール送信 |
| Ansible / 監視 EC2 | 全 GitLab EC2（Rails/Praefect/Gitaly） | TCP **`22`**（Ansible SSH）<br>TCP **`9100`, `9168`, `9229`, `9236`, `9633`** 等 | GET Playbook 実行、および Prometheus による Node / Puma / Workhorse / Gitaly / Praefect Exporter メトリクス収集 |

---

## 6. クライアント要件・バージョン／ライセンス・AWS 冗長挙動

### 6.1 クライアント構成（開発端末・DaaS・VDI での利用確認ポイント）

- **サポートされるブラウザ**: Google Chrome、Microsoft Edge（Chromiumベース）、Mozilla Firefox、Apple Safari の **最新安定版（現行および直近メジャー版）**。Internet Explorer 等のレガシーブラウザは非サポートです。
- **DaaS（Amazon WorkSpaces 等）・VDI 環境で利用する際の設計ポイント**:
  1. **メモリ消費（Web IDE）**: ブラウザ上で動く VS Code ベースの **GitLab Web IDE** はクライアント側メモリを 500MB〜1GB 程度消費するため、VDI の割り当てメモリ（最低 8GB 以上推奨、開発用途なら 16GB 推奨）を確認します。
  2. **非永続（マスターイメージ還元型）VDI での認証情報・Git 設定**: ログオフ時にプロファイルが初期化される VDI では、ユーザーホーム領域（ローミングプロファイルや FSx 等）に `.gitconfig` や Git Credential Manager のトークン保管先が含まれるか、毎回 OAuth ブラウザ認証でトークン取得する運用にします。
  3. **VDI 仮想ディスク逼迫防止（Git LFS Prune）**: 大容量の設計書を含むリポジトリを VDI 内で Clone すると `.git/lfs/objects` に過去バージョンのキャッシュが溜まります。定期的に `git lfs prune` を実行するか、必要なディレクトリのみ取得する `git sparse-checkout` を案内すると VDI ディスク枯渇を防げます。

### 6.2 バージョン・メンテナンスポリシーとプラン別機能差

#### ① リリース周期とセキュリティ修正提供範囲（Self-Managed 運用で超重要）
- **マイナーリリース（`X.Y.0`）**: **毎月1回（第3木曜日）** リリースされます。
- **メジャーリリース（`X.0.0`）**: **毎年1回（例年5月頃）** リリースされ、非推奨機能の削除や破壊的変更が含まれます。
- **セキュリティパッチ提供範囲（N-2 ルール）**:
  - 重大な脆弱性修正を含むパッチリリース（月2回程度）がバックポート提供されるのは **「最新マイナーバージョン（N）＋ 直近2世代前（N-1, N-2）までの計3マイナー世代（＝約3ヶ月分）」のみ** です。
  - **運用設計への反映**: 年1回しかアップデートしない計画だとセキュリティパッチ対象外期間が生まれてしまうため、**原則として四半期に1回（3ヶ月おき）の定期マイナーバージョンアップ計画** を保守設計（[09-enterprise-operations-and-migration.md](09-enterprise-operations-and-migration.md)）に組み込みます（緊急の Critical 脆弱性発生時は臨時パッチ適用）。

#### ② プラン（Free / Premium / Ultimate）主要機能差の早見表

| 評価領域 | `Free`（無償） | `Premium`（標準エンタープライズ） | `Ultimate`（最高位ガバナンス・DevSecOps） |
| :--- | :--- | :--- | :--- |
| **変更管理・MR統制** | 基本MR、保護ブランチ（Project単位）、保護タグ、LFSロック | **必須MR承認・複数承認ルール、CODEOWNERS必須化、Push Rules、グループ保護ブランチ、ファイルロック、カスタムテンプレート** | Premiumの全機能 |
| **ID・権限・グループ** | 単一LDAP接続、基本5ロール | **複数LDAPサーバ連携、LDAPグループ同期**、Scoped Labels、遅延削除 | **Custom Roles（カスタムロール）**、企業の細粒度権限分離 |
| **検索・可用性・サポート** | Basic Search、Gitaly Cluster 対応（※サポートなし） | **Advanced Search（OpenSearch）、24x5/Priority 公式技術サポート、GitLab Geo（DRレプリケーション）** | Premiumの全機能 |
| **監査・コンプライアンス・セキュリティ** | 基本Secret Detection（CI）、個別ログファイル | 基本監査イベント（Audit Events UI / CSV出力） | **Audit Event Streaming（S3/SIEM自動転送）、Compliance Center（自動準拠判定）、Secret Push Protection（Push時即時ブロック）、脆弱性管理ダッシュボード（SAST/DAST統合）** |

### 6.3 AWS マネージド冗長構成（Multi-AZ）のフェイルオーバー挙動

AZ 障害や AWS メンテナンス発生時、各マネージドサービスがどのように切り替わり、GitLab アプリケーションにどう影響するかを構成設計書へ明記します（AWS 公式仕様準拠）。

| サービス | Multi-AZ の仕組み | フェイルオーバー所要時間と GitLab 側の挙動 |
| :--- | :--- | :--- |
| **Amazon RDS for PostgreSQL (Multi-AZ)** | 別 AZ に同期スタンバイレプリカを常時維持。プライマリ異常検知時、スタンバイを新プライマリへ昇格させ **DB エンドポイントの DNS（CNAME）を自動書き換え**。 | ・切り替わり時間：**通常 60〜120秒**（未コミットの巨大トランザクション回復量に依存）。<br>・GitLab 側挙動：切替中の約1〜2分間のみ進行中の DB 書き込みリクエストが `500` エラーとなるが、**Puma および Sidekiq のコネクションプールが DNS TTL 更新後に新プライマリへ自動再接続** し、人手介入ゼロ（手動再起動不要）でサービスが自動復旧する（Sidekiq ジョブも自動リトライ機構で再実行される）。 |
| **Amazon ElastiCache (Valkey / Redis Multi-AZ)** | 自動フェイルオーバー有効（Auto-Failover Enabled）のレプリケーショングループ構成。別 AZ のリードレプリカをプライマリへ自動昇格し、**プライマリエンドポイント DNS を自動更新**。 | ・切り替わり時間：**通常 数十秒〜1分程度**。<br>・GitLab 側挙動：Redis クライアントがプライマリエンドポイントへ自動再接続し、ログインセッションや Sidekiq キュー処理を継続する。 |
| **ALB / Internal NLB + EC2 群** | 3つの AZ にまたがるクロスゾーン負荷分散 ＋ ヘルスチェック（`/-/readiness`、TCP 2305）。 | 特定 AZ の Rails または Praefect ノードが応答不能になると、数十秒（Unhealthy Threshold × Interval）で切り離され、残る健全な AZ のノードへトラフィックが自動振り分けされる。 |
