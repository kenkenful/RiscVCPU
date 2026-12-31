**概要**　2段パイプライン RV32IM＋CSR、アトミック命令（AMO・LR/SC）、マシンタイマー割り込み。

CPU4をベースにcsrとアトミック命令、タイマー割り込みを追加しました。</br>
割り込みから復帰するアドレスは、jumpのときはjump先のアドレスを指定するようにしています。

```
csr_reg.mepc             <= is_jump ? jump_addr : pc;
```

データメモリは、クロックの立ち下がりでデータをロードし、半サイクル後のクロックの立ち上がりでデータをストアすることで
アトミック命令を実現しています。
```
// load
always_ff@(negedge clk) begin
  if(is_load) load_data = mem[mem_addr];
end
    
// store
always_ff@(posedge clk)begin
  if(is_store) mem[mem_addr] <= store_data;
end
```

csrとアトミック命令をサポートするため、ソフトウェアのビルド時のオプションを変更しています。
```
-march=rv32ima_zicsr
```


## CSR・タイマー・アトミック命令の修正

CPU11の同期命令フェッチを維持し、分岐・例外・割り込み・MRETで先読み命令を破棄します。
例外のmepcは実行命令のpc_de、割り込みのmepcは成立した分岐先またはpc_plus_deです。
常に0だったストール制御を除き、命令メモリのストール入力を0に固定しました。
データメモリは立ち下がりで旧値を読み、立ち上がりでAMOの更新と旧値の返却を行います。
LR.Wはrs2=0だけを許可し、SCは成功・失敗後に予約を消費します。通常のストアも予約を無効化します。
単一CPU・専用RAMを対象とし、外部DMA等による予約無効化・排他制御は未実装です。

mtimeはリセット解除後、割り込み許可に関係なく毎クロック進みます。
MIP.MTIPはmtime >= mtimecmpを反映する読み出し専用ビットです。
MRETで保留状態を消さず、比較値を将来に設定すると解除されます。
タイマーはMモードのLW/SWでアクセスし、上位語も扱えます。

| アドレス | 内容 |
| --- | --- |
| 0x20000020 | mtime下位32ビット |
| 0x20000024 | mtime上位32ビット |
| 0x20000040 | mtimecmp下位32ビット |
| 0x20000044 | mtimecmp上位32ビット |

mtimecmpは下位を0xffffffff→新しい上位→新しい下位の順に書き込んでください。
mtimeは上位→下位→上位と読み、上位が変わった場合は再試行してください。

CSRのRMWを共通化し、CSRRS/CSRRCのrs1=x0と即値版の即値0では書き込みを抑止します。
CSRRW/CSRRWIのrd=x0では読み出しを抑止します。mstatusを32ビットに修正し、
MIE/MPIE/MPPを実装、MPPはM/U、mieはMTIE、mtvecはDirect/Vectored、mepcは4バイト整列に制限します。
MRETはMモードだけで許可し、復帰後にMPPをUへ戻します。

PMP保護回路は未実装のため、PMPエントリ数0としてpmpcfg/pmpaddrは0固定・書き込み無視です。
pmpaddr10〜15の定義を0x3ba〜0x3bfへ修正しました。
`CPU11/tests/run.sh` でCSRの制約、64ビットタイマー、割り込み復帰先、不正LR、
AMO直後のロードとLR/SC予約などを検査できます。FPGAの半サイクル経路のタイミングは別途確認が必要です。

### トップ階層とメモリの接続

`top.sv`で`riscv_0`、`imem_0`、`dmem_0`を生成します。`riscv.sv`はCPU本体とメモリ要求・応答ポートだけを持ち、HEXファイルの指定は`top`のパラメータで行います。

除算・剰余命令（DIV/DIVU/REM/REMU）は、共通の `CPU1/mdiv.sv` を使用します。
Vivadoのプロジェクトにもこのファイルを登録してください。

VivadoでのAXI4-Lite接続、UART Liteのアドレス設定、MMIO回帰テストは
[AXI4-Lite MMIOの手順](../tests/axi_mmio/readme.md) を参照してください。
