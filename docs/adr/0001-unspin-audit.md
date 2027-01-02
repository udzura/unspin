# ADR 0001 — Audit VM activity with `unspin audit`

**Proposed** · 未実装 · v0.4.0 を基準に検討 · [実装計画](0001-unspin-audit-plan.md)

## 背景と提案

`unspin exec -- sh -c './check'` が失敗した。ホストは何を依頼したか。ゲストは何を実行できたか。どこへ接続しようとしたか。この三つの問いに、観測できた範囲を示して答えたい。

**ホストで起動ごとに記録し、ゲスト内の実行履歴は独立した機能として追加する。** まず標準カーネルのまま、停止後にも要求と結果を読めるようにする。次に仮想 NIC と制限ネットワークの中継点を加える。短命な子や失敗した実行は `/proc` の定期走査で逃すため、ゲストのカーネルで別に観測する。通信の遮断や改ざん防止は扱わない。

## 利用例（提案）

通常ネットワーク（`:enabled`）の VM でホスト側の記録を有効にした場合の例。表示は架空の抜粋。

```sh
unspin up --name web --audit=names
unspin exec --target web -- sh -c './check'
unspin audit --target web
```

```text
web  boot=b7  14:32:00–14:33:00 UTC
commands=on  network=enabled  dns.udp53=0  guest.exec=unobserved  lost=0
14:32:10  REQUEST  r42  program=sh
14:32:11  TCP SYN  tx   10.0.2.15:41000 -> 192.0.2.8:443
14:32:12  RESULT   r42  exit=1
```

同じ `r42` の行だけがこの依頼に対応する。どのプロセスが SYN を送ったかはわからない。`dns.udp53=0` は観測した区間内で該当なし、`guest.exec=unobserved` は観測していないことを表す。欠落時は対象・区間と既知の件数を示す。異常終了で末尾を確定できなければ `lost=unknown` とする。

監査は既定で無効。起動ごとに有効化し、稼働中の VM への後付けはしない。

- `--audit` は要求したコマンド名と DNS 名を起動ごとの仮名で記録する。`--audit=names` を選ぶと、要求したコマンドの basename と DNS 名を残す。
- ゲスト監査の導入後は `--audit` に `--audit-exec` を加えると、実行の試行と結果を名前なしで記録する。`--audit-exec=names` を明示したときだけ、スクリプトの実行なら `EXEC a8 target=check image=busybox` のように対象と切替先のファイル名を分ける。コマンド名や DNS 名にも秘密が含まれ得る。

## ホストで記録する範囲

[現行の実行経路](https://github.com/udzura/unspin/blob/817314c2139f3c0b0b2eaa4499cf94f6459deb43/lib/unspin/server.rb#L205-L246) と [ネットワーク設定](https://github.com/udzura/unspin/blob/817314c2139f3c0b0b2eaa4499cf94f6459deb43/lib/unspin/vm.rb#L73-L84) をもとに、次の観測点を選ぶ。

| 観測点 | 記録する事実 | 限界 |
| --- | --- | --- |
| コントローラー | 要求 ID、agent / kwtty の別、直接の子の終了値・シグナル、受付拒否。送信後に結果を失えば不明 | シェル内部の処理や子孫の成否はわからない。console は接続と切断のみ |
| 仮想 NIC | 方向、両端の IPv4 アドレス、プロトコル、取得できたポート。TCP の SYN と 3 ウェイハンドシェイクを区別。UDP は集計 | 上流の接続成功や PID は不明。既定の `:disabled` では NIC なし |
| 通常の DNS | 平文 UDP/53 の質問名・型と、応答コード・回答を別に記録 | 応答未観測は NXDOMAIN にしない。キャッシュ、hosts、暗号化 DNS は対象外 |
| `:restricted` の中継 | [FakeDNS](https://github.com/udzura/wardite-unkernel/blob/eb0268c889ef4268b8aba72a0badce2e1af22e54/lib/wardite/unkernel/fake_dns.rb#L38-L81) の質問・合成応答と [TCPProxy](https://github.com/udzura/wardite-unkernel/blob/eb0268c889ef4268b8aba72a0badce2e1af22e54/lib/wardite/unkernel/tcp_proxy.rb#L23-L35) の上流解決・検証拒否・接続結果 | DNS は vsock 経由。仮想 IP と上流 IP を分ける。プロキシ未到達の理由は不明 |

## ゲストでの実行をどう確かめるか

単一 CPU の [`ebpf` カーネル](https://github.com/udzura/unspin-images/blob/07cac6e129012736f2be3ed56dcf5b6b406fbe30/kernel/bpf/wasm_raw_tp.c#L170-L181) は `sched_process_exec` の raw tracepoint で実行イメージの切替成功を観測できる。試行と失敗には `sys_enter` と `sys_exit` の照合が要る。記録はゲスト内のリングバッファから vsock で取り出す案がある。装着前の実行は追えない。[通常版と SMP 版](https://github.com/udzura/unspin/blob/817314c2139f3c0b0b2eaa4499cf94f6459deb43/README.md#L91-L99) には同じフックがない。

標準の配布物を維持し、単一 CPU と SMP で監査用ビルドを別々に試す。小さな Linux パッチから専用 Wasm import でホストに渡せば、ゲストの収集プロセスに依存せずに済む。以下は [対象の Linux](https://github.com/pithings/unkernel/blob/8c60aa603a3e57e385b2abc7217702faf9a6cf81/kernel/build.sh#L114-L118) に対する未検証の案。

1. [`execve` / `execveat` の入口](https://github.com/gregkh/linux/blob/5c986616994475d0e5f56f22dfddd2fadcd2c07b/fs/exec.c#L2035-L2054) で名前のコピー前に試行 ID を付ける。コピーできた場合に相対パスと空名の FD 実行を区別する。syscall 本体に届く前の拒否は対象外。
2. [`trace_sched_process_exec` の直後](https://github.com/gregkh/linux/blob/5c986616994475d0e5f56f22dfddd2fadcd2c07b/fs/exec.c#L1839-L1843)、`ptrace_event` の前で切替成功を記録する。デバッガが停止させても記録が遅れず、TID が変わっても同じ試行 ID で追える。
3. 失敗時は syscall の戻りで errno を記録し、カーネル内部の再試行と区別する。[`AT_EXECVE_CHECK`](https://github.com/gregkh/linux/blob/5c986616994475d0e5f56f22dfddd2fadcd2c07b/fs/exec.c#L1863-L1872) は 0 を返しても検査のみ。成功、失敗、検査のいずれか一つを終端とし、欠けた結果は推定しない。

切替成功とプログラムの終了値は別に扱う。シェルや子プロセスが外部プログラムを exec するたびに別の試行になる。単純な shebang はインタプリタへの切替 1 件。シェル組み込みや fork だけの子には追加の exec がない。

## 保存と影響

- キューに入れる前に許可した項目だけで記録を組み立てる。引数列、環境変数、パス全体、入出力、通信本文、例外文は収集しない。IP や時刻も機微情報として扱う。
- ホストのインスタンス別ディレクトリに `audit.jsonl`（0600）を容量制限付きで保存する。各行に起動 ID、記録順、ホスト時刻、観測点を付ける。停止後も残し、`destroy` で削除する。ゲストへの共有範囲と重なる保存先は拒否する。
- 上限付きキューから別スレッドで書き出し、満杯でも VM を待たせない。開始時に保存できなければ起動を断り、稼働中の欠落は `status` とログで知らせる。ホストやゲストカーネル自体の改変には耐えられない。
- `restore` と `fork` には新しい起動 ID を割り当てる。ログと鍵はスナップショットに入れず、記録設定と未完了の対応関係は引き継がない。監査用カーネルを選ぶ場合は、同じプロファイル名でも [既存 VM の停止前](https://github.com/udzura/unspin/blob/817314c2139f3c0b0b2eaa4499cf94f6459deb43/lib/unspin/cli.rb#L511-L519) に Wasm のダイジェスト、import の ABI、保存したメモリとの互換性を検査する。不一致なら続行しない。

## 未決事項

実測をもとに保持容量と監査用カーネルの配布可否を決める。依頼と exec を pidfd で照合できるか、接続元をソケット単位で追えるかは [独立した実験](0001-unspin-audit-plan.md) とする。時刻、PID、IP の一致だけで関連付けない。
