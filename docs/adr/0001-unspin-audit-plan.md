# Implementation plan for `unspin audit`

[ADR 0001](0001-unspin-audit.md) の分割案。各行が独立にレビューできる 1 本の PR。前提欄は直接の依存だけを示す。リポジトリをまたぐ場合、利用側は確認済みのリビジョンに固定する。

**最初の到達点は H5**。ネットワーク無効の VM でも、依頼したコマンドとその結果を停止後に読める。通信・DNS は N 系で追加する。ゲストの実験は並行して始められ、結果にかかわらず H・N の各 PR を進められる。

## ホストの操作履歴

| ID | リポジトリ | 前提 | 変更 | 検証・完了条件 |
| --- | --- | --- | --- | --- |
| H1 | unspin | — | イベント形式と名前の仮名化 | 引数や環境に埋めた目印がキュー投入前のレコードに残らない |
| H2 | unspin | H1 | 容量制限付きキューと JSONL 保存 | 権限・リンク・共有を検査。満杯や書き込み失敗でも送信元を止めず欠落を数える |
| H3 | unspin | H1 | 起動単位の閲覧と `--target NAME` | 合成ログで 0 件・未観測・欠落・世代交代を区別。Unfile 評価も VM 接続もしない |
| H4 | unspin | H1 | Server で受付と結果を記録 | agent から kwtty への切替も 1 要求。拒否・切断・シグナル・非ゼロ終了を区別 |
| H5 | unspin | H2, H3, H4 | `up --audit`、`--audit=names` と `status` の表示 | 無効時は新規記録なし。有効時は停止後も読め、`destroy` で履歴を削除 |
| H6 | unspin | H5 | provision と console の記録 | 手順番号・結果と接続・切断だけが残り、本文や端末入力は残らない |
| H7 | unspin | H5 | restart / restore / fork での指定 | 保存先を停止前に確認。復元・分岐後は新しい起動 ID で旧要求と混ざらない |

## ネットワークと DNS

| ID | リポジトリ | 前提 | 変更 | 検証・完了条件 |
| --- | --- | --- | --- | --- |
| N1 | wardite-unkernel | — | [送信](https://github.com/udzura/wardite-unkernel/blob/eb0268c889ef4268b8aba72a0badce2e1af22e54/lib/wardite/unkernel/session.rb#L466-L468) と [受信](https://github.com/udzura/wardite-unkernel/blob/eb0268c889ef4268b8aba72a0badce2e1af22e54/lib/wardite/unkernel/session.rb#L323-L329) に任意の通知を追加 | 分割後の各フレームを一度観測。通知に失敗しても転送と内容は同じ |
| N2 | unspin | H5, N1 | IPv4 のヘッダーを解析しフローを集計 | 合成入力で SYN 再送、ハンドシェイク、RST、UDP、断片を区別 |
| N3 | unspin | N2 | UDP/53 の質問と応答を照合 | 曖昧な応答は結ばず、圧縮ポインタの循環を拒否。応答なしと NXDOMAIN を区別 |
| N4 | wardite-unkernel | — | FakeDNS の質問と合成結果を通知 | 仮想 A、回答なしの AAAA、未知名で応答バイト列が変わらない |
| N5 | wardite-unkernel | — | TCPProxy の解決・検証・接続を通知 | 模擬の名前解決と接続先で拒否・失敗・成功を区別。追加の名前解決なし |
| N6 | unspin | H5, N4, N5 | 制限モードの中継記録を表示 | 仮想 IP と実 IP を区別。同時接続を時刻だけで対応させない |

## ゲストで先に確かめること

実験は採否を判断できれば完了。観測できない条件も結果に含める。E1 と E3 で同じテストを使い、切替後の exit 7、ENOENT、EFAULT、検査のみ、shebang、dirfd 相対指定、空名の FD 実行を比較する。

| ID | リポジトリ | 前提 | 変更 | 検証・完了条件 |
| --- | --- | --- | --- | --- |
| E1 | unspin-images | — | 既存 eBPF の [raw_tp 試験](https://github.com/udzura/unspin-images/blob/07cac6e129012736f2be3ed56dcf5b6b406fbe30/test/raw_tp.c#L98-L113) を拡張 | 成功のみと syscall 入口・出口併用で、取りこぼしと負荷の差を測れる |
| E2 | unspin-images | — | 監査用の Wasm import とテスト用受信器 | 版・固定長・名前欄の既定値を確認。標準版に import が増えない |
| E3 | unspin-images | E2 | 単一 CPU 用の exec パッチ | 試行・終端を照合。ptrace 停止中も成功が 1 件、検査のみは成功 0 件 |
| E4 | wardite-unkernel | E2 | [Host](https://github.com/udzura/wardite-unkernel/blob/eb0268c889ef4268b8aba72a0badce2e1af22e54/lib/wardite/unkernel/host.rb#L322-L346) に版付き import を試作 | 小さな Wasm で型・範囲・長さを検査し、不正なレコードを捨てる |
| E5 | wardite-unkernel | E3, E4 | VM から Session へ専用の非同期 IPC で渡す | 受信停止中も VM が進む。送信連番と損失数で欠落を検出 |
| S1 | unspin-images | E3 | 監査用 SMP ビルドの試作 | 標準 SMP 版との import 差分が監査用の 1 件だけ |
| S2 | wardite-unkernel | S1, E5 | [第 2 CPU](https://github.com/udzura/wardite-unkernel/blob/eb0268c889ef4268b8aba72a0badce2e1af22e54/lib/wardite/unkernel/smp_host.rb#L101-L121) にも import を登録 | 両 CPU の同時 exec で ID 衝突・誤対応がない。既存の復元制限は維持 |
| P1 | unspin-images | E3 | pidfd とゲスト実行の照合実験 | PID 再利用と非リーダーの exec でも直接の子を識別。別セッションを誤って結ばない |
| T1 | unspin-images | — | TCP の発信 PID と [ソケット識別子](https://github.com/gregkh/linux/blob/5c986616994475d0e5f56f22dfddd2fadcd2c07b/net/core/sock_diag.c#L24-L39) を記録 | 非同期の接続試行と ESTABLISHED を照合。再接続や FD 共有で曖昧なら結ばない |

P1 は [agent](https://github.com/udzura/unspin-images/blob/7b779ae1d77ab0e2dd9f59693e344656cc5cc326/agent/resident.c#L139-L166) と [kwtty](https://github.com/pithings/unkernel/blob/8c60aa603a3e57e385b2abc7217702faf9a6cf81/guest/src/kwtty.c#L1884-L1929) が新規セッションを要求し、直接の子の pidfd を開く点に着目する。64 ビットの [pidfs](https://github.com/gregkh/linux/blob/5c986616994475d0e5f56f22dfddd2fadcd2c07b/fs/pidfs.c#L74-L99) の仕組みを使い、pidfd の `st_ino` と `task_tgid(current)->ino` を同一起動内で照合する案。現行の応答にはこの値がなく、追加しても取得失敗や虚偽の申告はあり得る。セッションの一致だけでは親子関係は確定しない。

## 監査用カーネルを採用する場合

標準版、監査用ビルドの記録 OFF / ON、E1 を同じ負荷で比較する。起動時間、短命なコマンドの実行時間の p95、CPU 使用率、ログ量、欠落率を見て単一 CPU 版の採否を決める。SMP と相関表示は別途判断する。

| ID | リポジトリ | 前提 | 変更 | 検証・完了条件 |
| --- | --- | --- | --- | --- |
| G1 | unspin | E1, E5 | 単一 CPU 版の選択と互換性検査 | 標準版とキャッシュを分離。未対応 ABI や異なるカーネルのスナップショットは停止前に拒否 |
| G2 | unspin | G1, H5 | `--audit-exec` と実行結果の表示 | 未対応時は起動を拒否。通常負荷でテスト対象の試行・終端に重複や欠落なし |
| G3 | unspin | G2, H7 | ゲスト監査付きの復元・分岐 | 再開前に設定を取り直し、複製元の未完了イベントを対応させない |
| G4 | unspin-images | E3 | 明示指定時のみ対象名と切替先名を追加 | 名前の取得不能・切り詰めを区別。既定で名前欄は空 |
| G5 | unspin | G2, G4 | `--audit-exec=names` の選択と表示 | `--audit=names` 単独ではゲスト実行名が残らない |
