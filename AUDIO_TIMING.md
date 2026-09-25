# 扫雷音频与时序检查（Vivado 2020.2）

器件：Nexys4 DDR `xc7a100tcsg324-1`。当前 RTL 在定义 `SAOLEI_ROM` 后，经过综合、布局和布线得到：

| CPU 时钟 | 周期 | 布线后 WNS | TNS | 结果 |
| --- | ---: | ---: | ---: | --- |
| `CLK_DIV=2` | 20 ns（50 MHz） | +0.835 ns | 0 ns | 通过 |
| `CLK_DIV=1` | 10 ns（100 MHz） | −1.409 ns | −567.714 ns | 未通过 |

100 MHz 最差路径是 `u_cpu/memwb_rd_q_reg[4]` 到 `u_cpu/pc_q_reg[4]`；数据路径延迟 11.194 ns，其中逻辑 3.946 ns、布线 7.248 ns。50 MHz 的全局最差路径是高扇出复位网到乘除单元寄存器清零端的恢复时间检查；普通 `cpu_clk` 同步路径 WNS 为 +4.316 ns。50 MHz 报告中 `cpu_clk` 周期为 20 ns，没有未约束的内部终点。板级输入和输出延迟未指定，因此这里评估的是内部同步路径。

`tb_audio_mmio.v` 经 Vivado `xvlog`、`xelab`、`xsim` 仿真通过：音频寄存器读写、背景音 C4、音效 C6、3 ms 到期、输出关闭，以及 256 时钟周期的 PWM 载波均符合预期。测试时钟为 8 MHz，C4 半周期测得 15267 拍，C6 半周期测得 3820 拍。50 MHz 综合时音频模块参数为 `CLK_HZ=50000000`，`AUD_PWM` 推断为开漏缓冲器 `OBUFT`。

使用 xPack RISC-V GCC 15.2.0 重新运行 `saolei/tools/build.ps1` 后，`cpu21_saolei_rom.vh` 已包含当前音频 C 程序；1210 条指令通过 ISA 检查。`tb_saolei_audio.v` 的板级仿真通过：编译后的游戏启用背景音乐，J8 PWM 有高阻/低电平切换，按下选择键会触发选中音效。

复测命令示例：先创建报告目录，再从该目录运行 `tools/check_audio_timing.tcl`，末尾传入 `1 .` 或 `2 .`。Windows 上 Vivado 2020.2 对中文工程路径可能异常退出，可用 `subst X: <仓库路径>` 建立英文盘符别名后运行。

硬件管理器扫描时没有发现已连接的板卡，因此尚未进行 J8 端口实际试听。上板前仍需按目标时钟约束生成比特流。
