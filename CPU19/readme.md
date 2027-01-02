# CPU19 — BRAMキャッシュ付きマルチサイクルCPUとmicroSDブート

**概要**　マルチサイクル RV32IMA＋S/Uモード・Sv32、アトミック命令（AMO・LR/SC）、単一hart用CLINT（タイマー・ソフトウェア割り込み）、UART割り込み、microSDブート・128 MiB DDR2（キャッシュ付き）。

## operating-system-in-1000-linesの起動手順

### 1. OSとブートローダーをビルドする

RiscVCPUリポジトリのルートから実行します。
上流のソースを取得済みなら `git clone` は省略できます。

```sh
git clone https://github.com/nuta/operating-system-in-1000-lines.git CPU19/operating-system-in-1000-lines
SD_BOOT_LBA=0 bash CPU19/soft/build_os.sh
```

Clang、RV32向けGCCとGNU binutils、GNU tarを使います。ツールの場所は `CLANG` と
`RISCV_GCC` で指定できます。上流ソースの場所と出力先はスクリプトの第1・第2引数で
指定でき、既定の出力先は `CPU19/soft/os-build/` です。

| 生成物 | 用途 |
| --- | --- |
| `CPU19/soft/os-build/os.sd.bin` | SDカードへ書き込むRAWイメージ。カーネルと `disk.tar` を含みます。 |
| `CPU19/soft/os-build/boot.hex` | FPGAの起動用BRAMに組み込む、同じSDイメージ用のローダーです。 |

`os.sd.bin` はカーネルの直後を512バイト境界にそろえてから `disk.tar` を配置します。
ローダーはカーネルをDDRの `0x8020_0000`、アーカイブをRAMディスクの先頭
`0x87e0_0000` にコピーします。RAMディスクの残りをゼロで初期化し、
MモードのUART用SBIと例外委譲を設定してから `mret` でSモードのカーネルを起動します。

### 2. microSDカードに書き込む

```sh
lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINTS
```

容量とモデルから対象カードを特定し、マウント中のパーティションがあればアンマウントします。
以下の `/dev/sdX` はSDカード**全体**のデバイス名に置き換えてください。
**LBA 0に書き込むと、カードの既存パーティション情報が上書きされます。**

```sh
sudo dd if=CPU19/soft/os-build/os.sd.bin of=/dev/sdX \
    bs=512 seek=0 conv=sync,notrunc,fsync status=progress
```

`seek` は512バイト単位で、ビルド時の `SD_BOOT_LBA` に合わせます。

### 3. FPGAを書き込んで起動する

VivadoにDigilentの `board_files` ディレクトリ、新規ビルド先、
Nexys A7の型番（`100t` または `50t`）、手順1の `boot.hex` を指定します。
次はNexys A7-100Tの例です。

```sh
vivado -mode batch -source CPU19/vivado/build.tcl -tclargs \
    /path/to/board_files /tmp/cpu19-os-nexys 100t CPU19/soft/os-build/boot.hex
```

生成される `/tmp/cpu19-os-nexys/cpu19.runs/impl_1/system_wrapper.bit` を使います。
microSDカードをオンボードスロットに挿し、USB-UART端末を **115200 baud、8N1、
フロー制御なし、ローカルエコーOFF** で開いてから、JTAGでビットストリームを書き込みます。

### 4. UARTでシェルとファイル操作を確認する

`BOOT: SD to DDR complete` の後、VirtIOディスク容量とファイル名が表示され、
シェルの `>` が出ます。端末のEnterはCRを送るように設定してください。

```text
> hello
Hello world from shell!
> readfile
Can you see me? Ah, there you are! You've unlocked the achievement "Virtio Newbie!"
> writefile
wrote 2560 bytes to disk
> readfile
Hello from shell!
```

`readfile` と `writefile` は、上流のサンプルから生成したアーカイブにある `hello.txt` を対象にします。
再起動すると、RAMディスクはSD上の元のアーカイブから初期化されます。

SD、DDR、UARTをモデル化した起動テストは `bash CPU19/tests/run_os.sh` で実行できます。
Verilatorを使う場合は `VERILATOR=verilator bash CPU19/tests/run_os.sh` と指定します。


## SモードとSv32

`riscv.sv` にSモード、Sモード用CSR、`sret`、`medeleg` と `mideleg` を実装しています。
Uモードの `ecall` は `medeleg[8]` でSモードへ委譲できます。Sモードの `ecall` は
`medeleg[9]` をクリアしてMモードのSBIハンドラへ届けます。CLINTとPLICの物理割り込み先は
Mモードで、Sモード用の保留ビットはMモードから `mip` で設定できます。

`top.v` は `mmu.sv` のページウォークを既存のDDRキャッシュとAXI経路に接続します。
命令フェッチ、ロード、ストアおよびアトミック命令のアドレス変換は `satp` で有効化します。
4 KiBページと4 MiBスーパーページに対応し、権限とA/Dビットを処理します。
ページテーブルはDDRに配置します。TLBはなく、ASID幅は0です。
`sfence.vma` は命令として受理され、ページウォークは毎回改めて行われます。
PMPのエントリ数は0です。

### ページフォルト時のCPUとOSの動作

ページテーブルの探索中、`riscv.sv` は命令フェッチなら `FETCH`、データアクセスなら
`EXECUTE` で `mmu_ready` を待ちます。ページフォルトが確定すると `exception_take`
が立ち、対象のロード結果やストアを反映せずに例外処理へ進みます。
CPUは `pc` を委譲先の `stvec` または `mtvec` のベースアドレスに切り替え、
状態を `FETCH` にしてハンドラの命令を取得します。

| 記録する内容 | Sモードへ委譲 | Mモードで処理 |
| --- | --- | --- |
| 例外を起こした命令のPC | `sepc` | `mepc` |
| 例外の原因（命令フェッチ 12、ロード 13、ストア・AMO 15） | `scause` | `mcause` |
| ページフォルトを起こした仮想アドレス（`exception_value`） | `stval` | `mtval` |

命令フェッチのページフォルトでは仮想アドレスは `pc` です。ロードやストアでは
`alu_out` にある実効アドレスです。

外部プロジェクト [`operating-system-in-1000-lines`](https://github.com/nuta/operating-system-in-1000-lines) では、
`stvec` に `kernel_entry` を登録します。`kernel_entry` はレジスタをスタックに保存して
`handle_trap()` を呼びます。Uモードの `ecall` ならシステムコールを処理し、`sepc` を
4進めます。その後、レジスタを復元して `sret` で次の命令へ戻ります。
ページフォルトがSモードに届いた場合、このOSは原因とアドレスを表示して `PANIC` で停止します。
復帰を実装する場合は、例えばページテーブルを修正し、`sepc` をそのままにして
`sret` で同じ命令を再実行します。

### シミュレーション

RISC-V GCCとIcarus Verilogがある環境で、既存のMモード回帰テストと
S/U遷移・Sv32テストを実行できます。

```sh
bash CPU19/tests/run.sh
```

### DDRを使うVirtIOブロックデバイス

外部プロジェクト [`operating-system-in-1000-lines`](https://github.com/nuta/operating-system-in-1000-lines)
のポーリング式ドライバに合わせ、`virtio.sv` を `top.v` に接続しています。

| 物理アドレス | 用途 |
| --- | --- |
| `0x1000_1000〜0x1000_1fff` | Legacy VirtIO MMIO v1。S/Mモードのワードアクセスで操作します。 |
| `0x87e0_0000〜0x87ef_ffff` | DDR上のRAMディスク。1 MiB、512バイト×2048セクタです。 |

キュー0は16エントリです。ドライバが通知レジスタに書くと、デバイスはDDR上の
記述子を読み、1要求につき512バイトを読み書きし、ステータスとUsed Ringを更新します。
通知の書き込みは処理が終わるまで待機します。CPU、MMU、VirtIOは同じDDRキャッシュを
使い、VirtIOが書き込んだワードも既存のキャッシュ無効化処理の対象になります。
読み書きと完了ポーリングは `bash CPU19/tests/run.sh` で検証できます。

## メモリマップと周辺回路

CPU18から引き継いだMモードCSRの `mhartid`（読み取り専用、hart ID 0）と
`mscratch`（32ビット読み書き可能、リセット時0）を使えます。
リセット後は起動用BRAMの`0x0000_0000`から実行します。
`boot.c`がオンボードmicroSDからRAWバイナリを読み出し、AXI InterconnectとMIGを
経由してDDR2へコピーします。UART割り込みデモは `0x8000_0000` から起動します。

| CPUアドレス | 用途 |
| --- | --- |
| `0x0000_0000〜0x0000_3fff` | 共有BRAM。ブートコード、データ、起動時スタック |
| `0x0c00_0000〜0x0c3f_ffff` | CPU内部のPLIC。hart 0のMモード用、UARTはソース1 |
| `0x4060_0000〜0x4060_ffff` | AXI UART Lite、115200 baud、8N1 |
| `0x2000_0000` | hart 0 の `msip`（bit 0） |
| `0x2000_4000` / `0x2000_4004` | hart 0 の `mtimecmp`（下位 / 上位32ビット） |
| `0x2000_bff8` / `0x2000_bffc` | `mtime`（下位 / 上位32ビット） |
| `0x44a0_0000〜0x44a0_ffff` | AXI Quad SPI、Nexys A7オンボードmicroSD |
| `0x8000_0000〜0x87ff_ffff` | AXI Interconnectに割り当てるDDR2領域、128 MiB |
| `0x8000_0000〜0x8000_3fff` | UART割り込みデモのアプリとスタック |

Nexys A7のDDR2全体を `0x8000_0000` からマップします。AXI回帰テストは
`0x8000_fffc` とDDR末尾の `0x87ff_fffc` で、同じキャッシュインデックスを持つ
異なるDDRアドレスの分離とバイト書き込みを検査します。
[Digilent Nexys A7リファレンスマニュアル](https://digilent.com/reference/_media/reference/programmable-logic/nexys-a7/nexys-a7_rm.pdf#page=11)

MIGのキャリブレーション完了後にCPUを起動します。起動時の命令とデータで
`top.v`にインスタンス化した16 KiBの同期Block RAMを共有します。
CPU・UART・SPI IPは50 MHzで動作し、AXI InterconnectがMIGのUIクロックへ変換します。
Clocking Wizardはボードの100 MHzからCPU用50 MHz、MIG入力用100 MHz、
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
`misa` はRV32IMAとS/Uモードを示す `0x4014_1101` を返します。書き込んでも値は固定です。
`mvendorid`、`marchid`、`mimpid` はMモードの読み取り専用CSRで、未割り当てのIDとして0を返します。

CLINTベースは `0x2000_0000` です。`top.v` がMMIO要求を `clint.sv` に振り分け、
CLINTからのタイマー・ソフトウェア割り込み要求をCPUコアに渡します。
上表のCLINTレジスタにはMモードから32ビットのロード・ストアでアクセスします。
`msip` に1を書くと `mip.MSIP` が立ち、`mie.MSIE` と `mstatus.MIE` が有効な
Mモードでは原因コード3の割り込みを受け付けます。
ハンドラで `msip` に0を書いて解除します。同時に要求がある場合の優先順は、
マシン外部、マシンソフトウェア、マシンタイマーです。
UART LiteとAXI Quad SPIのアドレスはDigilentのArty設計例に合わせています。

## PLICとUART割り込み

`top.v` でAXI UART Liteの割り込み出力を `plic.sv` に接続します。
PLICが立ち上がりを保持し、CPUにレベル信号でマシン外部割り込み（原因コード11）を通知します。
CPUはPLICにMモードの32ビットロード・ストアでアクセスします。

| アドレス | レジスタ |
| --- | --- |
| `0x0c00_0004` | UARTの優先度 |
| `0x0c00_1000` | 保留状態。UARTはbit 1 |
| `0x0c00_2000` | 割り込み許可。UARTはbit 1 |
| `0x0c20_0000` | 通知しきい値 |
| `0x0c20_0004` | 読み込みでclaim、ソースIDの書き込みでcomplete |

LinuxのDevice Treeでは、PLICを `sifive,plic-1.0.0` に対応する割り込みコントローラ
として宣言し、`riscv,ndev = <1>;` と `interrupts-extended = <&cpu_intc 11>;`
を指定します。UARTノードは `interrupt-parent = <&plic>;` と
`interrupts = <1>;` を指定します。PLICのMMIO範囲はCPU内部で処理されます。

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

## UART割り込みデモのビルド

リポジトリのルートから実行します。

```sh
SD_BOOT_LBA=0 CPU19/soft/make
```

`CPU19/soft/boot.hex`はBRAM初期化用、`CPU19/soft/test.sd.bin`はSDカードへの
RAW書き込み用です。同じビルドの2ファイルを使います。

Vivado 2024.2のビルド例です。第1引数はDigilentの`board_files`、第2引数は新規
プロジェクトの出力先です。最後の引数はボードに合わせて`100t`または`50t`とします。

```sh
vivado -mode batch -source CPU19/vivado/build.tcl -tclargs \
    /home/ttt/Desktop/vivado-boards-master/new/board_files /tmp/cpu19-uart-nexys 100t
```

スクリプトはCPU19のRTLと`boot.hex`を直接登録し、MIG、AXI Interconnect、UARTと
SPIを接続します。RTLや`boot.hex`を変更したときは、新しい出力先で再実行できます。
生成されるビットストリームは`cpu19.runs/impl_1/system_wrapper.bit`です。
[DigilentのVivadoボードファイル](https://github.com/Digilent/vivado-boards)

## UART割り込みデモの実機手順

1. `test.sd.bin`を、SDカードの`SD_BOOT_LBA`（512バイト単位）からRAWで書き込みます。
   `lsblk`で対象デバイスを確認し、カード上のパーティションをアンマウントします。
   以下はSDカード全体のパスを確認したうえで、専用カードのセクタ0へ書く例です。
   **セクタ0への書き込みは既存パーティション情報を上書きします。**

   ```sh
   sudo dd if=CPU19/soft/test.sd.bin of=/dev/disk/by-id/対象のSDカード \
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

`SD_BOOT_LBA=0 CPU19/soft/make` でエコーテスト用の
`boot.hex` と `test.sd.bin` を生成します。この組で上記のVivadoビルドと
SDカードの準備を行います。

PCをNexys A7のUSB-UARTに接続し、シリアル端末を115200 baud、8N1、
フロー制御なし、ローカルエコーOFFで開きます。`UART IRQ READY` が出たらキーを押します。
受信文字が一度表示されれば、CPU19がマシン外部割り込みを受けてハンドラ内から送信できています。
ハンドラは受信FIFOを空になるまで読み、送信FIFOが空になったときの割り込みでは文字を出力しません。

## シミュレーション

```sh
bash CPU19/tests/run.sh
```

Icarus VerilogとRISC-V GCCを使います。命令・CSR・タイマー・AMOの回帰テストに加え、
BRAMからの起動、SDの複数セクタ読み出し、
DDRへのバイト書き込みと`0x8000_0000`からの命令フェッチ、UARTの結果、
キャッシュヒット、バイトストア後の再読み出し、`FENCE.I`による無効化、DDRのAXIエラー時の停止を検査します。
