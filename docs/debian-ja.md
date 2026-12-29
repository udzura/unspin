# Debian を unkernel のルートで起動する

Phase A では、公式 `debian:trixie-slim` の arm64 版のうち、固定した Debian 13.7 の 1 層を使う。
`unspin up` が起動する VM の `/` に Debian のユーザーランドが見える。
VM は unkernel のカーネルと起動処理を使う。コンテナランタイムの導入や Docker デーモンの起動は不要。

## 手元で確認する

このツリーの [セットアップ](../README.md#setup) を済ませたシェルで、リポジトリのルートから実行する。
既存の unspin と同じバージョン表示でも、起動ファイルとコントローラーの組み合わせが異なることがある。
以下はこのツリーの `exe/unspin` を使う。

```sh
# macOS では Command Line Tools と Python 3.9 以降も必要
brew install autoconf automake libtool pkgconf
export UNSPIN_HOME="$(mktemp -d)"
./examples/debian/prepare
./examples/debian/verify
```

`prepare` はホスト側で erofs-utils と Debian レイヤーを取得し、SHA-256 を検証する。
`verify` は一時ディレクトリに [Unfile](../examples/debian/Unfile) をコピーする。
初回は unkernel.wasm を取得してカーネルをコンパイルする。Debian 用のキャッシュには alpine.erofs を取得しない。
ホスト側のセットアップでは Alpine 用の CA アーカイブも作る。
`unspin prepare` は引き続き組み込み Alpine 用のコマンド。

成功時には `Debian 13.7 (arm64)`、`resident unspin-agent UID -> 1000`、
最後に `Debian cold boot, resident agent, builder, restore and shutdown OK` が出る。
一時プロジェクトは削除され、再利用可能なイメージは `$UNSPIN_HOME` に残る。
[手動で操作する例とローカル入力の指定](../examples/debian/README.md) も参照。

## Unfile の範囲

```ruby
Unspin.configure do |config|
  config.vm.image = "debian-trixie-slim"
  config.vm.persistent = false
  config.vm.network :disabled
end
```

`image` は検証済みディスク 1 種を選ぶための固定名。タグを解決する API はまだない。
ゲストのネットワーク、共有、データディスク、WASI、`--fast-provision` はこのプロファイルでは使えない。
`apt` による外部からの取得もできない。書き込みはメモリ上にあり、通常の停止と再起動で消える。
`provision --snapshot` と `restore` で明示的に保存、復元することはできる。
OCI のレジストリ認証、複数レイヤーの合成や whiteout、他の CPU 向けの変換、Entrypoint や Cmd の自動実行は対象外。

## 起動時にどのファイルが見えるか

```text
unkernel.wasm + distro.cpio      Debian EROFS (kwroot, /dev/wda)
        /kw/layer                         /kw/distro
            └────────── lowerdir ────────────┘
                           + tmpfs upper
                           ↓
                       overlay /
```

- [変換処理](../examples/debian/rootfs.py) は tar 内で既存の `/bin -> usr/bin` と dash を保つ。
  `/etc/passwd` と `/etc/group` に user を追加し、`/home/user`、`/data`、`/usr/lib/kw-distro`、
  `/usr/lib/kw-image` を用意する。ID や予約パスの衝突は変換エラーになる。
- [共通の起動ファイル](https://github.com/udzura/unspin-images/pull/10) は
  `/usr/local/sbin/kw-init`、`/etc/inittab`、`/usr/local/sbin/poweroff`。
  kw-init が unkernel の BusyBox init に制御を渡し、kwbox がコンソールと kwtty を提供する。
  シリアルログインは下層の BusyBox sh を使い、provision は Debian の `/bin/sh` を使う。
- [カーネル準備](../lib/unspin/vm.rb) は VM バイナリ、カーネル、選択した起動アーカイブのダイジェストから
  WMIR の保存先を決める。ディスクの同一性は別途検証する。Alpine の CA とキャッシュキーは従来どおり。
- [Guest](../lib/unspin/guest.rb) は通常起動と準備用 VM で同じ [検査](../lib/unspin/debian.rb) を渡す。
  セッションは kwtty の応答後に `/run/kw-base` の name、image、upper、dev、fstype、
  `/proc/mounts` の読み取り専用の下層と overlay、PID 1、既定ユーザーの UID を照合する。
  これは起動の取り違えを検出する仕組み。信頼できない任意のイメージを受け入れるための認証には使えない。
- [スナップショット](../lib/unspin/snapshots.rb) は guest 名 `distro` と
  カーネル、起動アーカイブ、ディスクのダイジェストを記録する。復元時にもルート検査を繰り返す。

## 実装の順序と検証

| Step | 変更 | 確認方法 |
| --- | --- | --- |
| 01 [#62](https://github.com/udzura/unspin/pull/62) | 通常起動と builder でディスクを指定 | `ruby test/guest.rb` で既定値と空白を含むパス |
| 02 [#63](https://github.com/udzura/unspin/pull/63) | カーネルとディスクの取得を分離 | `ruby test/prepare.rb` で 2 枚のディスクと 1 回のコンパイル |
| 03 [#64](https://github.com/udzura/unspin/pull/64) | unspin-images の起動ファイルを固定 | アーカイブ更新と破損、`test/diagnostics`、`test/package` |
| 04 [#65](https://github.com/udzura/unspin/pull/65) | Debian の固定レイヤーを EROFS に変換 | `python3 test/debian_rootfs.py` で衝突とシェル、入力を指定すると実ディスクを 2 回生成 |
| 05 [#66](https://github.com/udzura/unspin/pull/66) | [wardite-unkernel #48](https://github.com/udzura/wardite-unkernel/pull/48) の検査を接続 | `script/test-unit` を依存先で実行し、起動と復元の順序を確認 |
| 06 | Unfile、通常起動と準備用 VM | `examples/debian/prepare` 後に `test/oci-boot` |

macOS arm64 のローカル試験では、Python 3.9、3.11、3.15 で生成したディスクはすべて
101,261,312 バイト、SHA-256 は `813a24fed9648498e620830757b5729ed2e02639c6dd082da1e433ee899a058c` だった。
`fsck.erofs`、Debian 13.7 と dpkg の arm64、provision したファイル、agent への直接要求による UID 1000、
停止、準備用 VM のスナップショット復元後のファイルを確認した。
[統合テスト](../test/oci-boot) は空のディスクを渡して救済シェルに入る場合も再現する。
通常起動、準備用 VM ともにホスト名設定前に停止し、provision の実行は 0 回だった。

## 失敗したとき

- `missing or invalid Debian disk` が出たら、同じ `UNSPIN_HOME` で `examples/debian/prepare` を実行する。
  アーカイブが壊れている場合は `script/build-agent` を実行するか、対応するパッケージを再展開する。
- `Debian root check failed` の場合、`why=` と `unspin logs`、`unspin logs --host` を確認する。
  例として `no disk labelled kwroot` はラベルのないディスクで再現できる。
  正常な一時 VM の `why=no data disk` は `upper=tmpfs` を選んだ理由を表す。
- 使用する erofs-utils を変更して出力のハッシュが合わない場合は、`MKFS_EROFS` を外して同梱手順でビルドし直す。
  入力や変換仕様の更新時は `rootfs.py` の世代、出力ハッシュと `lib/unspin/debian.rb` の定数を一緒に確認する。
