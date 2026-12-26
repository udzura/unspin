# `unspin memory-inspect` の読み方

VM 1 台がホストにどれだけ負担をかけているかを知るには、`Host VM` の **Physical footprint**（macOS）または **PSS**（Linux）を見る。ゲストで新たに使えるメモリの目安は `Guest Linux` の **Available** でわかる。

## 同じ VM を 3 つの視点から見る

起動中のインスタンスがあるプロジェクトで実行する。以下は macOS で Alpine を起動したときの一例。`physcheck` は `unspin ps` に表示されるインスタンス名に置き換える。既定の VM なら `--target physcheck` を省略できる。表の左上と JSON の `name` で対象を確認できる。

```sh
unspin memory-inspect --target physcheck
```

```text
VM physcheck  METRIC                     VALUE
Host VM       Physical footprint         251.1MiB
              Resident set (RSS)         292.6MiB
Guest Linux   Used / total               11.5MiB / 115.1MiB (10.0%)
              Available                  103.6MiB
Kernel        Linear memory              128.0MiB
              MIR bytecode               14.1MiB
              MIR instructions           0B
              MIR metadata               5.2MiB
              Native JIT code            0B
              Functions ready / pending  3160 / 12689
              MIR decoder buffer         436.5KiB
              MIR2 file                  0B
              WMIR mapping               89.3MiB
                of which records         76.2MiB
Images        Initramfs                  1.5MiB
              Root image                 3.9MiB
kwemu         JIT                        off
kwwasi        Service                    off
```

- **251.1 MiB** は macOS が `unspin-vm` プロセスに計上したメモリ量。ゲストを動かす Wardite や Spinel もこのプロセスで動く。
- **128.0 MiB** はカーネルの Wasm から見える線形メモリの大きさ。この中で Linux が利用できる RAM が **115.1 MiB**。カーネル本体や予約領域などがあるため差が出る。
- **11.5 MiB** は、その 115.1 MiB のうち Linux が使用中と見積もった量。さらに **103.6 MiB** を使えると見積もっている。

**各行には重複があるため合計しない。** 線形メモリのうちホストの RAM に常駐している量は、この表だけではわからない。251.1 MiB から 11.5 MiB を引いても Wardite 単体の消費量は求められない。

`0B` はその項目が 0 バイト、`off` は機能が無効、`-` や `unavailable` は値を取得できなかったことを表す。

## Host VM でホスト側の負担を見る

対象は選択したインスタンスの `unspin-vm` だけ。管理プロセス、ネットワーク用の `kwnet`、別プロセスの WASI ワーカーは対象外。`--json` の `host.process.pid` で対象の PID を確認できる。

| 表の項目 | `host.process` 内のキー | 読み方 |
| --- | --- | --- |
| Physical footprint | `phys_footprint_bytes` | macOS がプロセスに計上する量。変更されたページや圧縮されたメモリ、ページテーブルなどを考慮する。Mac 上で VM の負担の変化を追うときに使う。 |
| Proportional set (PSS) | `pss_bytes` | Linux で、専有する常駐ページの全量と、共有する常駐ページを按分した量の合計。複数の VM で同じファイルを共有するときに役立つ。 |
| Resident set (RSS) | `rss_bytes` | 両 OS で、プロセスのページのうち現在 RAM に常駐している量。共有ページも全量を数える。 |

例えば Linux で 2 プロセスが同じ 4 MiB の常駐ページを共有すると、その部分は各プロセスの RSS に 4 MiB、PSS に 2 MiB ずつ計上される。macOS の footprint と Linux の PSS は計算方法が異なる。性能改善の前後を比べるときは OS と指標を揃える。

macOS では `proc_pid_rusage` の `ri_phys_footprint` と `ri_resident_size` を読む。ファイルから読み直せるページも RSS に含まれ、圧縮メモリは footprint に反映される。このため、例の RSS と footprint の差をそのまま「共有メモリの量」とは解釈できない。詳しくは [Apple の XNU による計上方法](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/task.c#L1143-L1169) を参照。

Linux では [`/proc/<pid>/smaps_rollup`](https://docs.kernel.org/filesystems/proc.html#process-specific-subdirectories) を読む。読めない場合は `status` の `VmRSS` を使い、PSS は `-` になる。対象のプロセスを一意に特定できない場合などは `Process memory  unavailable`、JSON では `host.process` が `null` になる。

## Guest Linux でゲスト内の余裕を見る

ゲストの [`/proc/meminfo`](https://docs.kernel.org/filesystems/proc.html#meminfo) を読み、`unspin stats` と同じ式で計算する。`kB` 表記の値は 1,024 倍してバイトに換算する。

| 表の項目 | `guest` 内のキー | 読み方 |
| --- | --- | --- |
| Used / total の左側 | `used_bytes` | `MemTotal - MemAvailable`。ゲスト全体の使用量の目安。 |
| Used / total の右側 | `total_bytes` | `MemTotal`。Linux が利用できる RAM の総量。 |
| 括弧内の使用率 | `percent` | `100 × used_bytes / total_bytes`。上の例では約 10%。 |
| Available | `available_bytes` | `MemAvailable`。スワップせずに新たに使える量の推定値。空きページに加えて、回収できるキャッシュの一部も考慮する。 |

`MemAvailable` が欠けている場合や総量を超える場合は、総量だけを表示する。`MemFree` で代用すると回収可能なキャッシュの扱いが変わるため、使用量・使用率・利用可能量は JSON で `null` になる。

コマンドの失敗や 5 秒のタイムアウトなどで有効な総量を取得できないときは、表に `Memory  unavailable` と表示され、JSON の `guest` は `null` になる。ホストと Wardite の値は残る。

## Kernel で Wardite の実行状態を見る

Wardite は Wasm の関数を中間表現（MIR）に変換して実行する。`unspin prepare` はカーネルを事前変換して `unkernel.wmir` に保存する。起動後は必要になった関数を順に復元する。例えば、初めて使う機能で新しい関数が復元されると `ready` と `MIR bytecode` が増え、`pending` が減る。

| 表の項目 | `kernel` 内のキー | 読み方 |
| --- | --- | --- |
| Linear memory | `linear_memory_bytes` | Wasm が現在アクセスできる線形メモリの大きさ。ゲスト内でプログラムがメモリを確保しても、この範囲に収まれば値は変わらない。 |
| MIR bytecode | `mir_bytecode_bytes` | Wardite が実行できる形式に変換済みの命令列の大きさ。 |
| MIR instructions | `mir_instruction_bytes` | バイトコードへの変換に使う MIR 命令列のうち、現在も保持している分の大きさ。WMIR からバイトコードを直接復元できるため、実行中でも `0B` になり得る。 |
| MIR metadata | `mir_metadata_bytes` | 関数の型、レジスタ、定数、分岐先、呼び出し先、例外処理などの補助データ。 |
| Native JIT code | `jit_code_bytes` | Wardite の JIT が生成して保持しているホスト CPU 向け機械語の大きさ。JIT 無効時や生成前は `0B`。Spinel でビルドした `unspin-vm` 自体のサイズは含まない。 |
| Functions ready / pending | `prepared_functions` / `pending_functions` | 実行準備ができた関数の数と、変換または復元を待つ関数の数。インポート関数は除く。未使用の関数が pending に残っても正常。 |
| MIR decoder buffer | `mir_cache_buffer_bytes` | 復元用に保持しているデータ。WMIR では関数の索引と、読み取り処理が保持している直近のレコードなど。 |
| MIR2 file | `mir_cache_entry_bytes` | Wardite の MIR キャッシュファイル（`.mir2`）のうち、このランタイムが最後に読み書きに成功した 1 件のサイズ。WMIR だけを使う例では `0B`。 |
| WMIR mapping | `wmir_mapped_bytes` | `unkernel.wmir` を読み取り専用でメモリにマップした範囲。ヘッダー、索引、関数レコード、元の Wasm を含む。 |
| of which records | `wmir_record_bytes` | マップした範囲のうち、保存済みの関数レコードが占める部分。例の **76.2 MiB は 89.3 MiB に含まれる**。 |

MIR のバイトコード・命令・メタデータは使用中の配列要素を 1 個 8 バイトとして数えた論理サイズ。オブジェクトのヘッダー、配列の空き容量、アロケータの管理領域などは含まない。WMIR も、マップした全ページが常に RAM にあるとは限らない。[Wardite の計測仕様](https://github.com/udzura/wardite/blob/efbde27d2a351e0034b03c4da12ecda005094fe4/docs/memory-stats.md) に各項目の集計範囲がある。

## Images で起動用イメージの大きさを見る

| 表の項目 | `host` 内のキー | 読み方 |
| --- | --- | --- |
| Initramfs | `initrd_bytes` | カーネルに同梱され、ホストが保持する初期ルートファイルシステムのデータ量。 |
| Root image | `root_image_bytes` | ホストが保持する読み取り専用の Alpine イメージ（`alpine.erofs`）のサイズ。書き込み用の永続ディスクは含まない。 |

## kwemu と kwwasi の値を読む

既定では両機能とも無効で、`kwemu` は `JIT off`（`kwemu.enabled` が `false`）、`kwwasi` は `Service off`（`kwwasi` が `null`）になる。計測してもこれらの機能は有効にならない。以下は [wardite-unkernel の機能](https://github.com/udzura/wardite-unkernel/blob/82db96364497a20f1849f6d318fbfdae9e980886/README.md#inspect-vm-memory) が有効なときの読み方。

### kwemu が生成したコード

`config.vm.kwemu_jit = true` を指定すると、kwemu の JIT が頻繁に実行する AArch64 命令列を Wasm に変換する。Wardite がその Wasm を実行する。

- **Linked instances / slots**（`kwemu.linked_instances` / `kwemu.active_slots`）は、カーネルの関数テーブルが直接参照する別の Wasm インスタンス数と、kwemu が使っているスロット数。同じインスタンスを複数のスロットが参照しても、コードの集計は 1 回。
- **Compiled / failed / freed**（`kwemu.compiled` / `kwemu.failed` / `kwemu.freed`）は、起動後のコンパイル成功・失敗・スロット解放の累積回数。
- **MIR bytecode** から **Functions ready / pending** までは、`kwemu` 内で `kernel` と同じキーを使う。現在リンクされているインスタンスの合計で、カーネルと共有する線形メモリは重ねて数えない。

### kwwasi のキャッシュとワーカー

`config.vm.wasi = true` で [kwwasi](quickstart-ja.md#kwwasi-で-wasi-コマンドを実行する) を有効にすると、ゲストから起動した WASI コマンドをホスト側のワーカーで実行する。コマンドごとにワーカーが起動し、管理プロセスが計測結果を保持する。

さらに `config.vm.wasi_cache = true` を指定すると Wasm 本体と MIR2 ファイルを VM ごとに再利用する。キャッシュを利用したかは `kwwasi.workers.last_exit.mir_cache_hit` で確認できる。ディスク上に MIR2 ファイルがあっても、初回の実行はそのファイルを作成したため `false` になる。

| 表の項目 | `kwwasi` 内のキー | 読み方 |
| --- | --- | --- |
| Active workers | `workers.active` | 起動処理や終了処理を含め、現在動作中のワーカー数。 |
| Cached Wasm modules | `cache.wasm_modules` / `cache.wasm_bytes` | 管理プロセスがメモリ上に保持する Wasm モジュールの数と合計サイズ。内容が同じものは 1 件として数える。 |
| MIR2 files on disk | `cache.mir_files` / `cache.mir_file_bytes` | ディスク上の完成済み MIR2 ファイルの数と合計サイズ。キャッシュが無効なら `Cache off`、`cache` は `null`。 |
| At load | `workers.at_load[]` | 実行中のワーカーから受け取ったロード時点の値。その後のメモリ増加は反映されない。 |
| Last exit | `workers.last_exit` | 最後に受け取った終了直前の値。ワーカー数が 0 でも残る。未受信なら `null`。 |

表は各ワーカーについて線形メモリ、MIR バイトコード、デコーダ用バッファを表示する。JSON には `kernel` と同じ項目に加え、MIR2 キャッシュを再利用したかを示す `mir_cache_hit` も入る。ワーカーは別プロセスであり、終了時の記録を現在の使用量に足さない。

## 変化を追う

```sh
unspin memory-inspect --target physcheck --watch
```

約 1 秒間隔で更新する。`Ctrl+C` で表示を終了しても VM は動き続ける。`--watch --json` では 1 回につき 1 行の JSON が出る。ホストに `jq` があると、調べたい値だけを抜き出せる。

```sh
unspin memory-inspect --target physcheck --watch --json |
  jq --unbuffered -c '{name, process: .host.process, guest, linear_bytes: .kernel.linear_memory_bytes}'
```

たとえば、検証用の Alpine で `/tmp` に 16 MiB 書き込んだところ、`guest.used_bytes` は約 16 MiB 増え、`kernel.linear_memory_bytes` は 128 MiB のままだった。ゲストが既存の線形メモリの中で使う領域を増やすと、このように見える。

容量は JSON ではバイト、表では 1,024 倍ごとに単位を変えて丸める。差分は JSON の値で計算する。1 回の計測では Wardite、ホスト、ゲストの順に読み取る。ゲストでは一般ユーザーで `/bin/cat /proc/meminfo` を 1 回実行する。取得時刻にはわずかなずれがあり、計測コマンド自身もゲストでメモリを使う。
