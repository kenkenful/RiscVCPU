# CPU12

**概要**　3段パイプライン RV32IM＋CSR、アトミック命令（AMO・LR/SC）、マシンタイマー割り込み。

CPU6のIF → ID → EX/MEM/WBの3段パイプラインに、CPU11のCSR、タイマー割り込み、
AMO・LR/SCを組み合わせたCPUです。整数演算はRV32IとM拡張を対象とします。

## パイプライン

- IF: 立ち上がりで命令メモリの出力とPCを保持します。
- ID: ソースレジスタを読み、実行段の最終結果をフォワーディングします。
- EX/MEM/WB: ALU・CSR・アトミック処理を実行し、次の立ち上がりでコミットします。

ID/EX間には命令、PC、オペランド、有効フラグを保持します。
フォワーディング対象はALU、ロード、CSRの旧値、AMOの旧値、SCの結果です。
データ依存によるストールは挿入しません。分岐、例外、割り込み、MRETは
2つの後続段を無効化します。同期例外のmepcは実行命令PC、割り込みは
コミットした命令の次のPC（成立した分岐先を含む）を保存します。

CPU6との違いとして、通常ストアも立ち上がりでコミットします。
データメモリは立ち下がりで読み、立ち上がりで書きます。AMOは前半でアドレスを計算し、
立ち下がりで得た旧値から後半で更新値を計算して、旧値の返却とRAMの更新を行います。
通常ストア直後の同一アドレスへのロードは、ストア完了後の立ち下がりで更新済みRAMを読みます。

## メモリと周辺機能

| 領域 | アドレス |
| --- | --- |
| 命令RAM | 0x0000〜0x3fff（16 KiB） |
| データRAM | 0x4000〜0x1ffff（112 KiB） |
| UART送信 | 0x20000010（SBのみ） |
| mtime下位 / 上位 | 0x20000020 / 0x20000024 |
| mtimecmp下位 / 上位 | 0x20000040 / 0x20000044 |

`IMEM_FILE` / `DMEM_FILE` で初期化用HEXを指定できます。既定値は従来CPUと同じ絶対パスです。
空文字列ではファイルを読み込みません。リセットはPC・段間レジスタ・CSR・タイマー・予約を
初期化しますが、汎用レジスタとRAMはソフトウェアで初期化してください。
UARTはready/busy待機を備えていません。

CSRはmstatus、mie、mtvec、mepc、mcause、mtval、mipを扱います。
mstatusはMIE/MPIE/MPP、mieはMTIEを実装、MPPはM/U、mtvecはDirect/Vectored、
mepcは4バイト整列に制限します。CSRRS/CSRRCのrs1=x0と即値版の即値0では書き込みを抑止し、
CSRRW/CSRRWIのrd=x0では読み出しを抑止します。MRETとマシンCSRはMモードだけで許可します。
PMP保護回路は実装せず、PMPエントリ数0としてpmpcfg/pmpaddrは0固定・書き込み無視です。
未対応CSR・不正命令は不正命令例外としてmtvecへ分岐します。

mtimeは割り込み許可に関係なく毎クロック進み、MTIPはmtime >= mtimecmpを反映します。
タイマーはMモードのLW/SWでアクセスします。mtimecmpは下位0xffffffff→新しい上位→新しい下位、
mtime読み出しは上位→下位→上位の順とし、上位が変わった場合は再試行してください。

アトミック命令はAMOADD/AND/OR/XOR/SWAP/MIN/MAX/MINU/MAXU.W、LR.W、SC.Wを実装します。
LR.Wはrs2=0が必要です。SCは成功・失敗後に予約を消費し、通常ストアも予約を無効化します。
対象は単一CPU・専用RAMです。外部CPU/DMAとの共有時の排他制御・予約無効化は未実装です。

## テスト

Icarus Verilogを用意し、リポジトリのルートで実行します。

```sh
CPU12/tests/run.sh
tests/fibonacci/run.sh 12
```

`IVERILOG` / `VVP` で実行ファイルを指定できます。フィボナッチにはRISC-V GCC/binutilsと
Python 3も必要です（指定方法はtests/fibonacci/readme.md）。

回帰テスト260項目で、通常命令、CSR制約、タイマー、M/U割り込み、例外とMRET、
AMOとLR/SC、直後の依存命令への転送、毎クロックの実行段進行を検査しています。
再帰版フィボナッチは-O0と-O2の両方でF(0)〜F(12)が一致しました。
F(12)=144、起動処理込みで-O0は33401サイクル、-O2は24287サイクルです。

FPGA合成・実機検証は未実施です。特に立ち上がり→立ち下がりのアドレス計算、
立ち下がり→立ち上がりのロード転送・AMO計算について半サイクルのタイミング確認が必要です。

### トップ階層とメモリの接続

`top.sv`で`riscv_0`、`imem_0`、`dmem_0`を生成します。`riscv.sv`はCPU本体とメモリ要求・応答ポートだけを持ち、HEXファイルの指定は`top`のパラメータで行います。

除算・剰余命令（DIV/DIVU/REM/REMU）は、共通の `CPU1/mdiv.sv` を使用します。
Vivadoのプロジェクトにもこのファイルを登録してください。

VivadoでのAXI4-Lite接続、UART Liteのアドレス設定、MMIO回帰テストは
[AXI4-Lite MMIOの手順](../tests/axi_mmio/readme.md) を参照してください。
