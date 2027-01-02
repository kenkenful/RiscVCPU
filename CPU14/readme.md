# CPU14 — Nexys A7 DDR2接続テスト

**概要**　5段パイプライン RV32IM＋CSR、アトミック命令（AMO・LR/SC）、マシンタイマー割り込み、microSDブート・DDR2。

マシンタイマーは `clint.sv` にあり、`top.sv` でCPU本体に接続します。

リセット後はCPU13と同じ共有BRAMの`0x0000_0000`から実行します。
`boot.c`がオンボードmicroSDからRAWバイナリを読み出し、AXI InterconnectとMIGを
経由してDDR2の`0x8000_0000`にコピーします。転送後は`FENCE.I`を実行し、
`0x8000_0000`の`_start`へジャンプします。

| CPUアドレス | 用途 |
| --- | --- |
| `0x0000_0000〜0x0000_3fff` | 共有BRAM。ブートコード、データ、起動時スタック |
| `0x4060_0000〜0x4060_ffff` | AXI UART Lite、115200 baud、8N1 |
| `0x44a0_0000〜0x44a0_ffff` | AXI Quad SPI、Nexys A7オンボードmicroSD |
| `0x8000_0000〜0x87ff_ffff` | AXI Interconnectに割り当てるDDR2領域、128 MiB |
| `0x8000_0000〜0x8000_3fff` | 上のDDR2領域内のアプリとスタック |

Nexys A7のDDR2全体を `0x8000_0000` からマップします。アドレス`0x8000_fffc`と`0x87ff_fffc`で、異なる
DDRアドレスの分離とバイト書き込みを検査します。
[Digilent Nexys A7リファレンスマニュアル](https://digilent.com/reference/_media/reference/programmable-logic/nexys-a7/nexys-a7_rm.pdf#page=11)

MIGのキャリブレーション完了後にCPUを起動します。BRAMは従来の2ポート構成です。
CPU・UART・SPIは20 MHz、DDR側はMIGのUIクロックで動作し、AXI Interconnectが
両者のクロックを変換します。Clocking Wizardがボードの100 MHzからCPU用20 MHz、
MIG入力用100 MHz、DDRの遅延校正用200 MHzを供給します。
DDRのデータアクセスと命令フェッチは同じ`m_axi`を使い、AXIの応答を待ってから
パイプラインを進めます。DDRのAXIエラーでは`ddr_fault`を立てて停止します。
内部`mtime`はパイプラインを進めたクロックを数えます。

## ビルド

リポジトリのルートから実行します。

```sh
SD_BOOT_LBA=0 CPU14/soft/make
```

`CPU14/soft/boot.hex`はBRAM初期化用、`CPU14/soft/test.sd.bin`はSDカードへの
RAW書き込み用です。同じビルドの2ファイルを使います。

Vivado 2024.2のビルド例です。第1引数はDigilentの`board_files`、第2引数は新規
プロジェクトの出力先です。最後の引数はボードに合わせて`100t`または`50t`とします。

```sh
vivado -mode batch -source CPU14/vivado/build.tcl -tclargs \
    /home/ttt/Desktop/vivado-boards-master/new/board_files /tmp/cpu14-nexys 100t
```

スクリプトはCPU14のRTLと`boot.hex`を直接登録し、MIG、AXI Interconnect、UARTと
SPIを接続します。RTLや`boot.hex`を変更したときは、新しい出力先で再実行できます。
生成されるビットストリームは`cpu14.runs/impl_1/system_wrapper.bit`です。
[DigilentのVivadoボードファイル](https://github.com/Digilent/vivado-boards)

## 実機

1. `test.sd.bin`を、SDカードの`SD_BOOT_LBA`（512バイト単位）からRAWで書き込みます。
   `lsblk`で対象デバイスを確認し、カード上のパーティションをアンマウントします。
   以下はSDカード全体のパスを確認したうえで、専用カードのセクタ0へ書く例です。
   **セクタ0への書き込みは既存パーティション情報を上書きします。**

   ```sh
   sudo dd if=CPU14/soft/test.sd.bin of=/dev/disk/by-id/対象のSDカード \
       bs=512 seek=0 conv=sync,notrunc,fsync status=progress
   ```

2. オンボードmicroSDスロットにカードを挿し、JTAGから新しい`.bit`を書き込みます。
   Nexys A7では`SD_RESET`をlowにしてカードに給電し、SPIのMOSI/MISO/CSは
   SDのCMD/DAT0/DAT3を使います。
   [DigilentのmicroSD接続](https://digilent.com/reference/_media/reference/programmable-logic/nexys-a7/nexys-a7_rm.pdf#page=26)

3. LD0でMIGキャリブレーション完了を、LD1でDDRのAXIエラーを確認できます。
   UARTの正常時の出力は次の順です。

   ```text
   BOOT: SD to DDR start
   BOOT: SD to DDR complete
   DDR OK
   89
   ```

## シミュレーション

```sh
CPU14/tests/run.sh
```

Icarus VerilogとRISC-V GCCを使います。BRAMからの起動、SDの複数セクタ読み出し、
DDRへのバイト書き込みと`0x8000_0000`からの命令フェッチ、UARTの結果、
DDRのAXIエラー時の停止を検査します。
