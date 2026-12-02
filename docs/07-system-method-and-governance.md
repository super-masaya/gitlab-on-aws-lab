# 07. エンタープライズ方式設計・ガバナンス実装ガイド（Self-Managed on AWS）

本ドキュメントでは、AWS 上の **Self-Managed GitLab** を全社・複数部門の設計書・ソースコード統合管理基盤（SSOT：Single Source of Truth）として導入する際の **「システム方式設計」** を解説します。  
各検討テーマの「確認ポイント」を、**GitLab のどの機能・設定・プラン（Free / Premium / Ultimate）および AWS サービス連携でどう実現するか** という実践的な観点で整理しています。

---

## 0. 公式ドキュメントの読み方とプラン・提供形態の前提

GitLab の公式ドキュメント（`docs.gitlab.com`）で機能仕様を調査する際は、必ずページタイトル直下の **バッジ（Tier / Offering）** を最初に確認する習慣をつけます。

| 確認軸 | 表記の種類 | 設計時の確認ポイント |
| :--- | :--- | :--- |
| **Tier（プラン）** | `Free` / `Premium` / `Ultimate` | 検討中の機能が契約予定プランに含まれているか。特に **必須MR承認・Push Rules・複数LDAP・グループ保護ブランチ・遅延削除** などは `Premium` 以上、**Custom Roles・Compliance Center・Audit Event Streaming・Secret Push Protection** は `Ultimate` が要件となるケースが多い。 |
| **Offering（提供形態）** | `GitLab.com` / `GitLab Self-Managed` / `GitLab Dedicated` | **AWS EC2 等へ自社構築する場合は `GitLab Self-Managed` の記載を参照** する。Admin Area（管理者エリア）や `/etc/gitlab/gitlab.rb` による設定は `Self-Managed` 固有であり、`GitLab.com`（SaaS）では利用できない。 |
| **エディション（パッケージ）** | `CE`（Community Edition） / `EE`（Enterprise Edition） | 学習環境（`gitlab-ce`）には有償コードが含まれない。**本番環境では将来的な有償プラン適用を見据え、最初から `gitlab-ee` パッケージを導入するのが鉄則**（ライセンス未適用状態の `gitlab-ee` は `Free` プランと完全に同一動作し、後から再インストールなしでライセンスキーを投入できる）。 |

> [!TIP]
> **学習環境（本リポジトリ Terraform）と本番環境（Enterprise 閉域構成）の差分**
> - **学習環境**: シングルノード Omnibus（`gitlab-ce` / Free 相当）＋ インターネット公開（許可 IP 制限付き ALB）でコストを最小化。
> - **本番環境**: マルチノード Omnibus（`gitlab-ee` / Premium または Ultimate）＋ 閉域網（Direct Connect / Transit Gateway / VPC Endpoint）＋ 社内 Active Directory 連携 ＋ 厳格な統制設定を適用。

---

## 1. 組織階層グループ設計と RBAC・権限委譲統制

### 1.1 多階層サブグループ構造と権限の継承ルール

GitLab は最大 **20階層** までのサブグループ（Subgroups）をサポートしており、「持株会社・事業会社 → 本部・部門 → 開発案件（システム） → リポジトリ（プロジェクト）」といった企業組織ツリーをそのまま表現できます。

![GitLab 多階層サブグループ構造と権限継承・最小権限設計](images/phase4-group-hierarchy.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**: [`docs/diagrams/phase4-group-hierarchy.drawio`](diagrams/phase4-group-hierarchy.drawio)

#### 確認ポイントの実現方法（階層と権限継承）
- **上位から下位への自動継承（原則）**: 上位グループで付与されたロールは、配下の全サブグループ・全プロジェクトへ自動的に継承されます。
- **下位階層での「権限の絞り込み（降格）」は不可**: 上位グループで `Developer` を持つメンバーを、下位の特定プロジェクトだけ `Guest` や「非表示」に下げることは **できません**（上位で強い権限を与えるほど配下すべてが見えてしまう）。
- **設計の鉄則（最小権限の階層付与）**:
  - 親グループ（事業会社・部門階層）には原則として直接メンバーを大量追加せず、**案件サブグループ単位（または AD セキュリティグループと紐付けたグループ単位）でロールを付与** します。
  - 横断チーム（監査部門や共通基盤チーム等）に特定案件のみ閲覧・レビュー権限を与えたい場合は、**「Invite a group（グループの招待／共有）」機能** を使い、最大ロール上限（例：`Reporter` まで）を指定して共有します。

### 1.2 基本ロールと「利用者へ委譲しない権限」の設計

Self-Managed 環境では、インスタンス全体の管理者（`Administrator`）と、グループ／プロジェクト内のロール（`Guest` 〜 `Owner`）を明確に分離します。

| ロール | 主な権限範囲 | エンタープライズ運用での割り当て方針 |
| :--- | :--- | :--- |
| **Administrator** | インスタンス全設定、全リポジトリ閲覧・削除、ユーザー管理 | **基盤運用担当者のみに限定（一般利用者・案件責任者へは一切委譲しない）**。普段は通常権限で操作し、管理作業時のみ **Admin Mode** へ昇格させる。 |
| **Owner** | グループ設定変更、メンバー管理、プロジェクト削除・転送、保護ルール変更 | **原則として基盤運用チーム（または自動払出API用サービスアカウント）に限定**。案件リーダーに `Owner` を渡すと保護ブランチ解除やプロジェクト削除が可能になるため注意。 |
| **Maintainer** | 保護ブランチへのマージ、保護ブランチ／タグ設定、MR承認設定（権限設定次第）、メンバー追加（Projectのみ） | **案件リーダー・品質責任者（承認者）** に割り当て。ただし後述の統制設定で「勝手な保護ブランチ解除やプロジェクト削除」を制限する。 |
| **Developer** | ブランチ作成、コミット・Push、MR作成、一般レビュー、LFSロック | **案件の一般開発者・設計担当者** に割り当て。保護された `main` ブランチへの直接 Push は禁止する。 |
| **Reporter** | リポジトリ閲覧・Clone、Issue作成・ラベル操作、成果物ダウンロード | **他部門の参照者・PMO・内部監査担当者** に割り当て（コード変更不可）。 |
| **Planner** *(17.7+)* | Issue・エピック・ロードマップ等の計画管理操作（コードPush不可） | **PMO・要件管理専任者** に割り当て。 |
| **Guest** | Issue閲覧・コメント、Wiki閲覧（Privateプロジェクトでは **コード・リポジトリ閲覧不可**） | **外部協力会社の一部参照者** など、ソースや設計書本体を見せたくない相手に使用。 |

### 1.3 アカウント状態の違い・カスタムロール・アカウントロック

#### ① アカウントの4つの状態と使い分け（Self-Managed: 全プラン）

| 状態 | ログイン・Git操作 | ライセンス（シート）消費 | 過去履歴（MR/Commit） | 主な用途・挙動 |
| :--- | :---: | :---: | :---: | :--- |
| **承認待ち（Pending approval）** | 不可 | 消費しない | ― | ユーザー上限設定やサインアップ承認制を有効にした際の一時待機状態。管理者が承認すると有効化される。 |
| **ブロック（Blocked）** | **即座に不可** | **消費しない** | 保持される | **退職・異動・AD無効化時（`ldap_block`）・セキュリティ事故時の即時遮断** に使用。本人の操作では解除不可。 |
| **無効化（Deactivated）** | Webログインで自動復帰（※Git/APIのみでは復帰せずブロック扱い） | **消費しない** | 保持される | **一定期間（例：90日以上）未利用の休眠アカウントからライセンス枠を回収** するために使用。管理画面または自動休眠設定（`deactivate_dormant_users`）で自動化可能。 |
| **削除（Deleted）** | 不可（恒久消滅） | 消費しない | Ghost Userへ置換（または個人資産ごと消滅） | **原則として業務運用では実行しない**（監査証跡上の作成者紐付けが `Ghost User` になり追跡性が低下するため、退職者は `Blocked` 維持を推奨）。 |

#### ② カスタムロール（Custom Roles）の活用（`Ultimate` / Self-Managed & GitLab.com）
- 標準ロールでは「`Developer` だと権限が足りないが、`Maintainer` にすると保護ブランチ変更や設定変更までできてしまう」「`Guest` にも Private リポジトリのコード閲覧だけ許可したい」といったギャップが生じます。
- **Custom Roles（`Ultimate`）** を使うと、ベースロール（例：`Guest` や `Developer`）に必要な個別権限（例：`read_code`、`admin_merge_request` 等）だけを追加した独自ロールを定義でき、「案件リーダーへ `Owner`/`Maintainer` の危険な権限を委譲しない」厳格な最小権限設計が可能になります。
- **トレードオフ（`Premium` 以下の場合）**: Custom Roles は使えないため、`Maintainer` を案件リーダーへ付与しつつ、グループ設定側で「プロジェクト削除の禁止（管理者のみ削除可）」「グループ保護ブランチ・Push Rules による上位統制」を組み合わせてリスクを封じ込めます。

#### ③ ログイン失敗によるアカウントロックと解除（全プラン / Self-Managed）
- GitLab 標準（Devise）により、一定回数（既定：10回）連続でパスワード認証に失敗するとアカウントが自動ロックされ、一定時間（既定：10分〜設定変更可）経過またはメール内リンク／管理者による手動ロック解除（Admin Area ＞ Users ＞ **Unlock**）で復旧します。
- AD/LDAP 認証利用時は、AD 側のパスワードポリシー（ロックアウト閾値）も併せて適用されるため、ロック解除窓口（AD側かGitLab側か）を運用手順書で切り分けておきます。

### 1.4 グループ・プロジェクトの作成制限・可視性制限・予約名

| 確認ポイント | GitLabでの実現機能・設定箇所 | 推奨設定値と設計意図 |
| :--- | :--- | :--- |
| **勝手なグループ・プロジェクト作成の制限** | ・Admin Area ＞ Settings ＞ General ＞ **Account and limit** ＞ *Default project creation protection*<br>・各グループ Settings ＞ General ＞ **Permissions and group features** ＞ *Roles allowed to create projects / subgroups* | ・トップグループ作成権限（`can_create_group`）を一般ユーザーから剥奪（`gitlab.rb` の `gitlab_rails['gitlab_default_can_create_group'] = false`）。<br>・グループ内のプロジェクト作成可能ロールを `Owners`（または `Maintainers`）に限定し、台帳申請ベースで払い出す。 |
| **削除保護（誤削除・独断削除の防止）** | Admin Area ＞ Settings ＞ General ＞ **Visibility and access controls** ＞ *Default deletion protection*（`Premium` 以上で遅延削除＋管理者限定削除） | **「管理者のみが即時削除可能」かつ「遅延削除（Delayed deletion）」を有効化**。案件側の `Owner`/`Maintainer` が誤って即座にリポジトリを完全消去することを防ぐ。 |
| **可視性（Visibility）の制限** | Admin Area ＞ Settings ＞ General ＞ **Visibility and access controls** ＞ *Restricted visibility levels* | **`Public`（認証なし公開）および必要に応じ `Internal`（全ログインユーザー公開）にチェックを入れて禁止** し、すべてのグループ・プロジェクトを **`Private` 強制** とする（案件間の情報隔壁を確保）。 |
| **予約名（Reserved Names）の注意** | GitLab システム予約語仕様 | `admin`, `api`, `assets`, `ci`, `dashboard`, `explore`, `files`, `groups`, `help`, `import`, `login`, `oauth`, `profile`, `projects`, `public`, `raw`, `search`, `snippets`, `teams`, `users`, `v2`, `-` 等はグループ／プロジェクトのパス名（Slug）に使用不可。案件コード命名規則を策定する際、プレフィックス（例：`pj-xxxx`、`dept-xxxx`）を付けるルールにすると予約語衝突を確実に回避できる。 |

---

## 2. リポジトリ構成・ブランチ戦略・マージリクエスト統制

### 2.1 標準テンプレート配布と Git LFS（大容量バイナリ管理）

#### ① カスタムプロジェクトテンプレート（`Premium` 以上 / Self-Managed & GitLab.com）
- **実現方法**:
  - **インスタンス全体で共通配布**: テンプレート格納用グループを作成し、その中に標準ディレクトリ構成（`docs/`, `src/`, `.gitignore`, `.gitattributes`, `.gitlab/merge_request_templates/` 等）を備えたテンプレート用プロジェクトを配置した上で、Admin Area ＞ Settings ＞ Templates ＞ **Custom project templates** にそのグループを指定します。
  - **部門単位で配布**: 上位グループの Settings ＞ General ＞ **Custom project templates** にサブグループを指定します。
- **Free プランでの代替策**: 標準リポジトリを1つ用意し、新規案件立ち上げ時に管理者が **Fork** または **Export/Import（API自動化可）** して払い出します。

#### ② Git LFS（Large File Storage）対象の指定（全プラン対応 ＋ AWS S3 連携）
- Word / Excel / PowerPoint / PDF / 画像 / 圧縮ファイルなどのバイナリ成果物を通常の Git オブジェクトとしてコミットすると、Gitaly（EBS）の容量が急増し、`git clone` が極端に遅くなります。
- **実現方法**: プロジェクトテンプレートのルートに **`.gitattributes`** を事前配置し、拡張子単位で自動的に LFS 管理へ振り分けます。

```gitattributes
# .gitattributes（標準プロジェクトテンプレートに同梱）
*.docx filter=lfs diff=lfs merge=lfs -text lockable
*.xlsx filter=lfs diff=lfs merge=lfs -text lockable
*.pptx filter=lfs diff=lfs merge=lfs -text lockable
*.pdf  filter=lfs diff=lfs merge=lfs -text
*.zip  filter=lfs diff=lfs merge=lfs -text
*.png  filter=lfs diff=lfs merge=lfs -text
*.drawio.png filter=lfs diff=lfs merge=lfs -text
```

- **AWS 環境での動き**: GitLab Workhorse が LFS オブジェクトを直接 **Amazon S3（`lfs` バケット）** へストリーム保存するため、Gitaly（EBS）の肥大化を防ぎ、安価かつ高耐久（99.999999999%）に大容量成果物を保管できます。クライアント端末には `git lfs install` の初回実行が必要です。

### 2.2 ブランチ戦略と保護ブランチ（Protected Branches）

- **確認ポイント**: `main`（正本ブランチ）や `release/*` に対する直接 Push・Force Push・ブランチ削除を禁止し、グループ単位で一括統制できるか。
- **GitLab での実現方法**:
  - **プロジェクト単位（`Free` 以上）**: Settings ＞ Repository ＞ **Protected branches** でワイルドカード（`main`, `release/*`）を指定し、以下を設定します。
    - *Allowed to merge*: `Maintainers`（承認後のマージ実行者のみ）
    - *Allowed to push and merge*: **`No one`（誰も直接 Push できない＝必ず MR 経由を強制）**
    - *Allowed to force push*: **OFF（履歴改ざん厳禁）**
  - **グループ単位の保護ブランチ（`Premium` 以上）**: トップグループまたは部門グループの Settings ＞ Repository ＞ **Protected branches** で定義すると、配下の全プロジェクトへ保護設定を強制適用でき、プロジェクト側の `Maintainer` が勝手に保護を解除することも防げます。

### 2.3 Push Rules によるブランチ命名規則・コミット統制

- **プラン要件**: **`Premium` 以上**（Self-Managed / GitLab.com）
- **設定階層**: **インスタンス全体（Admin Area ＞ Push Rules） → グループ → プロジェクト** の3階層で定義可能。上位で定義したルールを初期値として配下へ継承させられます。
- **正規表現で検証できる主な項目**:

| Push Rule 項目 | 設定例（正規表現 / 値） | 統制効果 |
| :--- | :--- | :--- |
| **Branch name** | `^(main\|develop\|(feature\|fix\|docs\|release\|hotfix)\/[a-z0-9._-]+)$` | 規約外のブランチ名（例：`test1`, `tanaka-work` 等）のサーバー側 Push を自動拒否。 |
| **Require expression in commit messages** | `^(feat\|fix\|docs\|chore\|Merge)\b.*` または案件チケット番号 `#[0-9]+` | コミットメッセージの書式・Issue 番号記載を強制。 |
| **Reject unverified users / Check whether commit author is a GitLab user** | 有効化（ON） | Git の `user.email` を他人になりすましたコミットの Push を拒否。 |
| **Prohibited file names** | `(\.pem$\|\.key$\|id_rsa$\|credentials\.json$\|\.env$)` | 秘密鍵や認証情報ファイルのうっかりコミットをサーバー受信時に拒否。 |
| **Maximum file size** | 例：`100`（MB） | 超巨大ファイルの通常 Git 混入を防止（LFS 利用を促す）。 |

> [!WARNING]
> **ブランチ名正規表現の落とし穴**
> `Branch name` に正規表現を設定する際は、必ずデフォルトブランチ（`main`）やリリース用ブランチ名もマッチするように記述してください。含め忘れると初期コミットや Web UI からの操作までブロックされる場合があります。

### 2.4 マージリクエスト承認ルール（Merge Request Approvals）

- **プラン差の最重要ポイント**:
  - `Free` プランでは承認ルールは **「任意（Optional）」のみ** であり、未承認のままでもマージボタンを押せてしまいます。
  - **必須承認（Required approvals）や複数承認ルール、グループ単位での承認設定強制には `Premium` 以上が必須** です。
- **確認ポイントの実現設定（`Premium` 以上）**:
  1. **承認ルールと必要承認数**: 「レビュアー（1名以上）＋ 品質責任者グループ（1名以上）」のようにロールやグループ別の複数承認ルールを作成可能。
  2. **自己承認の防止**: Settings ＞ Merge requests ＞ **Merge request approvals** にて **「Prevent approval by author（MR作成者本人による承認を禁止）」** および **「Prevent approvals by users who add commits（コミット追加者による承認を禁止）」** を ON にします。
  3. **再Push時の承認リセット**: **「Remove all approvals when commits are added to the source branch」** を ON にすることで、承認後にこっそり別コミットを追加してマージする不正（すり抜け）を完全に防止できます。
  4. **設定変更自体のロック**: **「Prevent editing approval rules in projects / merge requests」** を ON にし、各MR画面で開発者が勝手に必要承認数を「0」に書き換えることを禁止します。

### 2.5 `CODEOWNERS` によるパス・フォルダ別の承認必須化

- **プラン要件**: `CODEOWNERS` ファイルによるレビュアー表示自体は `Free` でも動作しますが、**「Protected Branches と連携した CODEOWNERS 承認の必須化（Require approval from code owners）」は `Premium` 以上** です。
- **実現方法**: リポジトリルート（または `.gitlab/CODEOWNERS`）に以下の書式で配置し、Protected Branches 設定で *Code owner approval* を ON にします。

```text
# .gitlab/CODEOWNERS の記述例
# セクション見出し（[セクション名]）を使うと部門・役割ごとに必須承認を分けられる（Premium+）

[基本設計・アーキテクチャ責任者]
/docs/01-basic-design/       @org-root/dept-app/arch-leaders
/docs/security/              @org-root/security-reviewers

# 数字（^[2]）を付けると該当グループから最低2名の承認を要求可能
^[2][共通基盤設定]
/.gitlab-ci.yml              @org-root/dept-infra/maintainers
/.gitattributes              @org-root/dept-infra/maintainers
```

### 2.6 MR・Issue テンプレートの共有方式

| 共有スコープ | 実現方法 | メリット・使い分け |
| :--- | :--- | :--- |
| **プロジェクト個別**（`Free`+） | 各リポジトリの `.gitlab/merge_request_templates/Default.md` や `.gitlab/issue_templates/Review.md` に配置。 | プロジェクト固有のチェックリストを柔軟に持てる。なお `Default.md` という名前にすると新規MR作成時に自動挿入される（またはプロジェクト設定の *Default description template for merge requests* に直接入力）。 |
| **グループ／インスタンス共通**（`Premium`+） | テンプレート管理専用プロジェクトを作成して `.gitlab/merge_request_templates/*.md` を置き、グループ設定（または Admin Area ＞ Settings ＞ Templates）の **Repository for templates** にそのプロジェクトを指定。 | 全案件で統一された「レビュー観点チェックリスト」「変更理由・影響範囲記入欄」を一元メンテナンスでき、各リポジトリへファイルをコピーして回る手間が不要になる。 |

---

## 3. 成果物保護・ファイルロック・版管理・SSOT／承認証跡

### 3.1 ファイルロック（排他編集制御）

Word や Excel などのバイナリ設計書はテキストのように行単位で自動マージできないため、2人が同時に編集すると片方の作業が手戻りになります。GitLab には2種類のロック機構があります。

| ロック種別 | プラン | 仕組みと対象ブランチ | ロック解除（Unlock）できるユーザー |
| :--- | :--- | :--- | :--- |
| **Default Branch File Lock**（Web UI の「Lock」） | `Premium` 以上 | ファイルまたはディレクトリ単位で **デフォルトブランチ（`main`）への変更（MRマージ含む）** をブロックする。 | ロックをかけた本人、またはプロジェクトの **`Maintainer` / `Owner`**。 |
| **Git LFS File Locking**（`git lfs lock`） | `Free` 以上 | `.gitattributes` で **`lockable`** 属性を付けたファイルを全ブランチ横断で排他ロック。**未ロック状態ではローカルファイルが自動的に「読み取り専用（Read-only）」属性になる** ため、うっかり編集をOSレベルで防止できる。 | ロックをかけた本人、または `Maintainer` 以上による強制解除（`git lfs unlock --force`）。 |

> [!IMPORTANT]
> **設計書管理（Office ファイル）での推奨運用**
> `.gitattributes` に `*.xlsx filter=lfs diff=lfs merge=lfs -text lockable` を指定しておくことで、編集前に `git lfs lock docs/spec.xlsx`（または VS Code / Git クライアント操作）を実行した担当者だけが書き込み可能となり、バイナリ競合による先祖返り事故を防げます。

### 3.2 版管理（Protected Tags と Releases）

- **確認ポイント**: 審査を通過した「承認版（例：`v1.0.0-approved`）」や「納品リリース版」をどう識別し、後から書き換えられないようにするか。
- **実現方法**:
  1. **Protected Tags（保護タグ：`Free` 以上）**: Settings ＞ Repository ＞ **Protected tags** にて `v*` や `approved-*` を保護対象に登録し、*Allowed to create* を **`Maintainers` のみ** に制限します。保護タグは一度作成すると `Developer` はおろか通常の Git Push でも **削除・付け替え（上書き）が一切禁止** されます。
  2. **Releases（リリース機能：`Free` 以上）**: 保護タグに紐付けて GitLab の **Deploy ＞ Releases** を作成すると、その時点のソース／設計書一式のアーカイブスナップショット、変更履歴（MR一覧）、エビデンス添付リンクを1画面の公式リリース記録として固定できます。

### 3.3 差分表示・プレビューの範囲と Office／PDF 成果物の代替手段

- **GitLab Web UI で標準プレビュー・差分表示できるもの**:
  - **テキスト系全般**: Markdown（`.md`）、Mermaid 図、PlantUML（別途サーバ連携時）、CSV 表プレビュー、YAML/JSON/各種ソースコードの行単位・単語単位 Diff。
  - **画像・PDF**: PNG / JPEG / GIF / SVG は **2-up / Swipe / Onion skin（透過重ね合わせ）** による視覚的な画像差分比較が可能。PDF もブラウザ内プレビュー表示に対応（※行単位テキストDiffは非対応）。
- **Office ファイル（Word / Excel / PowerPoint）の課題と現実的な3つの代替手段**:
  GitLab Web UI は `.docx` / `.xlsx` / `.pptx` のレンダリングおよびセル単位 Diff を標準サポートしていません。以下のいずれか（または組み合わせ）を方式設計で採用します。
  1. **Markdown / Mermaid / Draw.io SVG への段階的シフト（最推奨）**: 基本設計・詳細設計の新規文書や図表を Markdown ＋ Mermaid / `.drawio.svg` 化することで、Web UI 上で完全な差分レビュー・インラインコメントを実現する。
  2. **ローカル Git `textconv`（pandoc / python-docx / git-xlsx-textconv）または TortoiseGit 活用**: クライアントPC側に Diff ビューア（TortoiseGit 同梱の Word/Excel 比較スクリプト等）を導入し、レビュアーは手元で変更ブランチを Fetch して Word「変更履歴比較」や Excel シート比較で精査し、指摘事項を GitLab MR コメントへ記録する。
  3. **CI パイプラインによる自動 PDF / Markdown 変換生成**: MR 作成時に GitLab Runner（LibreOffice Headless や MarkItDown 等）で `.docx`/`.xlsx` から確認用 `.pdf` やテキスト差分レポートを自動生成して MR Artifacts に添付し、ブラウザだけで中身を閲覧できるようにする。

### 3.4 SSOT（正本管理）と承認証跡の統合アーキテクチャ

「どれが最新の承認済み正本（SSOT）か」「誰がいつレビュー・承認したか」を監査で証明するため、これまで見てきた4つの機能を組み合わせて統制を完成させます。

![SSOT（唯一無二の正本管理）と Merge Request 承認証跡フロー](images/phase4-ssot-approval-flow.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**: [`docs/diagrams/phase4-ssot-approval-flow.drawio`](diagrams/phase4-ssot-approval-flow.drawio)

- **何を「承認証跡」とするか**:
  - **日常改訂の承認証跡**: `main` ブランチへ統合された **Merge Request の履歴レコード**（作成者、差分コミットSHA、コメント議論、Approve したユーザーIDとタイムスタンプ、Merge 実行者IDとタイムスタンプが PostgreSQL および監査ログに改ざん不能な形で記録される）。
  - **マイルストーン版の正本固定**: `main` 上の特定コミットに打たれた **Protected Tag（`vX.Y.Z`）**。
- **参照範囲の制御**: 全プロジェクトを `Private` とした上で、当該案件グループに所属するメンバー（`Reporter` 以上）のみが正本を参照でき、他案件からは見えない構造にします。

### 3.5 通知・To-Do・例外期日管理

#### ① 標準通知と To-Do、および「再通知（リマインド）」の実現可否
- **標準機能でできること（全プラン）**:
  - **通知レベル**: Global / Group / Project ごとに `Watch`（全イベント）、`Participate`（自分が関わるMR/Issue）、`On mention`（`@username` メンション時のみ）、`Disabled` を設定し、Amazon SES 等の SMTP 経由でメール通知を送信。
  - **To-Do リスト**: レビュアー指定・担当者指定・メンションを受けると画面右上の **To-Do List** に未処理タスクとして自動追加され、対応完了まで残る。
  - **Issue 期日メール**: Issue に **Due date（期日）** を設定すると、期日前日等に担当者へ自動でメール通知が飛ぶ。
- **標準機能だけではできないこと（再通知の限界）と実現策**:
  - 「MRが3日間放置されていたら毎日レビュアーへ再通知（催促メール）を送る」といった **繰り返しリマインド通知は GitLab 単体の標準設定にはありません**。
  - **実現方法**: GitLab 公式の **`gitlab-triage`（Triage Ops）** Gem または軽量 Python スクリプトを **GitLab Scheduled Pipelines（定期実行CI）** で毎朝実行し、「オープンからN日経過かつ未承認のMR」や「期日超過の例外申請Issue」を検索して対象者へ `@メンション` コメントを自動投稿させることで、標準のメール通知＋To-Do再浮上を100%自動化できます。

#### ② 例外期日管理（Issue 期日 ＋ スコープ付きラベル）
- 特例許可（一時的な権限付与やルール適用猶予など）を管理する専用の「運用・例外管理プロジェクト」を用意し、1件1 Issue で起票します。
- **Due date（期日）** に特例終了日を設定し、**Scoped Labels（スコープ付きラベル：`Premium` 以上）** を使って `exception::applied` → `exception::approved` → `exception::expired` → `exception::revoked` のように **`::` 区切りの排他ラベル**（新しいステータスを付けると古いステータスが自動で外れる）で状態遷移を一元可視化します（Issue Board のカンバン列としてもそのまま利用可能）。

### 3.6 誤操作対応（遅延削除 vs アーカイブ）

| 機能 | プラン | 挙動 | 復元可否・期間 | 使い分け |
| :--- | :--- | :--- | :--- | :--- |
| **遅延削除（Delayed deletion）** | `Premium` 以上（※バージョンにより統制拡張） | 削除操作を行っても即座に消えず、「削除予定（Pending deletion）」として非表示・凍結待機に入る。 | Admin Area / グループ設定で指定した猶予期間（**1〜90日**、推奨：**7〜30日**）内であれば画面からワンクリックで完全復元可能。 | **誤操作によるグループ・プロジェクト消失からの保護**（バックアップからの全体リストアをせずに個別復旧できる必須機能）。 |
| **アーカイブ（Archive project）** | `Free` 以上 | リポジトリ・Issue・MR・Wiki のすべてを **完全な読み取り専用（Read-only）** に凍結し、通常の一覧検索から隠す（明示的に Archived タブを開けばいつでも参照可能）。 | 無期限に保持され、いつでも Unarchive で再開可能。 | **完了した過去案件の長期証跡保全**。完了案件は「削除」ではなく必ず「アーカイブ」で残す運用ルールとする。 |

---

## 4. 検索基盤・コンプライアンス・機密情報保護・周辺連携

### 4.1 3つの検索方式と AWS インフラ構成への影響

設計書の本文やソースコードを横断検索する要件がある場合、どの検索方式を採るかで **AWS 側のインフラ構成とコストが大きく変わります**。

| 検索方式 | プラン | バックエンド構成 | 特徴・検索範囲 | AWS 構成設計への影響 |
| :--- | :--- | :--- | :--- | :--- |
| **① Basic Search**（標準検索） | `Free` 以上 | RDS PostgreSQL（Issue/MR）＋ Gitaly `git grep`（コード） | 追加インフラ不要。プロジェクト単体内の検索は実用的だが、**グループ横断・インスタンス全体のコード全文検索は不可（または高負荷）**。 | 追加リソース不要（最小コスト）。 |
| **② Advanced Search**（高度な検索） | `Premium` 以上 | **Elasticsearch または OpenSearch クラスタ** | インスタンス全体／グループ横断での高速なコード・Issue・MR・コメント・Wiki 全文検索が可能。 | **Amazon OpenSearch Service** の追加構築（専有マスター＋データノード Multi-AZ、VPC 内配置、IAM 認証連携）が必要となり、月額数百ドル〜のインフラ費とインデックス容量設計が発生する。 |
| **③ Exact Code Search**（完全一致コード検索） | `Premium` 以上 | **Zoekt**（高速トライグラムインデックス検索エンジン） | 正規表現や大文字小文字を区別した超高速なソースコード検索に特化（Advanced Search と併用または単独構成）。 | Zoekt インデックス保持用のメモリ・高速 SSD（EBS gp3）を備えたノードまたはコンテナ領域のサイジングが必要（※Omnibus 単体よりも Cloud Native / 専用ノード構成向け）。 |

> [!TIP]
> **選定指針**: 数百〜数千ユーザー規模で「部門や全社をまたいで過去の設計書（Markdown）・ソースコードをキーワード串刺し検索したい」要件がある場合は **`Premium` ＋ Amazon OpenSearch Service（Advanced Search）** を構成設計（[08-architecture-sizing-and-ansible-get.md](08-architecture-sizing-and-ansible-get.md)）に組み込みます。なお、LFS 管理下のバイナリ（`.xlsx`/`.docx`）の中身自体は OpenSearch でも直接インデックスされない点に注意してください。

### 4.2 非準拠チェック（Compliance Center と API 補完の切り分け）

全プロジェクトが社内標準ルール（保護ブランチ、MR承認数、自己承認禁止など）を守っているかを監査・点検する仕組みです。

- **標準機能で自動判定できる範囲（`Ultimate`：Compliance Center ＞ Standards Adherence）**:
  - GitLab コンプライアンス標準（GitLab Standard / SOC 2 等）に基づき、「最低2名以上の承認が設定されているか」「作成者本人の承認がブロックされているか」「コミッター承認がブロックされているか」等の **MR 承認・保護設定の準拠状況をダッシュボードで自動一覧判定** できます。
  - また **Compliance Frameworks（`Premium` 以上でラベル付与、`Ultimate` でパイプライン／設定強制連動）** により、重要度に応じた統制ポリシーをプロジェクトへ紐付けられます。
- **API スクリプトや運用点検で補う項目（`Premium` 採用時、または独自規約チェック）**:
  - `Premium` プランでは Standards Adherence 自動判定画面が使えないほか、`Ultimate` でも「特定の予約ディレクトリ構成が存在するか」「`.gitattributes` が改変されていないか」「例外期日 Issue が放置されていないか」といった **自社固有ルール** は標準画面だけでは判定できません。
  - **実現方法**: Read-only の監査用トークン（`read_api` スコープ）を用いた Python / シェルスクリプトを定期実行し、GitLab REST API（`/projects/:id/protected_branches`, `/projects/:id/approvals`, `/projects/:id/push_rule` 等）を走査して **非準拠プロジェクト一覧 CSV を S3 または運用管理 Issue へ自動出力** する仕組みを作ります（実装コストが低く、`Premium` でも高い統制効果を発揮します）。

### 4.3 データマスキング・機密情報混入防止（Secret Detection）

- **設計方針の整理**: リポジトリ上の文字列を勝手に書き換える「自動データマスキング」はファイルの破損や意図しないコード改変を招くため採用せず、**「そもそも認証情報・秘密鍵を混入させない（予防的統制）」＋「万一混入したら即検知して失効・ローテーションする（発見的統制）」** の2段構えとします。
- **GitLab での実現方法**:
  1. **Secret Push Protection（`Ultimate` / Self-Managed & GitLab.com）**: AWS アクセスキー（`AKIA...`）、GitLab PAT（`glpat-...`）、秘密鍵などが含まれるコミットを `git push` した瞬間、**Gitaly へ書き込まれる前にサーバー側で Push 自体をリアルタイム拒否** します（履歴にすら残らない最強の予防策）。
  2. **Pipeline Secret Detection（`Free` 以上）**: `.gitlab-ci.yml` に公式テンプレート（`Security/Secret-Detection.gitlab-ci.yml`）をインクルードすることで、MR 作成時やコミット時に gitleaks ベースのスキャンを実行し、検知時にパイプライン失敗・警告を行います（※閉域環境ではスキャナ用コンテナイメージを社内レジストリへミラーリングして利用）。
  3. **Push Rules の禁止ファイル名（`Premium` 以上）**: 前述のとおり `.pem`, `.key`, `.env` 等の拡張子自体を受信拒否します。

### 4.4 周辺知識（VS Code 連携と CI/CD 段階適用）

- **GitLab Workflow for VS Code 拡張機能（全プラン）**:
  - VS Code 上で Issue 確認、ブランチ切替、MR 作成、レビューコメントへの返信、パイプライン結果確認まで完結できる公式拡張機能です。
  - **閉域 AWS 環境での注意点**: インターネット上の VS Code Marketplace に直接接続できない開発端末・VDI 環境では、管理者が `.vsix` 拡張機能パッケージを取得して社内ファイルサーバ／パッケージリポジトリで配布します。また Self-Managed GitLab の URL（`gitlab.instanceUrl`）と社内 CA 証明書（独自プライベート CA 利用時は `NODE_EXTRA_CA_CERTS` 環境変数）を端末側へ設定し、Personal Access Token（`api`, `read_repository`, `write_repository`）または OAuth で接続します。
- **CI/CD の位置づけ**: 初期フェーズ（成果物・設計書管理中心）では CI/CD を必須とせず、段階的拡張（Stage 2 以降）として文書 Lint、Secret Detection、ビルド自動化へ広げる設計にすると導入ハードルを抑えられます（Runner の分離構築と CI/CD 実践は [06-gitlab-runner-and-cicd.md](06-gitlab-runner-and-cicd.md) を参照）。

---

## 5. AD／LDAP 認証・監査ログ・閉域外部接続設計

### 5.1 Active Directory／LDAP 認証・グループ同期設計

社内 Active Directory（オンプレミス AD の Direct Connect 経由参照、または AWS Directory Service）と連携して ID 管理を一元化します。

| 確認ポイント | プラン要件 | `/etc/gitlab/gitlab.rb` での実現方法・挙動 |
| :--- | :--- | :--- |
| **複数 LDAP（AD）サーバ連携**（事業会社別ドメインや冗長化） | ・単一ADの冗長先（`hosts` 配列指定）は `Free`+<br>・**複数ドメイン（`main`, `secondary` 等の複数プロバイダ定義）は `Premium` 以上** | `gitlab_rails['ldap_servers']` に `main` と `sub_domain` の複数ブロックを定義すると、ログイン画面にドメイン選択タブが表示される。同一ドメイン内の複数DC冗長化は `hosts: [['dc1.corp.internal', 636], ['dc2.corp.internal', 636]]`（LDAPS: 636 / StartTLS: 389）で自動フェイルオーバー可能。 |
| **特定セキュリティグループ（SG）所属者のみログイン許可** | `Free` 以上 | **`user_filter`** に AD のネスト対応フィルタ **`(memberOf:1.2.840.113556.1.4.1941:=CN=GitLab-Users,OU=Groups,DC=corp,DC=internal)`** を指定する。これにより AD 全社員ではなく、利用承認された SG メンバーだけが GitLab アカウントを生成・ログインできる。 |
| **LDAP 同期（日次・時間次）の挙動** | ・ユーザー状態同期は `Free`+<br>・**ADグループとGitLabグループのロール自動同期（LDAP Group Sync）は `Premium` 以上** | ・1時間ごと（`ldap_sync_worker_cron`、既定 `0 * * * *`）にバックグラウンドで AD を照会。<br>・`Premium` 以上の **LDAP Group Sync** を使えば、AD 側の「部門・案件SG」への追加／削除だけで GitLab グループのロール付与／剥奪を完全自動化できる。 |
| **AD 側で退職・無効化（または対象SGから除外）されたユーザーの扱い** | `Free` 以上 | 次回の LDAP 同期タイミング（または次回ログイン試行時）に GitLab 側で自動的に **`ldap_block`（LDAPブロック状態）** へ遷移する。即座にログイン・PAT・SSH 操作が遮断され、**ライセンスシートも自動解放** される一方、過去のコミットや承認履歴はそのまま保全される。 |

```ruby
# /etc/gitlab/gitlab.rb におけるセキュアな AD / LDAPS 設定骨格（※パスワードは Encrypted Settings 推奨）
gitlab_rails['ldap_enabled'] = true
gitlab_rails['prevent_ldap_sign_in'] = false

gitlab_rails['ldap_servers'] = {
  'main' => {
    'label' => 'Corporate AD',
    'hosts' => [
      ['ad01.corp.example.internal', 636],
      ['ad02.corp.example.internal', 636]
    ],
    'uid' => 'sAMAccountName',
    'encryption' => 'simple_tls', # LDAPS (TCP 636) による通信暗号化
    'verify_certificates' => true,
    'ca_file' => '/etc/gitlab/trusted-certs/corp-root-ca.crt',
    'bind_dn' => 'CN=svc-gitlab-ldap,OU=ServiceAccounts,DC=corp,DC=example,DC=internal',
    # bind パスワードは gitlab-rake gitlab:ldap:secret:edit で暗号化保管するのがベストプラクティス
    'active_directory' => true,
    'allow_username_or_email_login' => false,
    'block_auto_created_users' => false, # user_filter で絞っている場合は即時利用可。さらに管理者承認を挟むなら true
    'base' => 'DC=corp,DC=example,DC=internal',
    'user_filter' => '(&(objectCategory=person)(objectClass=user)(!(userAccountControl:1.2.840.113556.1.4.803:=2))(memberOf:1.2.840.113556.1.4.1941:=CN=SG-GitLab-AllowedUsers,OU=Groups,DC=corp,DC=example,DC=internal))'
  }
}
```

### 5.2 ログ・監査イベント（Audit Events）と外部転送

- **記録される監査イベントの範囲**:
  - ログイン成功／失敗、ユーザー作成・ブロック・権限変更、グループ／プロジェクトの作成・削除・設定変更、保護ブランチ／MR承認ルールの変更、SSH鍵やアクセストークンの発行・失効、さらには（設定有効化時）Git Push / Clone 操作まで記録可能です（`Premium` で基本監査イベント画面・CSV出力、`Ultimate` で Git ストリーミングイベント等の全種別網羅）。
- **エクスポートと外部転送の2つのアプローチ**:
  1. **Audit Event Streaming（`Ultimate`）**: GitLab UI / GraphQL から **Amazon S3**、HTTP エンドポイント（SIEM / Splunk / Datadog 等）、AWS CloudWatch へ構造化 JSON イベントをリアルタイム自動ストリーミング転送できます。
  2. **OS ログファイル（`audit_json.log`）の CloudWatch Logs 転送（`Free` / `Premium` / `Ultimate` 全プラン共通・AWS推奨）**: Self-Managed GitLab は監査イベントを EC2 上の **`/var/log/gitlab/gitlab-rails/audit_json.log`** へ常時 JSON 出力しています。EC2 に導入した **CloudWatch Agent** でこのファイルを CloudWatch Logs（KMS 暗号化）へリアルタイム転送し、さらに S3（Object Lock 付き長期保管バケット）へサブスクリプションフィルタ／Kinesis Data Firehose でアーカイブすれば、`Premium` プランであっても改ざん耐性のある外部監査ログ基盤を確実に構築できます。

### 5.3 閉域 AWS 環境における外部接続要件と外部連携トークン設計

社内閉域網（インターネット直接通信遮断）で Self-Managed GitLab を運用する際、「どの機能で外部（GitLab.com 等）への通信が発生するか」を事前に洗い出し、プロキシ許可またはオフライン方式を選択します。

| 機能・用途 | 外部接続先（FQDN）とタイミング | 閉域環境での設計方針・代替手段 |
| :--- | :--- | :--- |
| **① サブスクリプション同期（Cloud Licensing）** | `customers.gitlab.com`（HTTPS / TCP 443）へ毎日深夜に利用ユーザー数・ライセンス状態を自動同期 | ・社内プロキシ経由で `customers.gitlab.com` のみホワイトリスト許可できれば自動更新で運用負荷が最小。<br>・**完全閉域（外向き一切不可）の場合**: GitLab 営業／サポートへ申請して **Offline Cloud License（またはレガシー `.gitlab-license` ファイル）** を発行してもらい、月次または更新時に利用統計ファイルを手動エクスポートして提出する。 |
| **② GitLab Duo（AI コード補完・チャット）** | `cloud.gitlab.com` / AI Gateway（HTTPS / TCP 443）へリアルタイム通信（※Self-Hosted Models 構成を除く） | クラウド版 GitLab Duo を使う場合はプロキシ経由での HTTPS 許可が必須。完全閉域で外部送信不可の場合は、**GitLab Duo Self-Hosted（`Ultimate` + Duo Enterprise ＋ Amazon Bedrock 閉域 VPC Endpoint 等）** を検討するか、Duo 機能を無効化する。 |
| **③ パッケージ取得・脆弱性DB更新** | `packages.gitlab.com`、OS標準リポジトリ、コンテナレジストリ等 | プロキシ許可、または社内 S3 バケット／Nexus／Artifactory 等への事前持ち込み（詳細は [08-architecture-sizing-and-ansible-get.md](08-architecture-sizing-and-ansible-get.md) の閉域 GET 構築で解説）。 |
| **④ 社内ナレッジ検索基盤・外部ドキュメントAI連携用トークン** | 社内閉域内の連携システム → GitLab API / Git HTTPS（内向き通信） | **個人アカウントの PAT（Personal Access Token）は絶対に使わない**（異動・退職時の `ldap_block` で連携が突然停止するため）。<br>必ず対象範囲に絞った **Project Access Token または Group Access Token**（`Premium` 以上、※`Free` でも Project Access Token は Self-Managed で利用可）を発行し、以下を徹底する：<br>・ロール：**`Reporter`**（読み取り専用）<br>・スコープ：**`read_api`, `read_repository` のみ**（書き込み権限を一切与えない）<br>・有効期限：最長1年以内（Secrets Manager 等でローテーション管理） |
