# Alpine を起動する

[README の手順](../README.md#setup) で Spinel、Fluxpinel と `unspin` をビルドする。起動に使うのは `spin` がビルドした VM と `fluxpinel`。ゲストの設定は、作業ディレクトリの `Unfile` に Ruby で書く。

## 付属の例を試す

リポジトリ直下で以下を実行する。

```sh
./setup
export PATH="$PWD:$PATH"
cd examples/alpine
cat Unfile
unspin validate
unspin up
unspin exec hostname
unspin console
```

`up` がゲストを起動し、vsock でシェルスクリプトを送る。端末では起動ログの直近5行が更新される。全行を保存するには、起動時に `unspin up 2>boot.log` とする。スクリプトの標準出力と起動結果は端末に残る。`unspin up --quiet` は成功時の出力を省き、失敗時には診断メッセージと終了コードを返す。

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

## 自分の Unfile を書く

新しいディレクトリで `unspin init` を実行すると、[サンプル](../examples/alpine/Unfile) をコピーできる。`Unfile` の Ruby コードは `validate` 時もホストで実行されるので、信頼できるものだけを使う。

```ruby
Unspin.configure do |config|
  config.vm.name = "my-alpine"
  config.vm.image = "alpine"
  config.vm.persistent = true
  config.vm.provision :shell, inline: "echo booted > /etc/myapp"
  config.vm.provision :shell, path: "setup.sh", privileged: false
end
```

この例では `Unfile` と同じディレクトリに `setup.sh` を用意する。プロビジョナーは毎回の起動時に記述順にゲストの `/bin/sh -eu -s` で実行される。既定は root、`privileged: false` の場合は一般ユーザー。起動中にスクリプトを直したら `unspin provision` で再実行できる。初回起動中にスクリプトが失敗した場合は停止し、終了コードを返す。

`persistent` は既定で `true`。`/home/user` 以下はプロジェクトごとの `.unspin/data.ext4` に保存される。このディレクトリは Git に含めず、移動する前に必ずゲストを停止する。ゲストのネットワークや SSH の設定は不要。
