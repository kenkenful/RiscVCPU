**概要**　5段パイプライン RV32IM＋統合メモリ、ID段で分岐・ジャンプ判定。

JUMP命令をDECODEステージで実施するようにしています。
JUMPの判定に使用するレジスタファイルの値で、間に合わないものはフォワーディングで対処します。
また、ロード命令など原理的に間に合わない場合は、ストールさせます。

```
 a_j = (rs1_de == 0) ? 0 : (!is_load_ex & is_write_back_ex & (rd_ex == rs1_de)) ? alu_out_ex : 
                                (!is_load_mem & is_write_back_mem & (rd_mem == rs1_de)) ? alu_out_mem : 
                                (is_write_back_wb & (rd_wb == rs1_de)) ? write_back_data : regfile[rs1_de]; 
      
b_j = (rs2_de == 0) ? 0 : (!is_load_ex & is_write_back_ex & (rd_ex == rs2_de)) ? alu_out_ex : 
                                (!is_load_mem & is_write_back_mem & (rd_mem == rs2_de)) ? alu_out_mem :
                                (is_write_back_wb & (rd_wb == rs2_de)) ? write_back_data : regfile[rs2_de];  

is_stoll_j  = ((de.i_beq | de.i_bne | de.i_blt | de.i_bge | de.i_bltu | de.i_bgeu) & is_load_ex & ((rd_ex == rs1_de) | (rd_ex == rs2_de)))  |
                    ((de.i_beq | de.i_bne | de.i_blt | de.i_bge | de.i_bltu | de.i_bgeu) & is_load_mem & ((rd_mem == rs1_de) | (rd_mem == rs2_de))) |
                    (de.i_jalr & is_load_ex & (rd_ex == rs1_de)) |
                    (de.i_jalr & is_load_mem & (rd_mem == rs1_de)); 

```


UART送信は `define.sv` の `UART_TX_ADDR`（`0x40600004`）への `SB` に対応します。
同アドレスへのロード、`SH`、`SW` はアクセス異常となります。
ロード依存判定は命令が実際に使用するソースレジスタだけを対象にします。
`FENCE.I` は後続命令の分岐待ちより優先して先読みを破棄し、次の命令を再フェッチします。
これらは `CPU9_2/tests/run.sh` の回帰テストで検証できます。

### トップ階層とメモリの接続

`top.sv` はCPUの命令ポートとデータポートを共有RAMの `mem0` へ直接接続します。
VivadoにはRAM本体の `mem.sv` を登録します。初期化用HEXは `top` の `MEM_FILE` で指定します。

除算・剰余命令（DIV/DIVU/REM/REMU）は、共通の `CPU1/mdiv.sv` を使用します。
Vivadoのプロジェクトにもこのファイルを登録してください。

VivadoでのAXI4-Lite接続、UART Liteのアドレス設定、MMIO回帰テストは
[AXI4-Lite MMIOの手順](../tests/axi_mmio/readme.md) を参照してください。
