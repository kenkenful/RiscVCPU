# CPU13

**概要**　5段パイプライン RV32IM＋統合メモリ、CSR、アトミック命令（AMO・LR/SC）、マシンタイマー割り込み。

CPU9_2の統合メモリ、5段パイプライン、ID段の分岐・JAL/JALR判定を基準とし、
CPU11のCSR・タイマー割り込み・AMO/LR/SCを追加した実装です。
`riscv.sv`、`mem.sv`、`clint.sv`、`define.sv`、`top.sv`、共通の `CPU0/axi_mmio.sv` で構成します。

## パイプライン

| 段 | 処理 |
| --- | --- |
| IF | 同期命令読み出し |
| ID | 命令デコード、ソースレジスタ読み出し、分岐・JAL/JALRの判定 |
| EX | ALU、アドレス計算、例外判定、直列化したCSR・AMO処理 |
| MEM | 通常ロード／ストアの同期RAMアクセス |
| WB | ロードのバイト選択・符号拡張、レジスタへの書き戻し |

MEMのALU結果とWBの結果をEXへ転送します。直前のロード結果がまだ使えない場合はEXを保持し、
MEMへバブルを入れます。ストール中もWBから得たオペランドを保持し直します。
ID段で命令ごとのフラグを`de.i_*`に、ソースレジスタの使用有無を
`de.uses_rs1`と`de.uses_rs2`に記録します。命令と同じクロックで`ex <= de`とし、
EX段の実行制御とロード依存判定に`ex`のフラグを使います。
ID段の条件付き分岐／JALRは必要な値がレジスタまたはWBへ届くまで待ちます。
CPU9_2と比べ、IDへのEX/MEM直接転送は行わない保守的な設計なので、分岐依存で待ちが増える場合があります。

CSR・AMO・MRET・MMIO・FENCE.Iは古いMEM/WB命令の完了を待ち、後続の発行を止めて実行します。
例外命令も古い命令が完了してからmtvecへ分岐します。例外mepcはEXの命令PCです。
タイマー割り込みが保留されると新規発行を止め、EX/MEM/WBを完了し、未実行IDのPCをmepcへ保存します。
そのためCPU10/11の「現在の命令を完了して次PCを保存」と割り込み受理の位置が異なりますが、
復帰後に未実行命令から再開します。分岐・例外・MRET・割り込み・FENCE.Iでは不要な先読みを破棄します。

## メモリと周辺回路

統合RAMは16 KiB（0x0000〜0x3fff）で、命令・データ・スタックが同じ内容を参照します。
`MEM_FILE`でBRAMの初期HEXを指定します。空文字列なら初期化ファイルを読みません。
通常メモリアクセスは立ち上がり同期です。命令用ポートAとデータ用ポートBを持つ
2ポートBRAM向けの構成で、AMOもポートBを通常アクセスと共用します。

AMO/LR/SCの手順は次のとおりです。

1. 古いMEM/WB命令がすべて完了するまで待ちます。
2. `atomic_read_enable`を1回だけ出し、BRAMから同期読み出しします。
3. 旧値が出力レジスタに保持されたら`atomic_loaded=1`となり、旧値から更新値を計算します。
4. 次の立ち上がりでAMOを更新し、旧値またはSC結果をMEM/WBへ渡します。LRや失敗SCは書きません。

読み出し完了まで`atomic_wait`でEXの命令・オペランドとPCを保持します。
予約更新・書き戻しは`ex_fire`で1回だけ行い、リセット時は途中のAMOを中止します。
非同期メモリ読み出しはありません。通常ストアとAMO更新も同時には発生しません。

Vivado 2024.2で`mem`をArtix-7 `xc7a100tcsg324-1`向けに単体合成し、
**RAMB36E1が4個**推論されることを確認しました。再現用スクリプトは
`CPU13/tests/check_bram.tcl`です。Vivadoの作業ディレクトリにutilizationレポートを出力します。
これはメモリ単体の合成結果であり、CPU全体の配置配線やタイミング保証ではありません。

| アドレス | 用途 |
| --- | --- |
| 0x40600004 | UART送信（SBのみ） |
| 0x20000020 / 0x20000024 | mtime下位／上位 |
| 0x20000040 / 0x20000044 | mtimecmp下位／上位 |
| 0x44a00000〜0x44a0ffff | AXI Quad SPI（`AXI_MMIO=1`時） |

UARTはデータとイネーブルだけを出力し、ready/busy待機はありません。
タイマーはMモードのLW/SW専用で、mtimeは毎クロック進みます。MTIPはmtime >= mtimecmpを反映します。
mtimecmpは下位0xffffffff→新しい上位→新しい下位の順で書き、mtimeは上位→下位→上位と読んで
上位が変わった場合に再試行してください。

CSRはmstatus（MIE/MPIE/MPP）、mie（MTIE）、mtvec、mepc、mcause、mtval、mipを実装します。
MRETとマシンCSRはMモードのみ許可、MPPはM/U、mtvecはDirect/Vectored、mepcは4バイト整列です。
PMP保護は未実装で、エントリ数0としてPMP CSRは0固定・書き込み無視です。
AMOADD/AND/OR/XOR/SWAP/MIN/MAX/MINU/MAXU.W、LR.W、SC.Wを実装します。
対象は単一CPU・専用RAMです。外部CPU/DMAとの排他制御や予約無効化は未実装です。

## RAW SDカードから起動する

UART LiteとAXI Quad SPIのアドレスは`define.sv`の固定値で、それぞれ
`0x4060_0000`と`0x44a0_0000`を先頭とする64 KiBです。

```sh
SD_BOOT_LBA=0 CPU13/soft/make
```

- `boot.hex`を`top.MEM_FILE`に指定します。CPUはBRAMの`0x0000`から`boot.c`を実行します。
- `test.sd.bin`はBRAMの`0x1000`向けにリンクした`test.c`のバイナリです。
  SDカードの`SD_BOOT_LBA`（512バイト単位の開始セクタ、既定値0）からRAWで書き込みます。
  ファイルシステムやイメージヘッダーは使いません。
- `CPU13/soft/make`では、`0x0000`から直接起動する従来の`test.hex`も生成します。

Linuxでは`lsblk`で対象カードを確認し、カード上のパーティションをアンマウントしてから書き込みます。
以下は専用カードの先頭セクタへ書き込む例です。`/dev/disk/by-id/...`は実機で確認したカード全体の
デバイスに置き換えます。セクタ0に書き込むと既存のパーティション情報が上書きされます。

```sh
sudo dd if=CPU13/soft/test.sd.bin of=/dev/disk/by-id/対象のSDカード \
    bs=512 seek=0 conv=sync,notrunc,fsync
```

`seek`は`SD_BOOT_LBA`と同じ値にします。`boot.c`はSDHC/SDXCをSPIモードで初期化し、
`CMD17`で1セクタずつ受信します。イメージのサイズ分だけBRAMへコピーし、
`FENCE.I`を実行してアプリの`_start`にジャンプします。
起動コードとスタックは`0x0000〜0x0fff`、アプリとスタックは`0x1000〜0x3fff`に収めます。
[SD Association仕様](https://www.sdcard.org/downloads/pls/)

### Vivado Block Design

1. `top.m_axi`をAXI SmartConnectまたはAXI Interconnect経由でAXI Quad SPIの`S_AXI`に接続します。
   Address EditorでAXI Quad SPIを`0x44a0_0000`、範囲64 KiBに割り当てます。
2. AXI Quad SPI IPは **Legacy / AXI4-Lite、Standard SPI（1ビット）、Master、8-bit、FIFO有効**に設定します。
   `boot.c`はSPI mode 0・MSB firstでSS0を使います。起動中は初期化に使う
   400 kHz以下のSPIクロックで動作させます。
   [AMD PG153](https://docs.amd.com/r/en-US/pg153-axi-quad-spi/Legacy-Mode)
3. SPIのSCK、MOSI、MISO、SS0をSDカードのSPI端子へ接続し、AXI側とCPUに共通のリセット源を使います。

## テスト

リポジトリのルートから実行します。

```sh
CPU13/tests/run.sh
tests/axi_mmio/run.sh 13
tests/fibonacci/run.sh 13
tests/context_switch/run.sh 13
```

Icarus Verilog、RISC-V GCC/binutils、Python 3を使います。
`IVERILOG` / `VVP` / `RISCV_GCC`でツールパスを指定できます。
回帰テスト269項目で通常命令、CSR、タイマー、例外復帰、AMOと予約、ID分岐依存、
FENCE.Iによる命令書き換え反映を確認しています。AXI MMIO回帰はUARTとSPIの
アドレス範囲でロード・ストアのAXI転送と例外処理を検査します。

再帰フィボナッチは-O0/-O2の両方でF(0)〜F(12)が一致し、F(12)=144でした。
起動処理込みの実行時間は-O0で36423、-O2で25482サイクルです。
CPU10/softのタイマー割り込みテストは7回の全レジスタ復元・MRET復帰成功（8162サイクル）、
協調切り替えは2タスク各10回とmain復帰成功（3372サイクル）です。
プリエンプティブなタスク切り替えスケジューラは検証対象外です。

配置配線と実機でのSPI転送は未検証です。乗算は組み合わせ演算、除算は複数サイクルです。
キャッシュ、外部RAMの待機制御、Linux向けCSR一式は実装していません。


## top.svでの接続

```text
top.sv
  ├─ riscv_0 : riscv（CPU本体）
  ├─ clint_0 : clint（マシンタイマー）
  ├─ axi_0   : axi_mmio（CPUのAXI4-Lite MMIO）
  └─ mem0    : mem（共有の2ポートBRAM）
```

CPU本体にはメモリのインスタンスやMEM_FILEはありません。初期化ファイルはtopのMEM_FILEで指定します。
命令フェッチは共有RAMのポートAに接続し、
通常ロード・ストアとAMOは共有RAMのポートBを使用します。
FENCE.Iによる自己書き換え命令の取り直しも維持しています。
プロジェクトにはtop.vの代わりにtop.svを登録し、上記の各svと共通の `CPU0/axi_mmio.sv` を含めてください。
テストの内部CPU状態はdut.riscv_0、RAM配列はdut.mem0.memから観測します。

除算・剰余命令（DIV/DIVU/REM/REMU）は、共通の `CPU1/mdiv.sv` を使用します。
Vivadoのプロジェクトにもこのファイルを登録してください。

VivadoでのAXI4-Lite接続、UART Liteのアドレス設定、MMIO回帰テストは
[AXI4-Lite MMIOの手順](../tests/axi_mmio/readme.md) を参照してください。
