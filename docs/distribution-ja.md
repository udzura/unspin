# Apple Silicon 向けの配布

macOS 15 以降の arm64 を対象にする。Homebrew の標準プレフィックスは `/opt/homebrew`。
ビルドには Xcode Command Line Tools、Ruby 4.0、Git、Homebrew の `libffi` と
`openssl@3`、`libslirp`、`pkgconf` を使う。利用者側ではコンパイラや別途インストールした Ruby は不要。

## ビルドと確認

```sh
brew install libffi openssl@3 libslirp pkgconf
script/package-macos
(cd build/dist && shasum -a 256 -c SHA256SUMS)
test/package build/dist/*.tar.gz
```

`script/package-macos` は固定リビジョンの Spinel を取得し、標準ライブラリを
組み込んだ Fluxpinel と VM をビルドする。Git のソースアーカイブは Fluxpinel を
含まないため、コミットを直接取得する。手元で繰り返すときは同じリビジョンの
ビルド専用チェックアウトを `SPINEL_DIR` に指定できる。ジョブ数は `JOBS` で指定する
（既定4、VM のビルドは2）。配布物には CLI、ランタイム、VM、管理用の Ruby コード、
サンプル、ロックファイルとライセンスを収める。カーネルと Alpine は利用時に取得する。

`test/package` は空のホームと読み取り専用のインストール先で、リンク経由の起動、
初回ダウンロード、プロビジョニング、コマンド実行、停止と再起動を確認する。
GitHub Actions では配布物の CLI を使ってコンソール、ディスク、共有、通信、管理コマンドも
検証する。生成した Formula の URL だけをローカルのアーカイブに差し替え、一時 tap で
`brew install` と `brew test` に通した後、元の `build/dist` を成果物として保存する。
このワークフローはリリースやタップへの公開を行わない。

## リリース

1. 配布対象のコミットで `spin.toml` と `unspin --version` を照合し、上記のテストを通す。
2. GitHub の同じコミットに対する `v<version>` の Release に、検証した
   `unspin-v<version>-macos-arm64.tar.gz` と `SHA256SUMS` を添付する。
3. そのビルドで生成した `build/dist/unspin.rb` を `udzura/homebrew-tap` の
   `Formula/unspin.rb` として提出する。別ビルドのハッシュを流用しない。
4. タップに反映後、`brew install udzura/tap/unspin` と `brew test udzura/tap/unspin`
   を確認する。更新時は先に各プロジェクトで `unspin halt` を実行する。

アーカイブから直接試す場合は Homebrew の実行時依存関係を用意し、展開先の
`bin` を PATH に追加する。`libexec` は同じ場所に残す。
アーカイブと Homebrew のどちらでも公開するコマンドは `bin/unspin` だけで、
VM は `libexec/bin/unspin-vm` に配置する。ソースから `./setup` でビルドした場合は
従来どおり `build/bin/unspin-vm` を使う。
