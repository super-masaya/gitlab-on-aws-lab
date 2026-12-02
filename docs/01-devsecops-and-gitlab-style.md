# 01. DevSecOps と GitLab の開発スタイル

AWS上にGitLabをホストする前に、**「なぜ企業がGitLabを採用するのか」「GitLabでどのように開発（DevSecOps）が進められるのか」** を理解しておくと、インフラ設計や運用の意図がぐっと明確になります。

---

## 1. DevSecOps とは何か？

従来のシステム開発では、**開発（Dev）→ 運用（Ops）→ リリース直前にセキュリティ監査（Sec）** と工程が分断されており、リリース直前に脆弱性が見つかって大きな手戻りが発生する課題がありました。

**DevSecOps** は、開発（Development）・セキュリティ（Security）・運用（Operations）を一体化し、**計画からリリース・監視までの全工程にセキュリティチェックを自動で組み込む** 開発手法・文化です。

- **シフトレフト（Shift Left）**: セキュリティ検査やテストをリリース直前（右側）ではなく、コードを書いた直後（左側）へ前倒しし、問題を小さく早く修正する考え方。
- **自動化と証跡（ガバナンス）**: 人手のチェックに頼らず、CI/CDパイプライン上でテスト・脆弱性検査・承認ルールを自動強制し、監査証跡を残す。

---

### シフトレフト（Shift Left）を詳しく理解する：従来の仕組みとの比較

開発工程を時間軸で **左（上流：設計・実装）→ 右（下流：テスト・リリース・運用）** に並べたとき、従来は「右側」で行っていたテストやセキュリティ検査を「左側（実装・コミット直後）」へ前倒しすることを **シフトレフト** と呼びます。

![シフトレフト（Shift Left）の比較：従来の仕組み vs DevSecOps（GitLab型）](images/devsecops-shift-left.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**: [`docs/diagrams/devsecops-shift-left.drawio`](diagrams/devsecops-shift-left.drawio)

#### 従来の仕組み（後ろ倒し）で起きていた4つの課題

1. **修正コストが爆発する**
   - 実装が終わって他の機能と結合した後に設計レベルの脆弱性が見つかると、影響範囲が広くなり、実装直後に直す場合と比べて **修正コストが数倍〜数十倍** に跳ね上がります。
2. **開発者の記憶が薄れており原因特定に時間がかかる**
   - 数週間〜数か月前に書いたコードを差し戻されても、当時の意図や周辺仕様を思い出すだけで大きなロスが発生します。
3. **セキュリティチームがボトルネックになる**
   - 少数のセキュリティ専任者に複数チームのリリース前監査が集中し、「監査待ちで何週間もリリースできない」状態が起きます。
4. **納期優先で「例外承認」が常態化する**
   - リリース直前に重大な問題が見つかっても期日を動かせず、「今回は一旦そのまま出して後で直す」が横行し、インシデントの温床になります。

#### 従来型 vs シフトレフト（DevSecOps）比較表

| 観点 | 従来の仕組み（後ろ倒し） | シフトレフト（DevSecOps / GitLab） |
| :--- | :--- | :--- |
| **検査のタイミング** | 実装完了後・リリース直前（まとめて1回） | コミット・Push・MR作成のたび（毎日・毎回） |
| **フィードバック速度** | 数日〜数週間後（監査レポートで差し戻し） | **数分以内**（MR画面に自動表示） |
| **修正コスト・影響範囲** | 極大（結合済みコード・設計のやり直し） | **極小**（今まさに書いている数行をその場で直す） |
| **実施主体** | セキュリティ専任チームが手動・別ツールで実施 | **CI/CDが自動実行**し、開発者が自律的に一次修正 |
| **セキュリティチームの役割** | リリースを止める「門番（ボトルネック）」 | ルール・ポリシー設計、パイプライン整備、高度な脅威分析 |

#### GitLab では具体的にどうやってシフトレフトを実現するのか？

GitLabでは、開発者が別ツールを意識しなくても **いつもの開発操作（Push / MR）の中で自然にシフトレフトが回る** 仕組みになっています。

1. **Push時（最も左）: Secret Push Protection**
   - AWSアクセスキーやパスワード、`.env` 等が誤って含まれている場合、リポジトリに保存される前に **Push自体をその場でブロック** します。
2. **MR作成・コミットごと: パイプライン自動検査 & MR画面統合**
   - GitLab Runner が自動で **SAST（ソースコード解析）・IaC Scanning（Terraformの設定ミス検知）・Dependency / Container Scanning** を実行します。
   - 検出結果はセキュリティ専用ツールではなく **開発者が普段見ている MR 画面の差分上** に表示されるため、即座に修正できます。
3. **マージ前ゲート: Approval Rules / Security Policies**
   - Critical / High 相当の脆弱性が残っている場合は自動でマージを禁止し、セキュリティ担当の承認がないと `main` に入らないよう統制します。

> [!NOTE]
> **補足：シフトレフトだけでなく「シフトライト（Shift Right）」との両立が重要**  
> シフトレフトでリリース前の脆弱性を大幅に減らせますが、稼働後に新しく発見されるゼロデイ脆弱性や設定変更・不正アクセスまでは防ぎきれません。そのため本番環境でも **CloudWatch Logs / VPC Flow Logs 監視、定期的なコンテナ・依存関係再スキャン、バックアップ＆リストア訓練** といった運用側の対策（シフトライト）と組み合わせて、完全な DevSecOps を実現します。

---

### なぜ GitLab が選ばれるのか？（One DevSecOps Platform）

従来は、以下のように複数ツールを組み合わせて運用するケースが一般的でした。

> 課題管理（Jira）＋ Git管理（GitHub/Bitbucket）＋ CI（Jenkins）＋ 静的解析（SonarQube）＋ 脆弱性診断（Trivy等）＋ レジストリ（Harbor）

GitLab はこれらを **「単一のアプリケーション・単一の権限管理・単一のデータ基盤」** として統合した **DevSecOps プラットフォーム** です。

- **開発・セキュリティ側のメリット**: ツール間の切り替えや複雑なAPI連携が不要になり、Merge Request（MR）の1画面で「コード差分・CIテスト結果・セキュリティ脆弱性・承認状況」をすべて確認できる。
- **インフラ（AWS担当）側のポイント**: 全開発工程の心臓部（ミッションクリティカル基盤）になるため、**高セキュリティ・安定稼働・確実なバックアップ設計** が非常に重要になる。

---

## 2. GitLab における DevSecOps 開発ライフサイクル

GitLabでは、1つの機能開発や修正が以下のサイクルで一気通貫に進みます。

![GitLab における DevSecOps 開発ライフサイクル](images/gitlab-devsecops-lifecycle.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**: [`docs/diagrams/gitlab-devsecops-lifecycle.drawio`](diagrams/gitlab-devsecops-lifecycle.drawio)

### 各ステージと代表的なセキュリティ検査（Secure）

GitLab の CI/CD（`.gitlab-ci.yml`）では、コードを Push するたびに以下のようなセキュリティ検査を自動で走らせることができます。

| 検査種別 | 検出する対象 | 実務での効果 |
| :--- | :--- | :--- |
| **Secret Detection** | APIキー、AWSアクセスキー、`.env`、パスワードの誤コミット | 認証情報漏えいをマージ前にブロック |
| **SAST**（静的解析） | ソースコード内のSQLインジェクション・XSS等の脆弱性 | コードレビュー前に自動指摘 |
| **IaC Scanning** | Terraform / CloudFormation の設定ミス（S3公開、SG全開放など） | インフラ構築前にセキュリティ違反を検知 |
| **Dependency Scanning** | 利用しているOSSライブラリ（npm, pip, Maven等）の既知脆弱性 | サプライチェーン攻撃対策 |
| **Container Scanning** | Dockerイメージ内のOSパッケージ・ライブラリ脆弱性 | 本番デプロイ前のイメージ安全性担保 |
| **DAST**（動的解析） | ステージング環境等へ実際にHTTPアクセスして行う脆弱性検査 | 実行時のみ顕在化する問題を検知 |

---

## 3. GitLab の開発スタイル（MR中心開発 & GitLab Flow）

GitLab が推奨する開発スタイルには、大きく **2つの特徴** があります。

### ① Issue 起点・Merge Request（MR）中心のワークフロー
GitHub の Pull Request（PR）に相当するものが GitLab では **Merge Request（MR）** です。

1. まず **Issue** を起票し、作業内容・仕様を合意する。
2. Issue からワンクリックで **Feature Branch** と **Draft MR** を作成する（作業完了後ではなく**着手直後にMRを作る**のがGitLab流）。
3. コミット＆Pushのたびに **CI/CDパイプライン（ビルド・テスト・セキュリティ検査）** が自動実行され、結果がMR画面に集約される。
4. レビュアーによるコードレビュー・承認（Approval）と、全パイプライン成功（Green）を確認してから `main` へマージする。

> [!TIP]
> **Protected Branches（保護ブランチ）**: `main` や `production` ブランチへの直接 Push や Force Push は禁止し、必ず **「MR経由 ＋ CI成功 ＋ レビュー承認」** を通すのが標準運用です。

### ② ブランチ戦略：GitLab Flow
大規模で複雑になりやすい「Git Flow」と、本番環境が複数あると管理しにくい「GitHub Flow」の中間をとった実践的な戦略です。

- **`main` ブランチを常にテスト通過済み・リリース可能に保つ**
- 機能開発は短命な `feature/*` ブランチで行い、`main` へ頻繁にマージする
- 複数環境（ステージング・本番）がある場合は、環境ブランチ（`main` → `staging` → `production`）やリリースブランチ（`release/1.0`）を設け、**常に上流から下流への一方向でマージ** する（本番だけに直接修正を入れない）

---

## 4. エディションによる機能差（CE / Free vs EE）

プロジェクト参画時に「どの機能が標準で使えるか」を把握しておくと、設計・要件ヒアリングがスムーズになります。

| エディション | 主な特徴・対象 |
| :--- | :--- |
| **Community Edition (CE) / Free** | **★本学習環境で使用**。Git管理、Issue/MR、基本のCI/CD、Runner、Container/Package Registry、SAST・Secret Detectionの基本機能。 |
| **Enterprise Edition — Premium** | 企業チーム向け。複数人承認ルール・CODEOWNERS、Merge Trains、高度なCI/CD制御、**GitLab Geo（DR/マルチリージョン）**、公式エンタープライズサポート。 |
| **Enterprise Edition — Ultimate** | 本格DevSecOps向け。全セキュリティスキャン（Dependency / Container / DAST）と脆弱性管理ダッシュボード、セキュリティ承認ポリシー強制、コンプライアンス管理。 |

> [!NOTE]
> 公式では将来的なライセンス追加を見据え、無料枠で始める場合も **EEパッケージ（ライセンス未適用＝Free相当として動作）** を入れる運用もよく行われます。本リポジトリのTerraform変数 `gitlab_package_stream` は `gitlab-ce` / `gitlab-ee` を簡単に切り替えられる設計にしています。

---

## 5. DevSecOps の要件が「AWS インフラ設計」にどう直結するか？

ここまでの GitLab の開発スタイルを押さえると、[03-architecture-and-roadmap.md](03-architecture-and-roadmap.md) で学ぶ **AWSベストプラクティス設計の理由** がすべて繋がります。

| DevSecOps / GitLab の動き | 求められる AWS インフラ設計（本プロジェクトでの実装） |
| :--- | :--- |
| 全開発者のソースコード・機密情報が集約される | **Private Subnet配置・SSH(22)完全閉鎖(SSM)・HTTPS(ACM)・許可IP制限・KMS暗号化** |
| Push/MRのたびに CI ビルド＆セキュリティスキャンが大量実行される | **GitLab Runner を本体EC2から完全分離**（負荷分離＋任意コード実行のセキュリティ隔離） |
| CI Artifacts・スキャン結果・Package/LFS が増え続ける | **Amazon S3（用途別5バケット）へ外部化**＋Lifecycleによる自動削除＋S3 Gateway Endpoint |
| Issue / MR / 承認履歴 / 監査証跡が業務クリティカルデータになる | **Amazon RDS for PostgreSQL**（KMS暗号化・自動バックアップ・本番Multi-AZ） |
| 高速な画面操作と非同期CI/通知を止めずに捌く | **Amazon ElastiCache (Valkey)** へセッション・キャッシュ・Sidekiqキューを分離 |

---

▶ 次のステップ: [02-git-fundamentals-and-gitlab-workflow.md](02-git-fundamentals-and-gitlab-workflow.md)（Git の基本概念と実践操作ガイド）へ進む
