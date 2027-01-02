# CPU19 — BRAMキャッシュ付きマルチサイクルCPUとmicroSDブート

**概要**　マルチサイクル RV32IMA＋S/Uモード・Sv32、アトミック命令（AMO・LR/SC）、単一hart用CLINT（タイマー・ソフトウェア割り込み）、UART割り込み、microSDブート・128 MiB DDR2（キャッシュ付き）。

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

同梱の [`operating-system-in-1000-lines`](operating-system-in-1000-lines/kernel.c#L538) では、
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

同梱の `operating-system-in-1000-lines` をNexys A7で起動するには、別途UART用のSBI、
Sモードへのブート処理、およびQEMU用VirtIOの扱いを決める必要があります。


CPU17をベースに、MモードCSRの `mhartid`（読み取り専用、hart ID 0）と
`mscratch`（32ビット読み書き可能、リセット時0）を追加しました。
リセット後は起動用BRAMの`0x0000_0000`から実行します。
`boot.c`がオンボードmicroSDからRAWバイナリを読み出し、AXI InterconnectとMIGを
経由してDDR2の`0x8000_0000`にコピーします。転送後は`FENCE.I`を実行し、
`0x8000_0000`の`_start`へジャンプします。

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
| `0x8000_0000〜0x8000_3fff` | 上のDDR2領域内のアプリとスタック |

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

## ビルド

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
    /home/ttt/Desktop/vivado-boards-master/new/board_files /tmp/cpu18-nexys 100t
```

スクリプトはCPU19のRTLと`boot.hex`を直接登録し、MIG、AXI Interconnect、UARTと
SPIを接続します。RTLや`boot.hex`を変更したときは、新しい出力先で再実行できます。
生成されるビットストリームは`cpu18.runs/impl_1/system_wrapper.bit`です。
[DigilentのVivadoボードファイル](https://github.com/Digilent/vivado-boards)

## 実機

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

## Linuxイメージ用ローダー

CPU18では、RV32・Mモード・単一hart・MMUなしのLinuxを、microSDからDDRへ転送して起動します。
以下はLinux 6.12を使う手順です。コマンドはRiscVCPUリポジトリのルートから実行します。

### 1. カーネルのビルド環境を用意する

Ubuntu／DebianのホストPCに、カーネルのビルドとDTBの生成に使うツールをインストールします。

```sh
sudo apt install git build-essential gcc-riscv64-linux-gnu \
    bc bison flex libssl-dev libelf-dev device-tree-compiler
```

`riscv64-linux-gnu-` はクロスツールチェーンの接頭辞です。カーネル設定でRV32を選ぶと、
コンパイラとリンカにRV32向けのオプションが渡されます。
`CPU18/linux-cpu18` にLinux 6.12のソースを取得済みなら、次のクローンは省略できます。

```sh
git clone --depth 1 --branch v6.12 \
    https://github.com/torvalds/linux.git CPU18/linux-cpu18
```

### 2. CPU18向けカーネルを設定してビルドする

新規ビルドでは最小設定から始め、UART Liteコンソールと簡易シェルを含むinitramfsを組み込みます。
`make allnoconfig` は既存の `.config` を作り直します。設定済みの場合は、
`make allnoconfig` を省略して必要な設定を追加できます。

```sh
CPU18/initramfs/make

(
    cd CPU18/linux-cpu18
    export ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu-

    make allnoconfig
    scripts/config \
        -e NONPORTABLE -d ARCH_RV64I -e ARCH_RV32I \
        -d MMU -e RISCV_M_MODE -d SMP \
        -d RISCV_ISA_C -d FPU -d RISCV_ISA_V \
        -e PRINTK -e TTY -e SERIAL_UARTLITE -e SERIAL_UARTLITE_CONSOLE \
        -e BLK_DEV_INITRD -e BINFMT_ELF_FDPIC -e INITRAMFS_COMPRESSION_NONE \
        --set-str INITRAMFS_SOURCE ../initramfs/initramfs.list
    make olddefconfig

    grep -E 'ARCH_RV32I|RISCV_M_MODE|CONFIG_MMU|CONFIG_SMP|RISCV_ISA_C|CONFIG_FPU|RISCV_ISA_V|CLINT_TIMER|SIFIVE_PLIC|SERIAL_UARTLITE' .config
    make -j"$(nproc)" Image
    file vmlinux
)
```

`.config` で `CONFIG_ARCH_RV32I=y`、`CONFIG_RISCV_M_MODE=y`、
`# CONFIG_MMU is not set` を確認します。CLINTとPLICは `CONFIG_CLINT_TIMER=y`、
`CONFIG_SIFIVE_PLIC=y` になります。`file vmlinux` の出力は32ビットRISC-V ELFです。
SDイメージの入力には `CPU18/linux-cpu18/arch/riscv/boot/Image` を使います。
[Linux 6.12のRISC-Vカーネル設定](https://github.com/torvalds/linux/blob/v6.12/arch/riscv/Kconfig)

[`initramfs/make`](initramfs/make) は、シェルをRV32IMA・ILP32の位置独立ELFとして
ビルドします。シェルはカーネルに内蔵され、`/init` として直接起動します。
SDカードにはブートローダー用のRAWイメージを書き込み、ルートファイルシステムは
カーネルに内蔵したinitramfsを使います。

### 3. DTBとSDイメージを作る

[`cpu18.dts`](cpu18.dts) には、Nexys A7向けの50 MHzのCPU・タイマー、
128 MiBのDDR、CLINT、PLIC、115200 baudのUART Liteを記述しています。
同梱の [`cpu18.dtb`](cpu18.dtb) を使えます。DTSを編集した場合は `dtc` で再生成します。

`CPU18/soft/make` はブートローダーのビルドに既定で
`/opt/riscv/bin/riscv32-unknown-elf-gcc` を使います。別のツールチェーンを使う場合は、
RV32に対応するGCCの実行ファイルを `RISCV_GCC` で指定します。

```sh
dtc -I dts -O dtb -o CPU18/cpu18.dtb CPU18/cpu18.dts
SD_BOOT_LBA=0 CPU18/soft/make \
    CPU18/linux-cpu18/arch/riscv/boot/Image CPU18/cpu18.dtb
```

生成物はFPGAの起動用BRAMに入れる `CPU18/soft/boot.hex` と、SDカードに書き込む
`CPU18/soft/linux.sd.bin` です。FPGA用ビットストリームには、このビルドで生成した
`boot.hex` を組み込みます。Vivadoの手順は上の[ビルド](#ビルド)を参照してください。

### 4. SDカードにRAWで書き込む

```sh
lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINTS
```

容量とモデルを確認し、対象のSDカードを特定します。マウント中のパーティションが
あればアンマウントします。以下の `/dev/sdX` は、確認したカード全体のデバイス名に
置き換えてください。**LBA 0に書き込むと、カードの既存パーティション情報が上書きされます。**

```sh
sudo dd if=CPU18/soft/linux.sd.bin of=/dev/sdX \
    bs=512 seek=0 conv=sync,notrunc,fsync status=progress
```

`seek` は512バイト単位で指定し、ビルド時の `SD_BOOT_LBA` とそろえます。
書き込みが完了したらカードをNexys A7に挿し、同じビルドのビットストリームで起動します。
起動ログはUSB-UARTで115200 baud、8N1、フロー制御なしで確認します。
`Run /init as init process` の後に `CPU18 shell. Type help.` と `cpu18#` が出たら、
次のようにコマンドを入力し、それぞれEnterを押します。

```text
cpu18# help
help  echo [text]  pwd  cd [dir]  ls [dir]  cat file
cpu18# echo hello
hello
cpu18# pwd
/
cpu18# ls /
```

シェルが使えるコマンドはこの6つです。BusyBox、外部コマンド、パイプ、
リダイレクトを使うには別途対応が必要です。シェルを変更してカーネルを再ビルドしたら、
SDイメージを書き直します。`boot.hex` の内容が変わった場合は、そのファイルを組み込んだ
ビットストリームも再生成します。`boot.hex` が書き込み済みのビットストリームに
使ったファイルと同一なら、ビットストリームはそのまま使えます。

Linux用ローダーは `BOOT: SD init complete` を表示した後、256 KiB転送するごとに
`BOOT: copied another 256 KiB` を表示します。標準ビルドのSPIクロックは
50 MHz ÷ 128（約390.6 kHz）です。3.1 MBのイメージではデータ転送だけで約64秒かかり、
SDコマンドやDDRへの書き込み時間が加わります。手動で作ったVivadoプロジェクトでも、
CPU・UART・SPI IPの入力クロックを50 MHz、SPIの分周比を128にそろえてください。

### SDイメージの配置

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
