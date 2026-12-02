# 02. Git の基本概念と実践操作ガイド（GitLab on AWS 連携編）

AWS 上の GitLab 構築・運用へ進む前に、**Git の仕組みと日常操作** をしっかり押さえておきましょう。  
Git の内部構造を理解すると、**「なぜ Gitaly や S3 (LFS) が必要なのか」「なぜ Protected Branches や MR があるのか」** という AWS インフラ設計の意図まで一本の線で繋がります。

---

## 1. Git の基本概念と「4つの領域」

Git は **分散型バージョン管理システム** です。開発者の手元（ローカルPC）にも、GitLab サーバー上（リモート）にも、プロジェクトの全変更履歴が丸ごと保存されます。

Git の操作はすべて、以下の **4つの領域** の間でデータを移動させるイメージで理解すると迷わなくなります。

![Git の 4 つの領域と基本コマンドのデータ移動](images/git-four-areas.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**: [`docs/diagrams/git-four-areas.drawio`](diagrams/git-four-areas.drawio)

| 領域 | 役割 | よくある勘違い |
| :--- | :--- | :--- |
| **1. Working Tree** | エディタで実際にファイルを書き換える作業場 | ファイルを保存しただけでは Git の履歴には残らない |
| **2. Staging Area (Index)** | 次のコミットに含める変更だけを一時登録する場所 | `git add` しないと `git commit` の対象にならない |
| **3. Local Repository** | 自分のPC内に保存される履歴本体（`.git/` 配下） | `git commit` しても、まだ GitLab（チーム）には送信されていない |
| **4. Remote Repository** | GitLab（Gitaly上のEBS）にある共有履歴 | `git push` して初めて GitLab 上に反映され、CI/CD が動き出す |

---

## 2. Commit・Branch・HEAD の本質

### ① Commit（コミット）＝「その時点の完全なスナップショット」
- 1回の `git commit` は「いつ・誰が・何を・なぜ変えたか」をまとめた履歴の点（ノード）です。
- 各コミットには `a1b2c3d...` のような **ハッシュ値（SHA-1/SHA-256）** が付き、1文字でも改ざんするとハッシュが変わるため高い完全性を持ちます。

### ② Branch（ブランチ）＝「コミットを指す軽量なポインタ（付箋）」
- ブランチは「フォルダを丸ごとコピーする重い処理」ではなく、**特定のコミットを指し示すただのポインタ（41バイトのファイル）** に過ぎません。
- だから Git では、機能追加やバグ修正のたびに一瞬でブランチを切って並行作業できます。

### ③ HEAD（ヘッド）＝「今自分が作業している位置を示す目印」
- 通常、`HEAD` は現在のブランチ名（例：`feature/login`）を指し、そのブランチが最新コミットを指します。コミットすると現在のブランチのポインタが自動で1つ前に進みます。

![Commit・Branch・HEAD の関係と Merge Request（MR）マージの流れ](images/git-branch-merge-flow.png)

> [!TIP]
> 編集可能な **draw.io ソースファイル**: [`docs/diagrams/git-branch-merge-flow.drawio`](diagrams/git-branch-merge-flow.drawio)

---

## 3. 実務で毎日使う Git 基本コマンド集

### ① 初回のみ行うユーザー設定（コミット履歴の署名者）
```bash
git config --global user.name "Your Name"
git config --global user.email "you@example.com"
git config --global init.defaultBranch main
```

### ② 基本の編集・コミット・送信サイクル
```bash
# リモート（GitLab）からローカルへ丸ごと複製
git clone https://gitlab.<あなたのドメイン>/<group>/<project>.git
cd <project>

# 現在の状態確認（最もよく使うコマンド！）
git status

# 変更差分の確認（まだ git add していない変更）
git diff
# ステージング済み（git add 後）の差分確認
git diff --staged

# 変更をステージング領域へ追加
git add README.md        # 特定ファイルのみ
git add .                # 変更した全ファイル（意図しないファイルが入っていないか status で要確認）

# ローカルリポジトリへ履歴を記録
git commit -m "docs: デプロイ手順を追記"

# 履歴グラフの見やすい表示
git log --oneline --graph --decorate -n 10

# リモートの最新状態を取得（ローカルの作業ファイルは書き換えない・安全）
git fetch origin

# リモートの最新を取得して現在のブランチへ取り込む（fetch + merge）
git pull origin main

# ローカルのコミットを GitLab へ送信
git push -u origin <ブランチ名>
```

### ③ ブランチの作成・切り替え・統合
※古い `git checkout` の代わりに、意図が明確な **`git switch`** を使うのが現在の標準です。

```bash
# ブランチ一覧の確認（-a でリモートブランチも表示）
git branch -a

# 新しいブランチを作成して切り替え
git switch -c feature/add-ci

# 既存ブランチへ切り替え
git switch main

# マージ済みのローカルブランチを削除
git branch -d feature/add-ci
```

#### `merge` と `rebase` の違いと使い分け
| 手法 | 仕組み | メリット / 注意点 |
| :--- | :--- | :--- |
| **`git merge`** | 2つのブランチを合流させる「マージコミット」を作る | 履歴の事実がそのまま残り安全。**共有ブランチには必ず merge（またはGitLab MR）を使う** |
| **`git rebase`** | 自分のブランチの付け根を最新の `main` の先頭へ付け替える | 履歴が一直線で綺麗になる。ただしコミットのハッシュ値が書き換わるため、**すでに他人が見ている共有ブランチへの rebase（＋force push）は厳禁！** |

### ④ 困ったときの退避・取り消し（超重要！）

```bash
# 作業途中の変更を一時退避（別ブランチに急ぎ切り替えたいとき）
git stash push -m "作業中メモ"
git stash list
git stash pop    # 退避した変更を戻す

# まだ commit していないファイルの編集を元に戻す（Working Tree の変更破棄）
git restore <ファイル名>

# git add を取り消してステージングから外す（ファイル編集自体は残る）
git restore --staged <ファイル名>
```

#### `revert` と `reset` の決定的な違い【現場の鉄則】
- **`git revert <コミットID>`（共有済みブランチでは必ずこちら！）**
  - 「過去の変更を打ち消す新しいコミット」を追加します。履歴を破壊しないため、すでに GitLab へ `push` 済みのコミットを安全に取り消せます。
- **`git reset --hard <コミットID>`（ローカル未Push時のみ！）**
  - コミット履歴そのものを過去へ巻き戻して消去します。Push 済みのブランチで実行して `git push --force` をすると、チーム全員の履歴が壊れます（※Protected Branches で Force Push を禁止するのはこのためです）。

---

## 4. GitLab での実践開発フロー & コンフリクト解消

### ① Issue → MR 中心の標準操作フロー
本プロジェクト（ALB HTTPS 構成）では、認証に **Personal Access Token（PAT）** を使います。

```bash
# 1. 常に最新の main から作業ブランチを切る
git switch main
git pull origin main
git switch -c feature/issue-1-hello-ci

# 2. ファイルを編集 → 差分確認 → コミット
git status
git diff
git add <変更ファイル>
git commit -m "feat: サンプルスクリプトを追加"

# 3. GitLab へ Push（初回は -u で追跡ブランチを設定）
git push -u origin feature/issue-1-hello-ci
# → Push 完了時の出力メッセージに「Create a merge request」のURLが表示されます！
```

4. ブラウザで GitLab の **Merge Request（MR）** を作成します。
5. 自動実行される **CI/CD パイプラインが成功（Green）** し、レビュー承認を得たら **GitLab画面上の「Merge」ボタン** で `main` へマージします。

### ② コンフリクト（競合）が起きたときの解決手順
同じファイルの同じ行を2人が同時に変更してマージしようとすると、Git は自動で判断できず **コンフリクト** を報告します。慌てず以下で解消します。

```bash
# 1. 作業ブランチ上で最新の main を取り込む
git fetch origin
git merge origin/main
# → CONFLICT (content): Merge conflict in app.txt と表示される
```

2. 該当ファイルを開くと、以下のようなマーカーが入っています：
   ```text
   <<<<<<< HEAD
   自分のブランチで書いた内容
   =======
   mainブランチ側（他の人）が書いた内容
   >>>>>>> origin/main
   ```
3. マーカー行（`<<<<<<<`, `=======`, `>>>>>>>`）をすべて削除し、**最終的に残すべき正しいコード** に編集して保存します。
4. 解決をコミットして Push します：
   ```bash
   git add app.txt
   git commit -m "fix: mainとのコンフリクトを解消"
   git push
   ```

### ③ `.gitignore` の鉄則（絶対にコミットしてはいけないもの）
一度でも Git にコミットして Push した認証情報は、後からファイル削除コミットを積んでも **過去の履歴（`.git`）にずっと残り続けます**。

必ず `.gitignore` に以下を登録し、さらに GitLab の **Secret Detection** で二重防御します：
- `.env`, `.env.*`（環境変数・APIキー）
- `*.pem`, `*.key`（SSL秘密鍵・SSH鍵）
- `*.tfstate`, `*.tfvars`（Terraform の状態ファイル・変数ファイル）
- `node_modules/`, `.terraform/`, ビルド成果物など自動生成される大容量ファイル

---

## 5. GitLab on AWS 運用者として知っておくべき Git の知識

インフラ・基盤担当として参画するとき、以下の3つを知っていると開発チームからの相談や障害対応がスムーズになります。

### ① Git LFS（Large File Storage）と Amazon S3 の関係
- **問題**: Git はテキストの差分圧縮に最適化されているため、動画・画像・ZIP・機械学習モデルなどの **大容量バイナリ** をそのままコミットすると、履歴が書き換わるたびにリポジトリ（Gitaly の EBS）が爆発的に肥大化し、`git clone` に数十分かかるようになります。
- **解決（Git LFS）**: リポジトリ内には「数行のポインタテキスト」だけを保存し、**実体のバイナリファイルは外部ストレージ（本AWS構成では Amazon S3 の `lfs` バケット！）** に格納します。
  ```bash
  git lfs install
  git lfs track "*.psd" "*.zip" "*.mp4"
  git add .gitattributes
  ```

### ② Shallow Clone（`--depth 1`）と GitLab Runner（CI/CD）
- CI/CD ジョブを実行するたびに全履歴（数GB）を毎回 `git clone` するとネットワーク帯域と Gitaly CPU を浪費します。
- GitLab Runner はデフォルトで **`git fetch --depth 20`（Shallow Clone：直近数コミットだけ取得）** を使い、高速かつ低負荷にソースコードを取得します（設定項目: `GIT_DEPTH`）。

### ③ Git over HTTPS vs Git over SSH（AWSロードバランサー設計との繋がり）
| 方式 | URL例 | 認証方式 | AWSロードバランサー |
| :--- | :--- | :--- | :--- |
| **HTTPS（本構成）** | `https://gitlab.example.com/group/repo.git` | Personal Access Token（PAT）または CI Job Token | **ALB（L7 / 443）のみでOK**。企業プロキシを通過しやすくトークン期限管理もしやすい |
| **SSH** | `git@gitlab.example.com:group/repo.git` | SSH公開鍵 / 秘密鍵 | **NLB（L4 / 22）が別途必要**（ALBはSSHを通せない） |

---

## 6. ローカルPCで5分ミニ演習（安全に試せる練習）

AWS へデプロイする前でも、ローカルの `/tmp/git-practice` で Git の動きを一通り体験できます（プロジェクトのワークスペースには影響しません）。

```bash
# 1. 練習用ディレクトリ作成と初期化
mkdir -p /tmp/git-practice && cd /tmp/git-practice
git init -b main

# 2. 最初のコミット
echo "Hello GitLab" > memo.txt
git add memo.txt
git commit -m "chore: initial commit"

# 3. ブランチを切って編集・コミット
git switch -c feature/demo
echo "Feature line" >> memo.txt
git add memo.txt
git commit -m "feat: add feature line"

# 4. main に戻って同じ行を別内容で編集（わざとコンフリクトを起こす）
git switch main
echo "Main line" >> memo.txt
git add memo.txt
git commit -m "docs: add main line"

# 5. マージしてコンフリクトを確認 → memo.txt を直して解消！
git merge feature/demo
cat memo.txt    # <<<<<<< HEAD 等のマーカーを確認

# 6. 練習が終わったら一時フォルダを削除
# rm -rf /tmp/git-practice
```

---

▶ 次のステップ: [03-architecture-and-roadmap.md](03-architecture-and-roadmap.md)（GitLab 内部構造と AWS ベストプラクティス設計ガイド）へ進む
