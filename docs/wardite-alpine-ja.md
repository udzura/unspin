# Alpine 起動時の Wardite のメモリと応答時間

## WMIR を使う現在の起動

`unspin prepare` でカーネルを事前変換できる。省略すると初回の `up` が変換を行う。Spinel の GC は回収後の割り当て余裕を 64 MiB に設定した。いずれも #134 と同じ Alpine サンプルで、変換ワーカーは1個。

| 条件 | up 全体 | VM 起動直後 | VM 操作後 |
| --- | ---: | ---: | ---: |
| 初回の自動変換込み（1回） | 13.114 秒 | 256 MiB | 281 MiB |
| WMIR 再利用（3回の中央値） | 4.971 秒 | 256 MiB | 281 MiB |

この計測はイメージ取得後に行った。現行版では `./script/setup` 後、検証済みのカーネルと Alpine が `build/images/` にある状態で `UNSPIN_HOME=$(mktemp -d) ROUNDS=4 ruby benchmark/alpine.rb` を実行すると、[初回と再利用の記録](../benchmark/results/alpine-wmir-2026-12-22.jsonl) と同様に `prepared_on_up` で区別できる。メモリは常駐する VM 単体の値で、管理プロセスと初回の変換プロセスを除く。同じ設定で別途 `unspin-vm --compile-wmir` を実行した際の変換プロセスのピークは約 1.87 GiB。変換したファイルは約 89 MiB で、プロジェクト間で共有する。

## Wasm を直接読み込んだ時点の比較

以下は事前変換と GC 設定を追加する前の記録。直接読み込みの再現には unspin の `2a60732` を使う。

2026年12月22日、同じ unspin と Alpine イメージで Wardite を入れ替えた。従来のリリース候補から [#134](https://github.com/udzura/wardite/pull/134) に更新すると、起動直後の VM の物理メモリは **5,745 → 1,834 MiB（68.1%減）**、起動時間は **9.645 → 8.216 秒（14.8%短縮）** になった。

## 測定した構成

- rc1 は更新前の unspin が固定していた [Wardite v1.5.0-rc1](https://github.com/udzura/wardite/tree/9cae8e6f98b6186cfe6f6a8df5fcc62f3eb77c16)（`9cae8e6`）。
- [#130](https://github.com/udzura/wardite/tree/a9a54f93cbb66bb01dddf29c50fc0ecf303ffccc)（`a9a54f9`）はデコードした命令と MIR の保持方法を変更した段階。
- [#134](https://github.com/udzura/wardite/tree/4dadca21c48ad0d9d88dee5ce65198b62100bccd)（`4dadca2`）はさらに呼び出し元スロット数の上限変更、診断情報、MIR の一時レジスタ再利用を含む。unspin の既定値は `SPINEL_WORKERS=2` と `WARDITE_MIR_WORKERS=1`。最後の列だけ後者を2に変更した。
- VM の実行ファイルは上の順に 4,786,040、4,802,648、4,835,592 バイト。どれもバージョン表示は `1.5.0-rc1`。リビジョンは `spin.lock` と vendor 内の `.spin-sha` で照合した。

## メモリ（MiB）

| VM 単体 | rc1 | #130 | #134 | #134 変換2並列 |
| --- | ---: | ---: | ---: | ---: |
| 起動直後 | 5,745 | 1,790 | 1,834 | 1,826 |
| 起動完了までのピーク | 5,814 | 1,885 | 1,834 | 1,826 |
| 一連の操作の後 | 5,751 | 1,793 | 1,836 | 1,214 |
| 操作終了までのピーク | 5,814 | 1,885 | 1,926 | 1,943 |

メモリ削減の大部分は #130 までに得られた。#130 から #134 では起動直後が +44 MiB、ゲストでの操作終了までのピークが +41 MiB だった。#134 は起動後のゲスト操作中にピークを記録した。[Ruby Wasm のフレーム縮小](https://github.com/udzura/wardite/blob/4dadca21c48ad0d9d88dee5ce65198b62100bccd/docs/efflorescence-caller-slots-ja.md) の効果は入力に依存する。

macOS の `footprint -p` で `unspin-vm` の `phys_footprint` と `phys_footprint_peak` を取得した。ゲストのメモリを含むが、別プロセスのサーバーと CLI は含まない。ゲストの `/proc/meminfo` の MemTotal は全構成で 117,884 KiB だった。

## 起動の内訳（秒）

| 処理 | rc1 | #130 | #134 | #134 変換2並列 |
| --- | ---: | ---: | ---: | ---: |
| 起動全体 | 9.645 | 8.288 | 8.216 | 8.225 |
| Wasm のロード全体 | 3.334 | 2.056 | 2.057 | 2.061 |
| うち MIR 変換 | 2.174 | 1.490 | 1.477 | 1.482 |
| ロード以外の起動時間 | 6.311 | 6.232 | 6.158 | 6.165 |

起動全体はホスト名の設定とプロビジョニングを含む `up --quiet` の時間。`WARDITE_TRACE=1` の `load_from_buffer` は `semantic MIR translation` を含む。差分は試行ごとに計算してから中央値を取った。rc1 から #134 ではロード時間が 1.277 秒短縮した。起動全体の短縮分の約9割に相当する。残りの約6.2秒にはゲストの起動やプロビジョニングも含まれる。

MIR 変換を2並列にすると、#134 の起動時間は約10 ms 延びた。操作後は 1,836 → 1,214 MiB まで下がる一方、操作終了までのピークは 1,926 → 1,943 MiB に上がった。メモリが下がる原因は今回の計測だけでは特定できない。既定のワーカー数は変更していない。

## 起動後の処理（ミリ秒）

| 処理 | rc1 | #130 | #134 | #134 変換2並列 |
| --- | ---: | ---: | ---: | ---: |
| 状態の取得（`status`） | 21.3 | 20.8 | 16.5 | 18.9 |
| 起動済みの VM に `up --quiet` | 15.1 | 17.7 | 13.4 | 14.4 |
| ゲストで `exec true` | 105.5 | 102.2 | 100.8 | 105.4 |
| 256 KiB の書き込みと `sync` | 270.2 | 261.8 | 254.0 | 266.3 |
| 上のファイルの SHA-256 計算 | 3096.8 | 3065.2 | 3096.7 | 3091.2 |
| 先頭64 KiB をホストに読み出し | 918.7 | 915.2 | 896.3 | 936.9 |
| 再プロビジョニング | 193.8 | 181.2 | 178.2 | 185.4 |
| 停止（`halt`） | 481.1 | 416.6 | 404.6 | 404.0 |

各操作はホストで CLI を起動してから出力を回収するまでを含む。`exec true` は各起動で5回、合計15回の中央値。それ以外は3回の中央値。ゲストの `/home/user` にゼロ埋めした256 KiBのファイルを書き、ハッシュと読み出した内容も確認した。起動後のアイドル時に VM が消費した CPU 時間を2秒間の実時間で割ると、左から 3.0%、3.0%、2.5%、2.5% だった（CPU 1コアを100%とする概算）。

チェックサム計算は rc1 と #134 のどちらも約3.1秒かかった。256 KiB の書き込みと同期、再プロビジョニング、停止は #134 で短くなった。

## 同じ VM に続けて100回接続した場合

#134 で変換ワーカー数ごとに1台ずつ新規起動し、同じ VM に `unspin exec true` を100回実行した。応答時間はプロセス起動を含み、メモリ採取の時間は除外した。表の右側はコマンド連続実行の直前と、その後10回ごとに採取した物理メモリ（MiB）。短時間の確認で、長時間運用や GUI は測定していない。

| 変換ワーカー数 | 中央値 ms | p95 ms | 開始前 | 10回後 | 50回後 | 100回後 | 観測範囲 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 101.9 | 105.9 | 1836 | 1836 | 1837 | 1674 | 1674〜1837 |
| 2 | 101.5 | 108.1 | 1939 | 1191 | 1330 | 1323 | 1191〜1939 |

ワーカー1個では70回目と80回目の間に 1,837 → 1,674 MiB、2個では最初の10回で 1,939 → 1,191 MiB と段階的に変化した。どちらも100回後には開始直前より小さかった。回収の契機や長期的な傾向は未確認。

## 測定条件と再現手順

Apple M3 Pro、36 GiB、macOS 27.2.1 arm64。低電力モードは計測前後ともオフ。Spinel `2fd3bb6c2`、Apple Clang 21、`-O2 --jobs=2 --split-parts=6`。[unspin e0467fd](https://github.com/udzura/unspin/tree/e0467fd) と同じ実行コードと [サンプル](../examples/alpine/Unfile)、wardite-unkernel v0.2.0、unkernel v0.3.0-261211-8c60aa6、Alpine 3.24.4 を使用した。MIR キャッシュ、スナップショット、JIT は使っていない。

[計測スクリプト](../benchmark/alpine.rb) は macOS 上で CRuby、`lsof`、`pgrep`、`ps`、`footprint` を使う。各試行で一時ディレクトリにサンプルをコピーし、空のデータディスクで起動して最後に停止する。ビルドは計測前に完了させた。OS のファイルキャッシュは消去していない。

```sh
./script/setup
pmset -g | grep lowpowermode
WARDITE_MIR_WORKERS=1 ROUNDS=4 ruby benchmark/alpine.rb > default.jsonl
WARDITE_MIR_WORKERS=2 ROUNDS=4 ruby benchmark/alpine.rb > parallel.jsonl
WARDITE_MIR_WORKERS=1 ROUNDS=1 EXECS=100 ruby benchmark/alpine.rb > repeat-1.jsonl
WARDITE_MIR_WORKERS=2 ROUNDS=1 EXECS=100 ruby benchmark/alpine.rb > repeat-2.jsonl
pmset -g | grep lowpowermode
```

別の版と比較するときは各ディレクトリで `./script/setup`（v0.1.0 以前は `./setup`）を済ませ、`ruby benchmark/alpine.rb ../rc1 ../pr130 .` のように信頼できるチェックアウトを並べる。今回は3構成の順序を毎回入れ替え、それから #134 の2並列を単独で測った。[全試行のデータ](../benchmark/results/alpine-2026-12-22.jsonl) の先頭の試行（各構成の `round=1`）は予備として集計から外した。末尾の `exec_mib` 付きの2行は100回連続実行の独立した測定。試行が少ないため、小さな時間差は参考値とする。
