**概要**　5段パイプライン RV32IM＋ロード直後の依存命令のストール。

5段のパイプラインになります。</br>
ロード命令がレジスタファイルに書き戻されるのに3サイクルかかり、さらにDecode/Executeパイプラインレジスタで+1サイクルなので、</br>Execute Stageで書き戻された値を使うことができるのは4Cycle後になります。</br>
普通のコンパイラはそんな忖度をしてくれず、1サイクル後、2サイクル後、3サイクル後にWriteBackされた値を使うコードを生成してくるので、CPU側で対処してあげないといけないです。</br>
ただし、ロードした値を1サイクル後に使用することは、原理的に不可能なため、パイプラインレジスタを1Cycleストールさせることで対処します。


```
// Decode Stage
                          　　　　　 3サイクル後に対処        
a_de = (rs1_de == 0) ? 0 : (is_write_back_wb & (rd_wb == rs1_de)) ? write_back_data : regfile[rs1_de]; 
b_de = (rs2_de == 0) ? 0 : (is_write_back_wb & (rd_wb == rs2_de)) ? write_back_data : regfile[rs2_de];  
```


```
// Execute Stage
　　　　　　　1サイクル後に対処（ただし、load命令は除外）　　　　　　　　　　　　　　　　　　　　　　2サイクル後に対処　 
a = (!is_load_mem & is_write_back_mem & (rd_mem == rs1_ex)) ? alu_out_mem : (is_write_back_wb & (rd_wb == rs1_ex)) ? write_back_data : a_ex;
b = (!is_load_mem & is_write_back_mem & (rd_mem == rs2_ex)) ? alu_out_mem : (is_write_back_wb & (rd_wb == rs2_ex)) ? write_back_data : b_ex;

　　　　　　　　　1サイクル後にロード命令を使用する場合は、ストールさせる。　　　
is_stoll = (is_load_mem & ((rd_mem == rs1_ex) | (rd_mem == rs2_ex)));
```


UARTの送信アドレスは `0x4060_0004`（`UART_MMIO_BASE + 4`）です。
`AXI_MMIO=0` ではこのアドレスへの `SB` で直接送信し、`AXI_MMIO=1` では同じアドレスをAXI UART Liteの送信FIFOとして使います。
同アドレスへのロードや `SH` / `SW` はアクセス異常として扱います。
ロード依存判定に使う `uses_rs1` / `uses_rs2` はパイプライン構造体で保持し、
即値をレジスタ番号と誤認して不要なストールを起こすことを防ぎます。
`CPU8/tests/run.sh` でUARTのアクセス種別と不要なストールの抑止を含めて検証できます。

### トップ階層とメモリの接続

`top.sv`で`riscv_0`、`imem_0`、`dmem_0`を生成します。`riscv.sv`はCPU本体とメモリ要求・応答ポートだけを持ち、HEXファイルの指定は`top`のパラメータで行います。

除算・剰余命令（DIV/DIVU/REM/REMU）は、共通の `CPU1/mdiv.sv` を使用します。
Vivadoのプロジェクトにもこのファイルを登録してください。

VivadoでのAXI4-Lite接続、UART Liteのアドレス設定、MMIO回帰テストは
[AXI4-Lite MMIOの手順](../tests/axi_mmio/readme.md) を参照してください。
