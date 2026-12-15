# 扫雷软件与中断接口

[仓库首页](../README.md) · [桌面操作](desktop/README.md) · [FPGA 工程与测试](fpga/README.md) · [现成位流与上板步骤](../FPGA像素扫雷/使用说明.md) · [音频与素材](audio/README.md)

本目录包含游戏软件和配套工具。硬件工程 [pipelined-cpu](../pipelined-cpu) 与本目录同级。下表链接相对本页，命令从**仓库根目录**执行。

| 本目录下的路径 | 用途 |
| --- | --- |
| [sw/saolei.c](sw/saolei.c) · [sw/mmio.h](sw/mmio.h) | 游戏规则、界面、外设地址和格子编码 |
| [sw/isr.c](sw/isr.c) · [sw/start.c](sw/start.c) · [sw/linker.ld](sw/linker.ld) | 启动、固定中断入口、内联汇编与存储布局 |
| [tools/build.ps1](tools/build.ps1) · [check_isa.py](tools/check_isa.py) · [elf2hex.py](tools/elf2hex.py) | 编译 C、核对指令、生成 ROM |
| [tools/fb2png.py](tools/fb2png.py) | 将字符显存转为图片 |
| [desktop/](desktop/README.md) | PyQt5 窗口、鼠标操作、XSim 通信 |
| [fpga/](fpga/README.md) | 生成像素资源、构建、仿真和板上回读 |
| [audio/](audio/README.md) | WAV、音频打包和背景音乐编码 |

处理器外设见 [MMIO](../pipelined-cpu/srcs/rtl/cpu21_mmio.v)，连线见[板级顶层](../pipelined-cpu/srcs/board/cpu21_board_top.v)。[像素显示](../pipelined-cpu/srcs/rtl/cpu21_saolei_video.v)和[字符显示](../pipelined-cpu/srcs/rtl/cpu21_vga.v)共用游戏写入的显存。

## 音频接口

像素版将[背景音乐解码](../pipelined-cpu/srcs/rtl/cpu21_bgm.v)与[游戏音效采样](../pipelined-cpu/srcs/rtl/cpu21_game_sound.v)送入[混音与 PWM 模块](../pipelined-cpu/srcs/rtl/cpu21_audio.v)，从 J8 输出。换曲请按[音频打包说明](audio/README.md#重建与验证)更新资源，重新生成 FPGA 位流。C 中的 `audio_tick()` 仍更新基础音符寄存器，只有旧字符版用它播放八音旋律。

| 地址 | 寄存器 | 用法 |
| --- | --- | --- |
| `0x1180` | `AUDIO_CTRL` | bit0 写 1 启用音频，写 0 关闭 |
| `0x1184` | `AUDIO_BGM` | 写音符 ID，0 为休止符，1..12 为 C4、D4、E4、F4、G4、A4、B4、C5、D5、E5、G5、C6 |
| `0x1188` | `AUDIO_FX` | 全字写入 `(时长毫秒 << 8) | 音符ID`，每次写都会重新触发音效，最长 255 ms |
| `0x118C` | `AUDIO_STATUS` | 只读，bit0 表示音效正在播放 |

## 1. 主菜单、关卡与鼠标中断

CPU 从复位入口 `_start`（`0x0`）执行启动代码，进入 `main()`。程序画出菜单并等待输入。

```mermaid
sequenceDiagram
    participant BG as 背景 main()
    participant LV as 关卡 level_main()（IRQ1 = 0x100）
    participant MS as 鼠标 ISR（IRQ2 = 0x200）
    BG->>BG: 画开始界面（标题 + 绿色"开始"按钮 + 光标框）
    BG->>BG: 点中"开始"按钮 → 写 LEVEL 寄存器 = 1
    Note over BG: 关卡 IRQ1 拉高，CPU 跳到 0x100
    BG->>LV: isr1_entry 保存现场，调用 level_main()
    LV->>LV: 初始化棋盘，首次揭开时布雷
    MS-->>LV: IRQ2 嵌套处理鼠标事件并写入软件队列
    LV->>LV: 轮询事件队列：移动光标 / 揭开 / 插旗
    LV->>BG: 点左上角黄格 = 返回 → 清 LEVEL + uret
    Note over BG: 回到被打断的那条指令，继续等下一次"开始"
```

| 入口 | 地址    | 作用                                | 对应 RTL 参数 |
| ---- | ------- | ----------------------------------- | ------------- |
| 复位 | `0x000` | `_start`：设栈、进 `main`           | `RESET_PC`    |
| IRQ1 | `0x100` | **关卡（游戏）程序** `level_main()` | `IRQ1_VECTOR` |
| IRQ2 | `0x200` | **鼠标读取** `isr_body()`           | `IRQ2_VECTOR` |
| IRQ3 | `0x300` | 备用（只 `uret`）                   | `IRQ3_VECTOR` |

**地址是链接脚本定死的**（`linker.ld` 里 `.text.isr1 0x100 : {...}`），所以先定地址、
再设 RTL 参数，两边成对；不存在"编完才知道地址"的问题。优先级 IRQ3 > IRQ2 > IRQ1，
所以"关卡跑在 IRQ1、鼠标跑在 IRQ2"天然允许鼠标嵌套打断关卡。

中断硬件行为（见 `cpu21_riscv_irq_ctrl.v`）：`irq_i` 上升沿置挂起位；响应时硬件自动清
挂起位、清 `ustatus[0]`（MIE）、把返回地址压进内部 EPC 栈；返回用 **`uret`**；**硬件不保存
任何通用寄存器**。因此：

- `isr1_entry`（游戏体量大会调函数）保存**全部调用者保存寄存器**，并用
  `csrrsi x0,0x004,1` 打开 MIE 让鼠标中断能嵌套；
- `isr2_entry` 只存 `ra`，C 主体 `isr_body` 用 `-ffixed-x1,x5..x7,x10..x17,x28..x31`
  编译，逼 GCC 只用 `s0-s11`（callee-saved，函数自己会存/恢复）和 `sp` —— 这样纯 C
  主体不会破坏被打断的代码；
- 事件流：鼠标/按键 → RTL 事件 FIFO（深 16）→ 中断 → `isr_body` 搬进软件环形队列 →
  主循环调用 `handle_event()`。软件队列满时会记录丢失的事件。

## 2. 固件支持的指令与编译限制

[cpu21_riscv_decoder.v](../pipelined-cpu/srcs/rtl/cpu21_riscv_decoder.v) 实现的是 RV32I 的一个子集：

| 类别   | 有                                           | **没有**                           |
| ------ | -------------------------------------------- | ---------------------------------- |
| R 型   | add sub sll slt sltu xor srl sra or and      | —                                  |
| M 扩展 | mul mulh mulhsu mulhu **divu remu**          | **div / rem（有符号）**            |
| I 型   | addi slti sltiu xori ori andi slli srli srai | —                                  |
| 访存   | **lw / sw / sb**                             | **lb / lh / lbu / lhu / sh**       |
| 高位   | lui                                          | **auipc**                          |
| 控制流 | 6 条分支 + jal + jalr                        | —                                  |
| 系统   | ecall uret csrrw csrrsi csrrci               | mret / sret / fence / ebreak / wfi |

对应做法：不按字节*读*内存（**写**显存用 `sb` 可以）、不做有符号除法、索引运算全用
2 的幂 + 移位/掩码、**不能有 `.data`/`.rodata`**（数据空间读不到 ROM，所以没有带初值的
全局变量、没有字符串/常量表）；字模放在 RTL 里，不在软件里。

## 3. 修改 C 程序后重新生成 ROM

仓库已提供 [cpu21_saolei_rom.vh](../pipelined-cpu/srcs/board/cpu21_saolei_rom.vh)。修改 [sw/](sw) 后再运行下列命令。需要 Python 和 xPack RISC-V GCC 15.2.0，将编译器的 bin 目录加入 PATH，或给脚本传入 `-Prefix`。

```powershell
powershell -ExecutionPolicy Bypass -File .\saolei\tools\build.ps1
```

输出目录 `saolei/build/` 在构建时产生。表中 `sw/`、`tools/`、`build/` 位于 `saolei/`，ROM 头文件输出到同级硬件工程。

| 步骤         | 说明                                                                                         |
| ------------ | -------------------------------------------------------------------------------------------- |
| 编译         | `start.c`/`saolei.c` 正常编；`isr.c` 额外加 `-ffixed-x...`                                   |
| 链接         | `-T sw/linker.ld`；脚本里的 `ASSERT` 会拦住 `.data`/`.rodata`                                |
| **反汇编**   | `build/saolei.lst` ← 这就是"编译出来的汇编"，可以直接读                                      |
| **ISA 检查** | `tools/check_isa.py` 逐条比对指令白名单，出现 `auipc`/`lb`/`lbu`/`div`… 直接报错并给修复提示 |
| 转格式       | `build/saolei.hex`（`$readmemh`）+ `pipelined-cpu/srcs/board/cpu21_saolei_rom.vh`            |

当前实测结果：`text=4840 B, data=0, bss=2516 B`，**1210 条指令全部通过 ISA 检查**，
入口地址 `_start=0x0`、`isr1_entry=0x100`、`isr2_entry=0x200`、`isr3_entry=0x300`。

编译参数里有三处是这颗核/工具链的坑，已经写在脚本注释里：

1. `-march=rv32im_zicsr` —— GCC 15 起 `rv32im` 不含 Zicsr，`csrrsi` 会报
   `unrecognized opcode ... extension 'zicsr' required`；
2. **不要禁链接器松弛**（别加 `-mno-relax`/`-Wl,--no-relax`）—— gcc 的函数调用默认是
   `auipc ra,%pcrel_hi` + `jalr`，要靠链接器松弛压成一条 `jal`；禁掉后 35 条 `auipc`
   会留在代码里（这颗核没有）。用 `-msmall-data-limit=0` 保证松弛不会引入 gp 相对寻址；
3. 中断入口地址必须写在**段声明**上（`.text.isr1 0x100 : {...} > ROM`）——
   只写 `. = 0x100;` 会被 `ld` 忽略（实测 isr1 掉到了 0x14）。

## 4. MMIO 地址表（与 `cpu21_mmio.v` 的译码一致）

| 地址                 | 外设                                                                            |
| -------------------- | ------------------------------------------------------------------------------- |
| `0x0000_1000` | LED 数据寄存器。板级顶层用它驱动数码管，游戏也用它报告剩余雷数和胜负 |
| `0x0000_1004` | 独立数码管数据寄存器。游戏在这里保存本局初始雷数 |
| `0x0000_1100+`       | 鼠标：STATUS / DATA / ACK / CTRL / INPUT / TIME / FRAME / EVCNT / LEVEL / MAGIC |
| `0x0000_1140+`       | 显示控制器：CTRL（光标可见、背景色）/ CURSOR（列、行）/ MAGIC                   |
| `0x0000_1180`–`0x0000_118C` | 音频寄存器，见[音频接口](#音频接口) |
| `0x0000_2000-0x2FFF` | 显存：40 列 × 30 行、每格 2 字节（共 2400 字节）                                |

`LEVEL` 是**软件中断**寄存器：写 1 拉起关卡 IRQ1，关卡返回前写 0 清掉，
否则下次点"开始"没有新的上升沿。`MAGIC`（`0xCAFE0001/2`）可以读来自检 MMIO 是否活着。

格子编码为两个字节：第一个字节低 6 位是字形编号，第二个字节低 3 位是颜色；字形 0 空白、
1..8 数字、9 未揭开、10 旗、11 雷、12 爆炸、13 问号、14 横线、15 实心、16..41 为 A-Z；
颜色是 3 位调色板。

## 5. 运行与验证

- 在 Windows 上双击根目录的 [鼠标扫雷.cmd](../鼠标扫雷.cmd)。首次启动需要编译 XSim 快照。
- 已有 Nexys4 DDR 时，使用[标准版位流](../FPGA像素扫雷/saolei_pixel.bit)。[开关和按键表](../FPGA像素扫雷/使用说明.md)包含 SW3 插旗、SW15 输入选择、鼠标调速与音量。
- 跑扫雷回归时，使用板级顶层及随仓库提供的 ROM，保留 [tb_no_intr.v](../pipelined-cpu/srcs/tb/tb_no_intr.v) 作为通用 CPU 测试。无需复制 `saolei.hex` 或手改测试平台。
- [实板验收记录](../FPGA像素扫雷/上板验收.md)列出最终版检查范围。以下脚本需安装 Vivado，均从仓库根目录执行。

```powershell
python -B pipelined-cpu/tools/verify_saolei.py
python -B saolei/fpga/run.py mouse
python -B saolei/fpga/run.py victory
```

第一条检查三种难度的通关、失败及退出，生成字符显存转储。第二条通过 PS/2 串行输入检查调速、长按和快速点击。第三条采集像素版通关帧。各项输出在脚本打印的临时工作目录中。

## 6. 棋盘与输入

初级 9×9、10 雷，中级 16×16、40 雷，高级 30×16、99 雷。棋盘尺寸在运行时切换。扩大棋盘前要核对 `bfs_q` 的打包方式和 4 KB 数据 RAM 容量。

板载五向键、PS/2 鼠标和键盘共用事件格式。SW0～SW2 接中断输入，玩扫雷时保持关闭。按键和键盘每次发送 8 个位移单位，实体鼠标在进入 FIFO 前先经过调速和按键边沿处理。按住鼠标时重复上报的按键状态只触发一次点击。

PS/2 帧按起始位、8 个数据位、奇校验位和停止位接收。协议自测见 [tb_ps2_mouse.v](../pipelined-cpu/srcs/tb/tb_ps2_mouse.v) 与 [tb_ps2_kbd.v](../pipelined-cpu/srcs/tb/tb_ps2_kbd.v)。
