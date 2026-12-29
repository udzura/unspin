# Apple Silicon 向けの配布

macOS 15 以降の arm64 を対象にする。Homebrew の標準プレフィックスは `/opt/homebrew`。
ビルドには Xcode Command Line Tools、Ruby 4.0、Git、Homebrew の `libffi` と
`openssl@3`、`libslirp`、`pkgconf`、`zig` を使う。利用者側ではコンパイラや別途インストールした Ruby は不要。

## ビルドと確認

```sh
brew install libffi openssl@3 libslirp pkgconf zig
script/package-macos
(cd build/dist && shasum -a 256 -c SHA256SUMS)
test/package build/dist/*.tar.gz
```

`script/package-macos` は固定リビジョンの Spinel を取得し、標準ライブラリを
組み込んだ Fluxpinel と VM をビルドする。Git のソースアーカイブは Fluxpinel を
含まないため、コミットを直接取得する。手元で繰り返すときは同じリビジョンの
ビルド専用チェックアウトを `SPINEL_DIR` に指定できる。ジョブ数は `JOBS` で指定する
（既定4、VM のビルドは2）。配布物には次のファイルと、README、ロックファイル、
ライセンスを収める。カーネルと Alpine は利用時に取得する。

| パス | 役割 |
| --- | --- |
| `bin/unspin` | Fluxpinel、標準ライブラリ、管理用の Ruby コード、サンプル Unfile、`skills/unspin` のスキル一式を内蔵する CLI |
| `libexec/bin/unspin-vm` | Spinel でコンパイルした VM と WMIR 変換処理 |
| `libexec/bin/kwnet` | libslirp を使うネットワーク用ヘルパー |
| `libexec/guest/unspin-agent` | unspin-images の固定リビジョンからビルドしたゲスト用の統計収集プログラム（AArch64 Linux） |
| `libexec/guest/capath.cpio` | Alpine の CA ディレクトリと wget 用の ssl_client ラッパー |
| `libexec/guest/distro.cpio` | unkernel の distro 起動用 kw-init、inittab、poweroff |

`script/build-agent` はビルド時に Alpine の固定バージョンの minirootfs を検証して、配布用の CA アーカイブを生成する。
`unspin prepare` はアーカイブの SHA-256 を検証し、コンパイル用の一時ファイル内で initramfs に追記する。
配布元のカーネルと Alpine イメージはそのままキャッシュに残る。

ビルド用の Fluxpinel でソース版を確認した後、`EMBED_EXTRA` と `FX_PROGRAM` を使って
CLI を作る。利用者が編集する Unfile は実行時に Ruby の `load` で読む。
管理プロセスは同じ `bin/unspin` を再実行する。Homebrew のリンクを解決した実行ファイルを
基準に、VM とネットワーク用ヘルパーのパスを決める。

`test/package` は空のホームと読み取り専用のインストール先で、リンク経由の起動、
初回ダウンロード、プロビジョニング、コマンド実行、停止と再起動を確認する。

## push 前の確認

Mac ではリポジトリのルートで `./script/test-macos` を実行する。初回と VM 本体や
依存関係を変更した後は、先に `./script/setup` でビルドする。
`doctor` とイメージ準備のテストに続いて、一時 VM を起動・再起動し、`ps` と
アクティビティモニタの表示名、表示の無効化を確認する。GUI セッションがない場合と
CI では Launch Services の確認を省略する。

GitHub Actions の自動テストは、すべての PR と `main` への push で Ubuntu 26.04 arm64 上の
ソース版 CLI を使って実行する。`macOS arm64 package` は手動実行専用で、配布物の
CLI でコンソール、ディスク、共有、通信、管理コマンドを検証する。
生成した Formula の URL だけをローカルのアーカイブに差し替え、一時 tap で
`brew install` と `brew test` に通した後、元の `build/dist` を成果物として保存する。
このワークフローはリリースやタップへの公開を行わない。

## リリース

1. `spin.toml` の `[package].version` と `lib/unspin/cli.rb` の `Unspin::VERSION` を同じ値に更新する。
   `script/package-macos` はソース版と配布版の `--version` を `spin.toml` と照合し、不一致なら配布物を作成せずに停止する。
   Actions から対象のブランチまたはタグで `macOS arm64 package` を手動実行し、
   対象のコミットで上記のテストが通ったことを確認する。
2. GitHub の同じコミットに対する `v<version>` の Release に、検証した
   `unspin-v<version>-macos-arm64.tar.gz` と `SHA256SUMS` を添付する。
3. そのビルドで生成した `build/dist/unspin.rb` を `udzura/homebrew-tap` の
   `Formula/unspin.rb` として提出する。別ビルドのハッシュを流用しない。
4. タップに反映後、`brew install udzura/tap/unspin` と `brew test udzura/tap/unspin`
   を確認する。更新時は先に各プロジェクトで `unspin halt` を実行する。

アーカイブから直接試す場合は Homebrew の実行時依存関係を用意し、展開先の
`bin` を PATH に追加する。`libexec` は同じ場所に残す。
アーカイブと Homebrew のどちらでも公開するコマンドは `bin/unspin` だけで、
VM は `libexec/bin/unspin-vm` に配置する。ソースから `./script/setup` でビルドした場合は
従来どおり `build/bin/unspin-vm` を使う。
