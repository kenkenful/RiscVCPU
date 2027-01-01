# CPU18 — BRAMキャッシュ付きマルチサイクルCPUとmicroSDブート

**概要**　マルチサイクル RV32IM＋CSR、アトミック命令（AMO・LR/SC）、単一hart用CLINT（タイマー・ソフトウェア割り込み）、UART割り込み、microSDブート・128 MiB DDR2（キャッシュ付き）。

CPU17をベースに、MモードCSRの `mhartid`（読み取り専用、hart ID 0）と
`mscratch`（32ビット読み書き可能、リセット時0）を追加しました。
リセット後は起動用BRAMの`0x0000_0000`から実行します。
`boot.c`がオンボードmicroSDからRAWバイナリを読み出し、AXI InterconnectとMIGを
経由してDDR2の`0x8000_0000`にコピーします。転送後は`FENCE.I`を実行し、
`0x8000_0000`の`_start`へジャンプします。

| CPUアドレス | 用途 |
| --- | --- |
| `0x0000_0000〜0x0000_3fff` | 共有BRAM。ブートコード、データ、起動時スタック |
| `0x4060_0000〜0x4060_ffff` | AXI UART Lite、115200 baud、8N1 |
| `0x2000_0000` | hart 0 の `msip`（bit 0） |
| `0x2000_4000` / `0x2000_4004` | hart 0 の `mtimecmp`（下位 / 上位32ビット） |
| `0x2000_bff8` / `0x2000_bffc` | `mtime`（下位 / 上位32ビット） |
| `0x44a0_0000〜0x44a0_ffff` | AXI Quad SPI、Nexys A7オンボードmicroSD |
| `0x8000_0000〜0x87ff_ffff` | AXI Interconnectに割り当てるDDR2領域、128 MiB |
| `0x8000_0000〜0x8000_3fff` | 上のDDR2領域内のアプリとスタック |

Nexys A7のDDR2全体を `0x8000_0000` からマップします。AXI回帰テストは
`0x8000_fffc` とDDR末尾の `0x87ff_fffc` で、同じキャッシュインデックスを持つ
異なるDDRアドレスの分離とバイト書き込みを検査します。
[Digilent Nexys A7リファレンスマニュアル](https://digilent.com/reference/_media/reference/programmable-logic/nexys-a7/nexys-a7_rm.pdf#page=11)

MIGのキャリブレーション完了後にCPUを起動します。起動時の命令とデータで
`top.v`にインスタンス化した16 KiBの同期Block RAMを共有します。
CPU・UART・SPIは20 MHzで動作し、AXI InterconnectがMIGのUIクロックへ変換します。
Clocking Wizardはボードの100 MHzからCPU用20 MHz、MIG入力用100 MHz、
DDRの遅延校正用200 MHzを供給します。

CPUはフェッチ、デコード、実行、メモリアクセス、書き戻しを1命令ずつ進めます。
BRAM上の通常の演算は4クロック、BRAMロードは5クロックです。
DDRキャッシュミス時の読み出し、DDRストア、UART、SPIは単一のAXI4-Liteマスターを共有し、
応答を待ちます。DDRアクセスのAXIエラーで`ddr_fault`を保持し、リセットまで停止します。

CPU14と同じRV32I・RV32M、LR/SCおよびワードAMO、Zicsr、M/Uモード、
`MRET`、マシンタイマー割り込みに対応します。AMOはCPU専用メモリを想定し、
外部マスターの書き込みはLR予約に反映されません。`mtime`はCPUが動作可能な間、
AXI応答待ちも含めて毎クロック進みます。割り込みは命令境界で受け付けます。
`WFI` はNOPとして実行し、クロックを停止せずに次の命令へ進みます。
`misa` はRV32IMAとUモードを示す `0x4010_1101` を返します。書き込んでも値は固定です。

CLINTベースは `0x2000_0000` です。上表のCLINTレジスタにはMモードから
32ビットのロード・ストアでアクセスします。
`msip` に1を書くと `mip.MSIP` が立ち、`mie.MSIE` と `mstatus.MIE` が有効な
Mモードでは原因コード3の割り込みを受け付けます。
ハンドラで `msip` に0を書いて解除します。同時に要求がある場合の優先順は、
マシン外部、マシンソフトウェア、マシンタイマーです。
UART LiteとAXI Quad SPIのアドレスはDigilentのArty設計例に合わせています。

## DDRキャッシュ

`ddr_cache.sv` はDDRの命令とデータで共用する4 KiBのダイレクトマップキャッシュです。
1エントリは1ワード（4バイト）で、1024エントリのタグとデータを同期Block RAMに格納します。
起動コードを収める16 KiBのBRAMは独立しています。UART・SPIはキャッシュのヒット判定や
補充を行わず、毎回AXIへ転送します。

- DDR読み出しがヒットすると、BRAMの値をCPUに返します。ミスの場合はAXIで該当ワードを読み、
  正常応答のデータだけをキャッシュに登録します。
- DDRストアは毎回、バイトマスクをそのまま使ってDDRに書き込みます（ライトスルー）。
  対応するインデックスを無効化し、ストアではキャッシュに登録しません。
  直後のロードはDDRから更新後の値を取得します。
- リセットと `FENCE.I` で全エントリを無効化します。ブートコードはSDからDDRに転送した後、
  `FENCE.I` を実行してDDRのエントリポイントへ進みます。外部マスターとのキャッシュコヒーレンシはありません。

## SD起動デモ

標準の `soft` ビルドはUART割り込みエコーテストを起動します。
タイマー割り込みによるタスク切り替えは [soft2](soft2/readme.md) を参照してください。

`boot.hex` にはSDイメージのバイト数が組み込まれるため、アプリの変更後は
新しい `boot.hex` でビットストリームを再生成し、同じビルドの `test.sd.bin` を使ってください。

## ビルド

リポジトリのルートから実行します。

```sh
SD_BOOT_LBA=0 CPU18/soft/make
```

`CPU18/soft/boot.hex`はBRAM初期化用、`CPU18/soft/test.sd.bin`はSDカードへの
RAW書き込み用です。同じビルドの2ファイルを使います。

Vivado 2024.2のビルド例です。第1引数はDigilentの`board_files`、第2引数は新規
プロジェクトの出力先です。最後の引数はボードに合わせて`100t`または`50t`とします。

```sh
vivado -mode batch -source CPU18/vivado/build.tcl -tclargs \
    /home/ttt/Desktop/vivado-boards-master/new/board_files /tmp/cpu18-nexys 100t
```

スクリプトはCPU18のRTLと`boot.hex`を直接登録し、MIG、AXI Interconnect、UARTと
SPIを接続します。RTLや`boot.hex`を変更したときは、新しい出力先で再実行できます。
生成されるビットストリームは`cpu18.runs/impl_1/system_wrapper.bit`です。
[DigilentのVivadoボードファイル](https://github.com/Digilent/vivado-boards)

## 実機

1. `test.sd.bin`を、SDカードの`SD_BOOT_LBA`（512バイト単位）からRAWで書き込みます。
   `lsblk`で対象デバイスを確認し、カード上のパーティションをアンマウントします。
   以下はSDカード全体のパスを確認したうえで、専用カードのセクタ0へ書く例です。
   **セクタ0への書き込みは既存パーティション情報を上書きします。**

   ```sh
   sudo dd if=CPU18/soft/test.sd.bin of=/dev/disk/by-id/対象のSDカード \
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
   UART IRQ READY
   ```

## UART割り込みの実機テスト

`SD_BOOT_LBA=0 CPU18/soft/make` でエコーテスト用の
`boot.hex` と `test.sd.bin` を生成します。この組で上記のVivadoビルドと
SDカードの準備を行います。

PCをNexys A7のUSB-UARTに接続し、シリアル端末を115200 baud、8N1、
フロー制御なし、ローカルエコーOFFで開きます。`UART IRQ READY` が出たらキーを押します。
受信文字が一度表示されれば、CPU18がマシン外部割り込みを受けてハンドラ内から送信できています。
ハンドラは受信FIFOを空になるまで読み、送信FIFOが空になったときの割り込みでは文字を出力しません。

## Linuxイメージ用ローダー

CPU18用のRV32 Mモード・NOMMUカーネル `Image` とボード用DTBを指定してビルドします。

```sh
SD_BOOT_LBA=0 CPU18/soft/make /path/to/Image /path/to/cpu18.dtb
```

生成される `CPU18/soft/boot.hex` をVivadoビルドに使い、同時に生成される
`CPU18/soft/linux.sd.bin` をSDカードの指定LBAにRAWで書き込みます。
SDイメージではカーネルを先頭に置き、次の512バイト境界からDTBを配置します。
ローダーはカーネルをDDRの `0x8000_0000`、DTBを `0x87F0_0000` に転送し、
`a0 = 0`、`a1 = 0x87F0_0000` でカーネルに制御を渡します。
カーネルの実行時メモリ領域とDTBの配置が重ならない構成にしてください。
LinuxのCLINTノードにはベース `0x2000_0000`、サイズ `0x10000` を記述し、
`interrupts-extended = <&cpu_intc 3 &cpu_intc 7>;` のようにhart 0の
割り込みコントローラにソフトウェアIRQ 3とタイマーIRQ 7を接続します。

BRAMに入るのはローダーです。ローダーのリンク時に、コード、データ、
スタックの予約領域が16 KiB内に収まるか検査します。
引数なしでビルドすると、UART割り込みデモ用の組が生成されます。

## シミュレーション

```sh
CPU18/tests/run.sh
```

Icarus VerilogとRISC-V GCCを使います。命令・CSR・タイマー・AMOの回帰テストに加え、
BRAMからの起動、SDの複数セクタ読み出し、
DDRへのバイト書き込みと`0x8000_0000`からの命令フェッチ、UARTの結果、
キャッシュヒット、バイトストア後の再読み出し、`FENCE.I`による無効化、DDRのAXIエラー時の停止を検査します。
