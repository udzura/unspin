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

`up` がゲストを起動し、vsock でシェルスクリプトを送る。`Hello from vsock!` と表示されたら準備完了。`console` を実行すると、同じゲストのユーザー `user` のシェルに接続する。パスワードの入力は不要。

```sh
id
uname -srm
cat /home/user/welcome.txt
```

**Ctrl+]** を押すとゲストを動かしたまま手元の端末に戻れる。次のコマンドはホスト側で実行する。

```sh
unspin status
unspin provision
unspin halt
unspin status
```

最後に `stopped` と表示される。`stop` でも停止できる。起動中のログは `.unspin/host.log` に残る。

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
