# Alpine を起動する

Debian 13.7 arm64 を一時 VM として起動する場合は [Debian の手順](debian-ja.md) を参照。

[配布パッケージ](distribution-ja.md) を使う場合は展開先の `bin` を PATH に追加し、空のディレクトリで `unspin init`、`unspin up`、`unspin console` を実行する。以下のソースビルドは不要。

ソースから試す場合は [README の手順](../README.md#setup) で Spinel、Fluxpinel と `unspin` をビルドする。起動に使うのは `spin` がビルドした VM と `fluxpinel`。

ゲストの設定は Ruby で書く。`unspin up` は作業ディレクトリで `Unfile`、`Unfile.rb`、`unfile.rb` の順に探し、最初に見つかったファイルを読み込む。拡張子のない小文字の `unfile` は対象外。

既存環境ではゲストを停止し、リポジトリのルートで `./script/setup` を再実行する。開発版では Wardite と wardite-unkernel の `main` を参照し、ビルドに使うコミットを [spin.lock](../spin.lock) に記録している。`build/bin/unspin-vm --version` が表示するパッケージバージョンは更新前と同じ場合がある。VM 実行ファイルが変わると、次回の `unspin up` でカーネルを再変換する。

## 付属の例を試す

リポジトリ直下で以下を実行する。初回の `unspin up` でカーネルを自動変換する。

```sh
./script/setup
export PATH="$PWD/exe:$PATH"
cd examples/alpine
cat Unfile
unspin validate
unspin up
unspin exec hostname
unspin console
```

起動前に変換を済ませたい場合は、セットアップ後に任意のディレクトリで `unspin prepare` を実行する。`Unfile` は不要で、ゲストは起動しない。変換には `unspin-vm` に組み込まれた Wardite を使う。

初回の `prepare` または `up` がカーネルと Alpine を取得し、SHA-256 を検証して `~/.unspin/images/` に保存する。従来の `build/images` に検証済みのファイルがあれば再利用する。変換結果は `~/.unspin/cache/<ビルド識別子>/unkernel.wmir` に保存され、すべてのプロジェクトで共有される。保存先は `UNSPIN_HOME` で変更できる。`prepare` と `up` はカーネル、VM 実行ファイル、変換結果の SHA-256 を確認し、変更や欠損があれば作り直す。起動中のゲストに再度 `up` を実行すると、従来どおり状態だけを表示する。

`up` がゲストを起動し、vsock でシェルスクリプトを送る。端末では起動ログの直近5行をシアンで表示する。`NO_COLOR=1 unspin up` で色を消せる。

ゲストを起動するたびに `.unspin/boot.log` を上書きし、起動ログと進捗を色なしのテキストで全行保存する。別の端末から `tail -f .unspin/boot.log` で進捗を追える。すでにゲストが動いているときに `up` を実行してもログは変わらない。

`unspin up --quiet` でもログは保存される。成功時の端末出力は省き、失敗時には診断メッセージと終了コードを返す。スクリプトの出力やコンソールでのやり取りは起動ログに含まれない。

通常の起動では `Hello from vsock!` と `running: alpine-demo (alpine)` が表示されたら準備完了。`console` を実行すると、同じゲストのユーザー `user` のシェルに接続する。パスワードの入力は不要。

```sh
id
uname -srm
cat /home/user/welcome.txt
```

ゲストを動かしたまま手元の端末に戻る方法は2つある。

- ログインシェルで `exit` を実行するか、空のプロンプトで **Ctrl+D** を押すとログアウトする。次に `unspin console` を実行すると、新しいシェルに入る。入れ子の `sh` で `exit` を実行した場合は親シェルに戻る。
- **Ctrl+]** を押すと接続だけ切れる。再接続すると同じシェルで作業を続けられる。

次のコマンドはホスト側で実行する。

```sh
unspin status
unspin provision
unspin halt
unspin status
```

最後に `stopped` と表示される。`stop` でも停止できる。ホスト側の診断ログは `.unspin/host.log` に残る。

## ゲストのリソース使用量を見る

```sh
unspin stats
unspin stats --target web --json
unspin stats --watch
unspin stats --watch --json
```

起動済みのインスタンスを約 1 秒間隔で 2 回計測し、ゲストの CPU 使用率、メモリ使用量と総量、ネットワークとブロック I/O の転送速度、計測プログラムを除いたプロセス数を表示する。初回だけ Spinel 製の計測プログラムを vsock 経由で転送する。ホストがゲストからファイルを読み戻し、元の内容と完全に一致してから実行権限を付ける。ネットワークは無効のままでも使える。

メモリ使用量は Linux の MemTotal と MemAvailable の差で、ホストのメモリ消費量とは異なる。JSON の容量の単位はバイト、転送速度はバイト毎秒。取得できない値は `null`、ループバック以外のインターフェースがない場合は表に `off` と表示する。

`--watch` は直前の計測を再利用し、約 1 秒ごとに表示を更新する。`Ctrl+C` で表示を終了してもゲストは動き続ける。`--watch --json` では 1 行に 1 オブジェクトの JSON を出力する。

## VM ランタイムのメモリ内訳を見る

```sh
unspin memory-inspect
unspin memory-inspect --target web --json
unspin memory-inspect --watch
unspin memory-inspect --target web --watch --json
```

起動済みの VM について、ホスト側のプロセス、ゲスト Linux、Wardite の内訳を並べて表示する。ランタイムとホストの計測後に、ゲストの一般ユーザーで `/bin/cat /proc/meminfo` を 1 回実行する。Unfile の読み込みやゲストへのエージェント転送は行わない。

表示例と各行の意味、対応する JSON キーは [`unspin memory-inspect` の読み方](memory-inspect-ja.md) を参照。

`--watch` は初回の結果をすぐに表示し、以降は約 1 秒ごとに更新する。表が端末に収まれば同じ位置に描画する。`--watch --json` は 1 行に 1 オブジェクトの JSON を出力する。`Ctrl+C` で表示を終了しても VM は動き続ける。

`--json` はインスタンス名 `name` と `kernel`、`host`、`guest`、`kwemu`、`kwwasi` を返す。容量の単位はバイト。カーネルの線形メモリ、MIR バイトコードやメタデータ、WMIR マッピング、ホストが保持するイメージなどが対象になる。WMIR のレコードはマッピングに含まれる。各行には重複があるため合計しない。

表の `Host VM` と JSON の `host.process` は、選択した `unspin-vm` プロセスだけを対象にする。macOS では physical footprint と RSS、Linux では共有ページを按分した PSS と RSS を表示する。Linux で `smaps_rollup` を読めない場合は `status` の `VmRSS` を使い、PSS は `-` になる。対象を特定できない場合、`host.process` は `null` になる。

`Guest Linux` と JSON の `guest` は、`unspin stats` と同じく MemTotal から MemAvailable を引いた使用量と使用率を示す。Linux が予約する領域があるため、MemTotal は線形メモリの容量より小さい場合がある。MemAvailable が不明な場合は総量だけを表示する。読み取りに失敗した場合や 5 秒でタイムアウトした場合は `guest` が `null` になり、他の項目は引き続き確認できる。

既定では kwemu JIT と kwwasi は無効で、表には `off`、JSON には `kwemu.enabled` が `false`、`kwwasi` が `null` と表示される。

## 整数命令の一括実行

unspin では、ゲストカーネルを実行する Wardite のインタプリタで整数命令の一括実行を既定で有効にしている。kwemu JIT と Wardite の MIR JIT はどちらも既定で無効のまま。別プロセスで動く kwwasi ワーカーには Wardite の既定値が適用される。

一括実行を無効にして起動するには `WARDITE_MIR_INTEGER_RUNS=0 unspin up` を使う。起動済みの VM には `WARDITE_MIR_INTEGER_RUNS=0 unspin restart` で反映する。設定はスナップショットには保存されず、復元時も起動時の環境変数に従う。

## kwemu JIT を試す

```ruby
Unspin.configure do |config|
  config.vm.kwemu_jit = true
end
```

kwemu が頻繁に実行する AArch64 命令列を Wasm に変換し、Wardite が実行する。Wardite のネイティブ MIR JIT は無効のまま。コンパイルの負荷もあるため、同じ処理で有効時と無効時を比較する。

テンプレートごとに指定でき、起動中の VM には `unspin restart` で反映する。スナップショットと fork にも設定が引き継がれる。`unspin memory-inspect --json` で `kwemu.enabled`、コンパイル成功回数 `kwemu.compiled`、生成コードの `kwemu.mir_bytecode_bytes` を確認できる。

## kwwasi で WASI コマンドを実行する

信頼できるゲストとコマンドに限り、`config.vm.wasi = true` で有効にする。既定は `false`。ゲストから実行した wasm32-wasi Preview 1 コマンドをホスト側で `unspin-vm --wasi-worker` が実行する。ファイル操作には vsock 経由でゲストの権限とファイルシステムを使う。ネットワークと kwemu JIT は不要。

Zig を用意し、ソース版の `exe` に PATH を通した状態で、リポジトリ直下から [WASI の例](../examples/wasi/Unfile) を試す。ゲストの Alpine のバージョンが表示される。

```sh
cd examples/wasi
zig cc -target wasm32-wasi -mcpu=generic -O2 -s read-line.c -o read-line.wasm
unspin up
unspin cp read-line.wasm :/tmp/read-line.wasm
unspin exec -- chmod +x /tmp/read-line.wasm
unspin exec -- /tmp/read-line.wasm /etc/alpine-release
unspin memory-inspect --json
unspin halt
```

実行後は `kwwasi.workers.last_exit` で終了直前の値を確認できる。設定変更は `unspin restart` で反映する。スナップショットと fork には有効・無効の設定が引き継がれる。実行中の WASI コマンドは復元後に再実行する。

## WASI コマンドの MIR キャッシュを使う

```ruby
Unspin.configure do |config|
  config.vm.wasi = true
  config.vm.wasi_cache = true
end
```

`wasi_cache` は既定で `false`。同じテンプレートで `wasi = true` が必要。Wasm の再転送を省く判断にゲスト側のファイル情報を使うため、ゲストの全プロセスを信頼できるときだけ有効にする。Wasm 本体は管理プロセスのメモリ、コンパイル済みの MIR2 ファイルは VM ごとの一時ディレクトリに保存する。ワーカーは毎回新しく起動する。

上の例の Unfile に `config.vm.wasi_cache = true` を追加して起動し、同じコマンドを 2 回実行する。実行ごとに `unspin memory-inspect --json` を見ると、`kwwasi.workers.last_exit.mir_cache_hit` が初回は `false`、再利用時は `true` になる。ファイル変更直後の約 2 秒間は、Wasm の再転送が発生する場合がある。

スナップショットには設定だけを保存する。再起動、復元、fork の直後は空のキャッシュで始まる。カーネルの起動用に `unspin prepare` が作る `unkernel.wmir` は引き続き再利用できる。

## 全世代 GC の間隔を調整する

ホスト側の Spinel は、既定で GC 16 回ごとに全世代を回収する。
`config.vm.gc_full_interval` には 1〜4096 の整数を指定できる。`0` は自動調整に戻す。
テンプレートごとに設定でき、起動中の VM には `unspin restart` で反映する。

```ruby
Unspin.configure do |config|
  config.vm.gc_full_interval = 8
end
```

一時的に上書きするには、起動時に `SPINEL_GC_FULL_INTERVAL=0 unspin up` のように指定する。
スナップショットや fork には Unfile 側の設定が引き継がれる。

Linux の待機中にもホスト側の全世代 GC を追加したいときは、次のように指定する。

```ruby
Unspin.configure do |config|
  config.vm.idle_gc = true
end
```

既定は `false`。テンプレートごとに設定でき、起動中の VM には `unspin restart` で反映する。
スナップショットや fork でも設定を引き継ぐ。定期 GC はそのまま続く。
起動後に 500 ms 以上操作がなく、次のタイマーまで 45 ms 以上あり、入力や割り込みが
保留されていないときに、アイドル期間ごとに最大 1 回実行する。
全世代 GC を検出してから 5 秒間は見送る。GC 中に届いたリクエストは完了まで待つ場合がある。
`unspin logs --host` の `[host] idle_gc` 行で実行を確認できる。

## 1 つの Unfile で複数の VM を使う

テンプレートは起動時の設定、インスタンスは個別の VM を表す。例えば次の Unfile を用意する。

```ruby
Unspin.configure do |config|
  config.vm.name = "devbox"
  config.vm.template :rails do |vm|
    vm.name = "web"
    vm.provision :shell, inline: "echo ready > /home/user/marker"
  end
  config.vm.template :worker do |vm|
    vm.name = "jobs"
    vm.persistent = false
  end
end
```

```sh
unspin validate
unspin up
unspin up --template rails --name foobar
unspin up --template rails --name other
unspin up --template worker --name queue
unspin ps --json
unspin exec --target foobar -- cat /home/user/marker
unspin halt --target foobar
unspin up --name foobar
unspin rm --target queue
```

名前を省略すると、テンプレートもインスタンスも `default` になる。従来の
`config.vm` への設定は `template :default` と同じ設定に書き込む。
ほかのテンプレートはそれぞれ Alpine の初期設定から始まる。
`vm.name` はゲストのホスト名。テンプレート名とインスタンス名には、
半角英小文字か数字で始まる 1〜63 文字の半角英小文字、数字、`.`、`_`、`-` を使う。

`up --name` は初回起動時のテンプレート名を記憶する。別のテンプレートで起動する場合は
新しい名前を使う。`restart` と `provision` はそのテンプレートを Unfile から読み直す。
`exec` や `sudo` ではゲストのコマンドの前に `--target` を指定する。
環境変数 `UNSPIN_VM` で操作対象を指定できる。`--name` や `--target` が優先される。

`unspin ps` は停止中の VM も含めて一覧表示する。既定の VM のデータは従来どおり
`.unspin/` 直下、ほかの VM は `.unspin/vms/名前/` に置く。ログ、制御ソケット、
ディスク、ロックは独立している。読み取り専用の共有先は複数の VM から参照できる。

macOS では、アクティビティモニタと `ps` にプロジェクトのディレクトリ名と
インスタンス名が `unspin-vm [myapp.foobar]` のように表示される。ゲストのホスト名は変わらない。
アクティビティモニタへの登録に使う Launch Services の非公開 API が利用できない場合も、
VM は起動し、`ps` には名前が表示される。両方の表示を無効にするには
起動時に `UNSPIN_ACTIVITY_MONITOR_NAMES=0` を指定する。起動中の VM に反映するには
`UNSPIN_ACTIVITY_MONITOR_NAMES=0 unspin restart --target foobar` を実行する。

## プロビジョニング結果を新しい VM で再利用する

`unspin up --fast-provision` で、プロジェクト内の保存を自動で作成・再利用する。
上の `rails` テンプレートで試す場合は未使用の名前を 2 つ用意する。

```sh
unspin up --fast-provision --template rails --name fast-a
unspin up --fast-provision --template rails --name fast-b --quiet
unspin logs --target fast-b
unspin exec --target fast-b -- cat /home/user/marker
unspin ps --json
unspin halt --target fast-a
unspin halt --target fast-b
```

初回は一時 VM でスクリプトを実行し、書き込みを同期して保存する。一時 VM の
終了後に検証し、初回もその保存から復帰する。入力が同じなら 2 台目から構築を
省ける。同時に起動しても構築は 1 回だけ。各 VM のディスクとメモリは独立する。
固定ポートと自動ポートは復帰先で割り当てる。並列起動には `host: :auto` が便利。

`ps --json` の `from` に `cache/<キーの先頭部分>`、`logs` に利用結果と変更理由が
残る。VM 本体、イメージ、テンプレート、ホスト名、デバイス、ネットワーク、
実行設定、スクリプトの内容・順序・実行ユーザーを照合する。間接的な依存は
テンプレート内で `vm.provision_cache.inputs = ["Gemfile.lock"]` のように指定する。
ファイルのパスと内容を比較する。ゲストから読むには別途 `share` が必要。
環境変数、共有ディレクトリ内の全ファイル、配布元の更新を自動では追跡できない。
毎回スクリプトを実行したい場合は新しい名前で通常の `up` を使う。

稼働中の名前なら状態を表示する。停止済みの VM には再展開しない。
`unspin up --name fast-a` で保存済みの設定と専用ディスクを使って起動する。
このときスクリプトは再実行しない。`persistent = false` で停止すると
RAM 上の変更は失われる。

自動保存先は `.unspin/provision-cache/v1/` で、名前付きの保存やカーネルの
キャッシュとは別に管理する。保存の破損や不正な権限を検出すると起動を中止する。
メモリやディスクに認証情報が残ったり、処理中のジョブが複製されたりするため、
安全に再利用できる構成に限って使い、保存先を非公開に保つ。

## 起動中の VM がない状態から保存する

上の `rails` テンプレートで一度だけプロビジョニングし、その状態から独立した
2 台を起動できる。保存名と VM 名には未使用の名前を指定する。

```sh
unspin provision --snapshot rails-ready --template rails
unspin fork rails-ready --name worker-a
unspin fork rails-ready --name worker-b
unspin exec --target worker-a -- cat /home/user/marker
unspin halt --target worker-a
unspin halt --target worker-b
```

`--template` を省略すると `default` を使う。構築中はテンプレートの NIC 設定を使い、
ホスト側の転送ポートは開かない。一時 VM のディスクは既存 VM と共有しない。
書き込みを同期して保存し、一時 VM の終了後に検証が済むと `snapshots --long` に
保存元 `provision` として表示される。既存の保存は上書きしない。
スクリプトが失敗した場合はその終了コードを返し、同じ名前で再試行できる。

`--snapshot` は `UNSPIN_VM` を参照せず、`--target` と併用できない。
稼働中の VM にスクリプトを再適用する場合は `unspin provision --target NAME` を使う。
メモリやディスクに認証情報が残る可能性があるため、保存内容の取り扱いに注意する。

## 名前付き VM を保存して同じプロジェクトで分岐する

スナップショットはプロジェクト全体で共有する。既定の VM でも保存名は省略できない。
上記の `rails` テンプレートを使い、未使用のインスタンス名と保存名で試せる。

```sh
unspin up --template rails --name builder
unspin exec --target builder -- sh -c 'echo original > /dev/shm/key; sync'
unspin snapshot ready --target builder
unspin snapshots --long
unspin destroy --target builder --force
unspin fork ready --name agent-a
unspin fork ready --name agent-b
unspin exec --target agent-a -- sh -c 'echo edited > /dev/shm/key'
unspin exec --target agent-b -- cat /dev/shm/key  # original
unspin restore ready --target agent-a
unspin exec --target agent-a -- cat /dev/shm/key  # original
unspin ps
unspin halt --target agent-a
unspin halt --target agent-b
```

`fork ready --name 名前` は新しい VM を作る。停止中を含め、使用中の名前は拒否する。
`fork ready` は `default` が空いていれば使う。新しい Unfile は作らない。
転送先のゲストポートごとにホスト側の空きポートを割り当てる。転送規則を置き換えるには
`--forward ホスト側:ゲスト側` を必要な数だけ指定する。分岐後に復元しても、その VM の転送規則を使う。

分岐後は保存元の VM、テンプレート、スナップショットを削除してもよい。
`up --name 名前` と `restart --target 名前` は分岐時の設定と専用ディスクを使って
新規起動し、プロビジョニングを省く。明示的に `provision` すると現在の Unfile から
テンプレートを読み直す。

`snapshots` は端末で保存名、保存元、テンプレート、合計バイト数を表示する。
パイプでは従来どおり名前だけを出力する。`--long` で表、`--json` で JSON を取得できる。
`size_bytes` は管理情報、メモリ、ディスクの各ファイルの合計サイズ。

## 既定の VM を保存して復元する

```sh
unspin up
unspin exec sh -c 'echo original > /dev/shm/key'
unspin snapshot baseline
unspin snapshots
unspin exec sh -c 'echo changed > /dev/shm/key'
unspin restore baseline
unspin exec cat /dev/shm/key  # original
```

保存時にカーネルがタスクを一時停止し、保存後はそのまま動作を続ける。
一時停止できないタスクや処理中の I/O があれば、処理が落ち着いてから再試行する。
名前は英数字で始まる 1〜64 文字の半角英数字と `.`、`_`、`-`。同名の保存は拒否する。

**復元すると保存後の変更は永続ディスクも含めて失われる。**
必要なら先に別名で保存する。起動中でも停止中でも復元できる。
新しい保存データには起動時のデバイス設定と転送規則を記録する。
復元や分岐では Unfile の再評価もプロビジョニングも行わない。
保存した設定に従い、ネットワークや既存のホスト共有へのアクセスも再開するため、
信頼できる保存データだけを使う。保存元情報がない旧形式は従来どおり一致する Unfile が必要。
既存 VM への復元は同じテンプレートの VM に限る。通常の VM は次回の新規起動で
テンプレートを読み直す。保存データのチェックサムや設定が一致しなければ
停止前に失敗する。ゲストがコマンドに応答してからディスクを入れ替える。
起動に失敗すると VM が停止したままになる場合がある。

同じシェル、プロセス、メモリ、ゲストの待ち受けソケットを復元する。
`unspin exec` の処理中も別の端末から保存できる。入力の転送が完了していれば、
復元先でも同じコマンドが動き続ける。元の端末には元の VM の出力と終了コードだけが届く。
分岐先で使う結果はゲスト内のファイルに書き出す。
両端がゲスト内にあるループバック TCP と Unix ドメインソケットは接続したまま復元できる。
外部接続やホスト側のクライアントは接続し直す。共有ディレクトリは同じ実体が必要で、
ホストのファイル内容は巻き戻らない。

`.unspin/snapshots/名前/` に管理情報、メモリ、永続化時はディスクの使用領域も保存する。
秘密情報を含み得るため公開せず、信頼できる保存データだけを使う。
`halt` や `destroy` 後も再利用できる。不要になったら `unspin snapshot --delete baseline` で削除する。

## 別プロジェクトに分岐する

保存元のプロジェクトで実行する。保存元の VM を削除した後も分岐できる。
作成先にはまだ存在しないディレクトリを指定する。

```sh
unspin fork baseline agent-1
unspin fork baseline agent-2
(cd agent-1 && unspin exec sh -c 'echo one > /dev/shm/key')
(cd agent-2 && unspin exec cat /dev/shm/key)  # original
(cd agent-1 && unspin halt)
(cd agent-2 && unspin halt)
```

各ディレクトリに独立した Unfile、管理ソケット、書き込み領域を作る。
ホスト名や boot ID は保存時と同じ。起動後に元の保存データを削除しても動作する。
各ディレクトリで `snapshot`、`restore`、`destroy` も使える。
`halt` の後の `up` は各プロジェクトのディスクから新規起動する。

読み取り専用の共有先があれば、生成する Unfile に同じホストの絶対パスを記録する。
プロビジョニングと元の転送ポートは引き継がない。ネットワーク有効時は
`unspin fork baseline agent-3 --forward 18081:9000` のように転送を指定できる。
複数設定する場合は `--forward` を繰り返す。起動失敗時は作成先の `.unspin/host.log` を確認する。

## パイプ入力とゲストの root 権限

```sh
printf 'hello\n' | unspin exec -i cat
unspin exec --user root id -u
unspin sudo id -u
unspin sudo -i sh -eu < setup.sh
```

`-i` 指定時は入力を EOF まで読み込んでから転送する。対話操作には
`console` を使う。`--user` にはゲストのユーザー名または UID を指定する。
`sudo` は `exec --user root` の別名で、ホストの権限は変わらない。

## ログと診断

停止中でも `unspin logs` で直近の起動ログを、`unspin logs --host` で
管理プロセスの診断ログを確認できる。`unspin doctor` は Unfile を評価せずに
インストールとキャッシュをオフラインで確認する。取得前のイメージは案内のみで、
破損時はエラーになる。`unspin prepare` で再取得・再生成できる。

## 再起動と削除

`unspin restart` で Unfile を読み直し、ディスクを保持して再起動する。
設定が無効なら停止前にエラーになる。停止中はそのまま起動できる。

`unspin halt` で停止した VM は再起動できるように `unspin ps` の一覧に残る。
不要になったら `unspin rm --target 名前` で削除すると、一覧から消えて同じ名前を再利用できる。
`rm`、`delete`、`destroy` は同じ動作をする。起動中なら停止し、指定した VM の
永続ディスク、ログ、登録情報を削除する。

必要なデータは先に退避する。確認時に `yes` と入力する。自動実行では明示的に
`--force` を指定する。Unfile は評価せず、スナップショット、共有キャッシュ、他のファイルは残る。

## ネットワークを有効にする

既定では無効。信頼できるプロジェクトの `Unspin.configure` 内で
`config.vm.network :enabled` を指定し、起動し直すとゲストから IPv4 で通信できる。
ホストが接続できるネットワークにゲストからも接続できる。ホストのループバックへの
別名は無効。ソース版は `brew install libslirp pkgconf` の後に
`./script/build-network` でヘルパーを用意する。

旧記法の `network = true` は `network :enabled` に、`network = false` は
`network :disabled` または指定の省略に変更し、`unspin validate` で確認する。
既存の snapshot と fork は保存済みの設定を引き継ぐ。元の Unfile を必要とする
古い snapshot は、復元前にその Unfile も更新する。
`:enabled` はブロックを受け取れる。NIC 名と MTU の変更は未対応。

### セットアップ時だけ通信先を追加する

```ruby
Unspin.configure do |config|
  config.vm.network :restricted do |net|
    net.allow "api.github.com", port: 443
    net.on_setup do |setup|
      setup.deny "api.github.com", port: 443
      setup.allow "rubygems.org", port: 443
      setup.allow "index.rubygems.org", port: 443
    end
    net.allow "github.com", port: 443
  end
end
```

`unspin validate` の後、未使用の名前で `unspin up --fast-provision --name worker` を実行する。
初回の一時 VM は `github.com` と RubyGems の 2 ホストに TCP 443 で接続できる。
復帰した `worker` は初回もキャッシュ利用時も `github.com` と `api.github.com` のみ許可される。

- `on_setup` はトップレベル全体を継承する。後から書いたルールも対象で、同じホスト名と
  TCP ポートなら `deny` が優先される。ホスト名は大文字小文字を区別せず完全一致で指定する。
- セットアップ中も通常実行時も libslirp を使う。開発版の `via :vsock` は削除し、
  通常実行用に vsock を保存した snapshot とインスタンスは作り直す。
  既存の `via :slirp` は省略できる。DNS の中継には引き続き vsock を使う。
- `on_setup` を省略すると両フェーズの設定が同じになる。いずれかの実効設定を変えると
  キャッシュキーが変わる。
- `on_setup` を使うのは `provision --snapshot NAME` とキャッシュ作成時の一時 VM だけ。
  通常の `up` は provision 中も通常権限で動き、`provision --target NAME` は起動中の
  権限を維持する。`fork` と `restore` は保存済みの通常権限を使う。
- ゲストの DNS は `127.0.0.53` で仮想 IPv4 を返す。ホストは接続ごとに宛先を確認し、
  プライベート IP などを拒否する。HTTP Host や TLS の SNI は検査しない。
  リダイレクト先は別途許可する。保存時に中継中の接続は切れるので再接続する。

### ホストからゲストに接続する

外向き通信を許可せずに TCP サービスを公開するには `config.vm.network :restricted` に加えて
`config.vm.forward guest: 3000, host: 8080` と書く。ゲストで
`0.0.0.0:3000` に待ち受けると、ホストの `127.0.0.1:8080` から接続できる。
`forward` は `:enabled` または `:restricted` で使える。
一時 VM はホストのポートを確保しない。
固定のホスト側ポートは重複させずに複数指定できる。

同じテンプレートを並列起動する場合は `vm.forward guest: 3000, host: :auto`
と書く。各 VM の起動時にホストの空きポートを割り当てる。
`unspin status --target foobar` や `unspin ps --json` で確認できる。
JSON の `ports` には `[ホスト側, ゲスト側]` の組を並べる。
再起動や復元で自動割り当てのポートが変わる場合がある。

### TCP の待ち受けを調べる

```sh
unspin ports
unspin ports --target foobar --json
```

起動中の VM で確定した転送ポートと、ゲストの IPv4 TCP 待ち受けを照合する。
`stats` と同じエージェントを使い、Unfile の読み込みやサービスへの接続は行わない。

| 表示 | 意味 |
| --- | --- |
| `LISTEN` | 転送先のアドレスまたは全アドレスで待ち受け中。アプリの応答までは確認しない。 |
| `LOOPBACK ONLY` | ゲストのループバック限定。転送を受けるにはゲストの Ethernet アドレスか `0.0.0.0` で待ち受ける。 |
| `NOT LISTENING` | 転送先ポートに待ち受けがない。 |
| `ADDRESS MISMATCH` | 転送先と異なるアドレスで待ち受けている。 |

転送設定のないポートも `HOST` が `-` の行に表示する。その場合の `LISTEN` は
ループバック以外の待ち受けがあることを示す。ネットワーク無効時にも確認できる。

## ディレクトリを読み取り専用で共有する

`config.vm.share "./src", "/mnt/host", readonly: true` と書くと、起動時の
プロビジョニング前にホストの `src` がゲストから読める。1つのディレクトリに
対応し、マウント先は省略すると `/mnt/host` になる。隠しファイルも読めるため
認証情報や `.unspin` を含まないディレクトリを選ぶ。ネットワーク設定は不要。

ファイルをコピーする場合は共有設定も不要。`unspin cp ./hello.rb :/home/user/hello.rb`
で送り、`unspin cp :/home/user/result.txt ./result.txt` で取り出す。
両方ともファイル名まで指定する。内容をメモリに読み込み、成功時に宛先を置き換える。

## 自分の Unfile を書く

新しいディレクトリで `unspin init` を実行すると、[サンプル](../examples/alpine/Unfile) をコピーできる。`Unfile` の Ruby コードは `validate` 時もホストで実行されるので、信頼できるものだけを使う。

```ruby
Unspin.configure do |config|
  config.vm.name = "my-alpine"
  config.vm.image = "alpine"
  config.vm.persistent = true
  config.vm.provision :shell, inline: "echo booted > /etc/myapp"
  config.vm.provision :shell, path: "setup.sh", privileged: false, timeout: 1200
end
```

この例では `Unfile` と同じディレクトリに `setup.sh` を用意する。プロビジョナーは毎回の起動時に記述順にゲストの `/bin/sh -eu -s` で実行される。既定は root、`privileged: false` の場合は一般ユーザー。起動中にスクリプトを直したら `unspin provision` で再実行できる。初回起動中にスクリプトが失敗した場合は停止し、終了コードを返す。

待ち時間はプロビジョナーごとに既定で600秒（10分）。`inline:` と `path:` のどちらでも
`timeout:` に正の整数を秒単位で指定できる。上の例では `setup.sh` だけが20分になる。
スナップショット作成時と再実行時も同じ設定が適用される。タイムアウトすると該当する
ステップを表示し、以降の処理を実行せず終了コード124を返す。待ち時間だけの変更では
作成済みの provision キャッシュは無効にならない。`unspin exec` の待ち時間は変わらない。

`persistent` は既定で `true`。`/home/user` 以下は既定の VM では `.unspin/data.ext4` に保存される。このディレクトリは Git に含めず、移動する前に必ずゲストを停止する。ゲストのネットワークや SSH の設定は不要。

## AI エージェントから使う

[unspin スキル](../skills/unspin/SKILL.md) を使うと、ゲスト内でのテストや結果の回収、スナップショットからの VM の分岐をエージェントに頼める。利用するプロジェクトのディレクトリで次のコマンドを実行する。

```sh
unspin install-skill
```

カレントディレクトリの `.agents/skills/unspin/`（Codex）と `.claude/skills/unspin/`（Claude Code）にスキル一式をコピーする。

実行ユーザーの全プロジェクトで使う場合は、任意のディレクトリで次のコマンドを実行する。ホームの `~/.agents/skills/unspin/` と `~/.claude/skills/unspin/` に導入する。

```sh
unspin install-skill --global
```

どちらの場合も `--agent codex` または `--agent claude-code` を付けると片方だけに導入できる。例えば `unspin install-skill --global --agent codex` は実行ユーザーの Codex 用だけに導入する。

配布版にはスキルを同梱している。Node.js やネット接続は不要で、Unfile の評価や VM の起動も行わない。同じ内容なら再実行しても変更しない。異なる内容やシンボリックリンクがある場合は上書きせずに停止する。更新時は既存のスキルを確認して退避しておく。

古い CLI で `install-skill` が使えない場合は、手元にこのリポジトリを用意し、次の `/path/to/unspin` をそのパスに置き換えて実行する。

```sh
npx skills add /path/to/unspin --skill unspin --agent codex claude-code
```

`unspin --help` に `--name` と `--target` があれば、信頼できる Unfile があるプロジェクトで、例えば Codex に次のように依頼できる。

> $unspin で新しい VM を 1 台起動し、Alpine のバージョンを確認して、今回起動した VM だけを停止して。
