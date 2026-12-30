# CPU3〜CPU14のAXI4-Lite MMIO

各CPUの `top` は、32ビットAXI4-Liteマスター `m_axi` を公開します。
既定のMMIO範囲は `0x20000000`〜`0x2000ffff` です。
`MMIO_BASE` と `MMIO_MASK` で変更できます。

- CPU3〜CPU13（CPU9_2を含む）は、命令と通常データを従来の内蔵RAMで扱い、MMIOアクセスを共通の `CPU0/axi_mmio.sv` に渡します。Vivadoには対象CPUのRTLに加えて、このファイルを登録し、`top.sv` をトップにします。
- CPU14はBRAMから起動し、`m_axi`をDDRの命令フェッチ・データアクセスとUART・SPIのMMIOで共用します。Nexys A7の接続とアドレスは [CPU14のREADME](../../CPU14/readme.md) を参照してください。

## AXI UART Liteへの接続

`m_axi` をAXI InterconnectまたはSmartConnectへ接続し、UART Liteのベースアドレスを
`0x20000000` に割り当てます。CPUとUART Liteは同じクロックと整合したリセットを使います。
CPUの `reset` はHigh有効、AXI側の `aresetn` はLow有効です。
取引中にリセットする場合は、CPUと接続先を一緒にリセットします。

ソフトウェアは `0x20000008` のbit 3（TX FIFO満杯）が0になるまでポーリングし、
`0x20000004` に文字を32ビットストアします。既存の `uart_en` / `uart_tx_data` を使う
サンプルを動かす場合は、`top` の `AXI_MMIO=0` で従来の出力が使えます。
CPU10〜CPU14では内部タイマーが `0x20000020`〜`0x20000027` および
`0x20000040`〜`0x20000047` のうち、各CPUの `MTIME_ADDR` / `MTIMECMP_ADDR` で
定義されたレジスタを優先して処理します。

MMIO命令はAXI応答まで完了を待ちます。応答エラーはCPU3〜CPU9・CPU9_2では
`trap_cause`、CPU10〜CPU14では `mcause` で確認できます。
CPU14のDDRアクセスでAXIエラーが発生した場合は `ddr_fault` が立ちます。

## マルチサイクル除算

CPU3〜CPU14（CPU9_2を含む）のVivadoプロジェクトには、共通の `CPU1/mdiv.sv` も
登録します。DIV、DIVU、REM、REMUはこの除算器を1つ共有します。非ゼロ除算では
商を1クロックに1ビットずつ求め、開始から結果の取り込みまで35クロックかかります。
ゼロ除算は2クロックです。パイプライン段を経由するCPUでは、書き戻しまでの段数が
加わります。CPU14ではAXIメモリ制御の更新タイミングまで結果を保持するため、
待ち時間がさらに加わる場合があります。

## シミュレーション

```sh
tests/axi_mmio/run.sh
```

AW・W・ARの独立したバックプレッシャー、応答待ち中のPC保持、バイトレーン、
符号拡張、ロードと除算・剰余の依存関係、除算中のリセット、アクセスエラー、
非整列アクセスの抑止を確認します。
対象CPUを指定する場合は、例えば `tests/axi_mmio/run.sh 9_2 14` を実行します。
CPU14の場合はRAW SDからDDRへ起動する専用の回帰テストを実行します。
