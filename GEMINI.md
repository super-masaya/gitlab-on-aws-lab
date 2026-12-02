# プロジェクト概要・ルール

## 基本ルール
- 回答やコード内のコメントはすべて日本語で記述すること。
- 変更を加える前に、必ず影響範囲と修正方針を簡潔に提示すること。

## プロジェクト概要
- **目的**: AWS 上で Self-Managed GitLab をホスト・運用するための、段階的ハンズオン学習および設計検討リポジトリ。
- **主な構成**:
  - `docs/`: 学習ガイド・アーキテクチャ設計書・手順書（`01-`〜連番管理）
  - `docs/diagrams/`・`docs/images/`: draw.io 構成図（AWS 公式アイコン）および PNG 画像
  - `terraform/`: AWS Well-Architected Framework 準拠の Terraform IaC（`kms` / `network` / `security` / `acm` / `storage` / `database` / `gitlab` の各モジュール）

## セキュリティ・機密情報保護
- `terraform.tfvars`、`*.tfstate`、`gitlab-secrets.json`、`.env`、秘密鍵、PAT、AWS 認証情報、実環境のグローバル IP や実ドメイン等をコード・ドキュメント・ログに出力・ハードコードしないこと。
- 学習環境であっても、最小権限（IAM / Security Group）、KMS 暗号化、IMDSv2 強制、S3 パブリックアクセスブロック、TLS 強制といった基本原則を維持すること。

## Terraform 開発・実行ルール
- 対象バージョンは `Terraform >= 1.6.0`、`hashicorp/aws ~> 5.80`（既定リージョン: `ap-northeast-1`）とする。
- 新規変数には必ず日本語の `description` を記述し、誤設定防止が必要な項目には `validation` または `check` ブロックを設けること。
- コストを抑える「学習用デフォルト」と本番推奨構成（Multi-AZ・HA・Reference Architecture 等）の違いが分かるようにコメント・変数説明へ明記すること。
- 課金発生やリソース変更を伴うコマンド（`terraform apply`、`terraform destroy`、更新系の AWS CLI など）は、ユーザーの明示的な承認なしに実行しないこと。変更後の自動検証は原則 `terraform fmt`・`terraform validate` までとする。

## 調査・設計・MCP 活用ルール
- GitLab の機能・設計を調査・説明する際は、必ず **プラン（Free / Premium / Ultimate）**、**提供形態（Self-Managed / GitLab.com）**、および **学習環境（CE）と本番環境（Enterprise・閉域構成等）の差分** を明記すること。
- AWS の仕様やベストプラクティスを確認する際は、利用可能な場合 `aws-knowledge` MCP サーバを優先して最新情報を参照すること。
- 構成図（`docs/diagrams/*.drawio`）を作成・更新する際は、`drawio` MCP サーバを活用し、あわせて `docs/images/*.png` や `README.md` との整合性を確認すること。

## ドキュメント整備ルール
- `docs/` 配下へ新規ドキュメントを追加する場合は既存の連番規則（`01-`, `02-`, `03-` ...）に揃え、`README.md` の学習ロードマップおよびディレクトリ構成も必要に応じて更新すること。
- 設計方針や設定手順を記載する際は、単なる手順だけでなく「選定理由・トレードオフ・本番移行時の注意点」も簡潔に併記すること。

## Git / GitHub 運用ルール
- **ブランチ運用（`main` 保護）**: 変更作業は必ず最新の `main` から用途別プレフィックス付きの作業ブランチ（`docs/<内容>`・`feat/<内容>`・`fix/<内容>`・`chore/<内容>`）を切って実施し、`main` への直接コミット・直接 Push・Force Push は禁止とすること。
- **コミット前の機密・差分確認**: ステージング前に `git status`・`git diff` で機密ファイル（`terraform.tfvars`・`input.md`・秘密鍵・顧客固有情報等）が含まれていないことを確認し、原則として `git add .` ではなく対象ファイルを明示指定すること。
- **コミット規約と履歴保持**: 意味のある論理単位（Atomic Commit）で分割し、Conventional Commits 形式（`docs:`・`feat:`・`fix:`・`chore:`・`refactor:`）＋日本語で簡潔に記述すること。ファイル移動・リネーム時は履歴保持のため `git mv` を使用すること。
- **リモート操作の承認原則**: `git push`、Pull Request 作成・マージ、ブランチ削除などリモートリポジトリへ影響する操作は、ユーザーの明示的な承認を得た上で実行すること。PR には概要・変更内容・確認チェックリストを記載すること。
- **マージ後のクリーンアップ**: PR マージ後はリモート・ローカル双方のマージ済み作業ブランチを削除し、`git switch main` → `git pull --prune` で手元の `main` を最新かつクリーンな状態に保つこと。
