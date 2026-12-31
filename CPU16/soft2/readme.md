# CPU16のタイマー割り込みタスク切り替え

CPU16のマシンタイマーで `task1`、`task2`、`task3` をラウンドロビンで切り替えます。
各タスクはDDR上に独立した1 KiBのスタックを持ちます。
`context.S` は割り込み位置のPC（`mepc`）と汎用レジスタ `x1`〜`x31` を退避し、
次のタスクの状態を復元して `mret` で再開します。タイマーはデフォルトで200万クロックごと
（20 MHzの実機で100 msごと）です。UARTの出力が混ざらないよう、1行の出力中は割り込みを保留します。

## ビルドと起動

リポジトリのルートから実行します。`soft2/make` は既存の `soft` のブートローダー、
起動コード、リンカスクリプトを読み込み、起動用 `boot.hex` とSD用 `test.sd.bin` を
`soft2` に生成します。周期は環境変数 `TIMER_PERIOD_CYCLES` で指定できます。

```sh
SD_BOOT_LBA=0 CPU16/soft2/make
vivado -mode batch -source CPU16/vivado/build.tcl -tclargs \
    /home/ttt/Desktop/vivado-boards-master/new/board_files /tmp/cpu16-soft2 100t \
    CPU16/soft2/boot.hex
```

新しいビットストリームをFPGAに書き込み、同じビルドの `CPU16/soft2/test.sd.bin` をSDカードの
LBA 0に書き込みます。RAW書き込みの手順は [CPU16の実機手順](../readme.md#実機) を参照してください。
ブートローダーはSDからDDRの `0x2002_0000` にアプリをコピーし、DDRから実行します。

UART（115200 baud、8N1）には次のように出力されます。

```text
BOOT: SD to DDR start
BOOT: SD to DDR complete
TIMER TASKS
TASK A
TASK B
TASK C
TASK A
...
```

## シミュレーション

```sh
CPU16/soft2/test.sh
```

SDからDDRへのコピー、3タスクの出力順、各タスクが固有のスタックに復帰することを検査します。
シミュレーション用イメージでは周期を4,096クロックに短縮し、3周の出力で8回の
タイマー割り込みが受け付けられることも確認します。
