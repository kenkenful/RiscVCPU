**概要**　5段パイプライン RV32IM＋命令・データ統合メモリ。

5段のパイプラインになります。命令メモリとデータメモリをマージしました。</br>

if分の条件式の順序は、
jumpよりstollを先に書いてあげないと、ただしく条件付き分岐が判定されないためNGです。

```
 //FETCH/DECODE pipeline reg
    always_ff@(posedge clk)begin
      if(is_stoll)begin
        pc_de <= pc_de;
        pc_plus_de <= pc_plus_de;
      end else if(is_jump)begin
        pc_de <= 0;
        pc_plus_de <= 0;
      end else begin
        pc_de <= pc;
        pc_plus_de <= pc_plus;
      end
    end

```

### トップ階層とメモリの接続

`top.sv` はCPUの命令ポートとデータポートを共有RAMの `mem0` へ直接接続します。
VivadoにはRAM本体の `mem.sv` を登録します。初期化用HEXは `top` の `MEM_FILE` で指定します。

除算・剰余命令（DIV/DIVU/REM/REMU）は、共通の `CPU1/mdiv.sv` を使用します。
Vivadoのプロジェクトにもこのファイルを登録してください。

VivadoでのAXI4-Lite接続、UART Liteのアドレス設定、MMIO回帰テストは
[AXI4-Lite MMIOの手順](../tests/axi_mmio/readme.md) を参照してください。
