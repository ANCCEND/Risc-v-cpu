# Nexys4 DDR 像素扫雷

目标器件为 Artix-7 `xc7a100tcsg324-1`。Vivado 2020.2，板载 100 MHz 时钟，CPU 50 MHz，像素使能 25 MHz。VGA 输出 640 × 480、RGB444，每行 800 个像素周期，每帧 525 行，刷新率约 59.52 Hz。

## 上板操作

使用现成位流时，请看[上板说明和开关表](../../FPGA像素扫雷/使用说明.md)。[标准版](../../FPGA像素扫雷/saolei_pixel.bit)可独立运行。[VIO 调试版](../../FPGA像素扫雷/板上调试)需要配套探针文件。下载到易失性配置区后断电需要重新下载。

## 鼠标调速

SW15 拨高选择实体鼠标。SW5、SW4 从低速到高速依次为 01、00、10、11。详见[档位与每格计数](../../FPGA像素扫雷/使用说明.md#鼠标调速)、[点击处理](../../FPGA像素扫雷/使用说明.md#鼠标点击)和[两路音量设置](../audio/README.md)。

[鼠标位移模块](../../pipelined-cpu/srcs/rtl/cpu21_mouse_scale.v) 在 PS/2 解码之后、MMIO 事件 FIFO 之前分别累积横纵两个方向的小数余量。切档时清除硬件小数余量。软件继续按每格 8 个单位处理，无需重新编译游戏 ROM。

## 画面与数据

| 难度 | 格数 | 雷数 | 目标安全格 | 每格像素 |
| --- | --- | --- | --- | --- |
| 初级 | 9 × 9 | 10 | 71 | 32 × 32 |
| 中级 | 16 × 16 | 40 | 216 | 20 × 20 |
| 高级 | 30 × 16 | 99 | 381 | 20 × 20 |

- 左上角显示总雷数减旗数，插旗过多可以为负数。右上计时从首次揭开安全格开始，胜负后停止，最大 99 分 59 秒。下方显示已揭开格数与进度，结束时换成胜负提示。
- 游戏仍由原 RISC-V CPU 运行原版扫雷 ROM。显示控制器不读地雷位置。它在垂直消隐期间读取 CPU 写入的 600 个 32 位显存字，识别菜单选中颜色、棋盘字形、光标和 MMIO 状态。每帧只展示一次快照，防止扫描过程中一半棋盘先更新。
- [cpu21_pixel_state.v](../../pipelined-cpu/srcs/rtl/cpu21_pixel_state.v) 负责快照、统计、十进制转换和计时。[cpu21_saolei_video.v](../../pipelined-cpu/srcs/rtl/cpu21_saolei_video.v) 负责像素坐标、图块和光标叠加，并让同步信号经过与颜色数据相同的流水延迟。
- 使用与电脑端相同的山景、机器人和图形素材，针对 VGA 重新排版。静态界面和格子共用 8 × 8 图块，30,292 个图块引用去重为 3,103 个图块，256 色调色板。原始字符显存仍可供其他仿真测试使用。电脑端的硬件面板、全屏按钮和机器人快捷重开属于桌面交互，不在 FPGA 上显示。
- 设计使用内部存储，不依赖外接显卡、DDR 控制器、Qt 窗口或电脑运行游戏。下载后需保持供电。

## 构建

下列 PowerShell 命令均从[仓库根目录](../../README.md)执行，与克隆或解压后的外层文件夹名无关。直接使用现成 bit 文件时可跳过本节。命令行方式会复制源文件到独立英文目录，不覆盖已有 Vivado 工程。省略 `--work` 会自动生成新目录。安装路径不同可将 `XILINX_VIVADO` 设为包含 bin 的安装目录。

```powershell
python -B saolei/fpga/run.py build
python -B saolei/fpga/run.py build --vio
```

两个命令会分别打印 `Work directory`。进入相应输出目录查找 `saolei.bit`，无需到仓库里寻找新文件。第一条生成标准版，随仓库发布时改名为 `saolei_pixel.bit`。第二条增加实验用 VIO。两者均执行综合、优化、布局、布线和时序检查。标准版不含远程按键接口。带 VIO 版包含同次构建的 `saolei.bit` 和 `saolei.ltx`，请配套使用。

在 Vivado 中使用项目方式时，建议将所需工程解压到英文路径中的新目录，在 Vivado Tcl Console 中进入 [pipelined-cpu](../../pipelined-cpu) 后执行 `source -encoding utf-8 create_project_saolei.tcl`，生成 `pipelined-cpu-saolei.xpr`。这个工程模板默认清理其同名旧工程生成物，请先保存已有工程。它已添加 [六份图像与声音 mem 文件](../../pipelined-cpu/srcs/pixel) 并定义 `SAOLEI_ROM` 和 `SAOLEI_PIXEL`。只定义前者可用原始字符显示。通用 `create_project.tcl` 默认程序并非扫雷。

板上的美术资源由 `make_art.py` 离线生成。已有 mem 文件齐全时无需执行。修改素材后可用含 PyQt5 和微软雅黑字体的 Windows Python 执行 `python -B saolei/fpga/make_art.py`。资源变化会改变画面签名，需同步更新实验用的对照值。

## 测试

从仓库根目录选择需要的测试。测试脚本为 [run.py](run.py)，结果写入各自新建的工作目录。已有输出样例见[验收记录](../../FPGA像素扫雷/验收记录)。

```powershell
python -B saolei/fpga/run.py hud
python -B saolei/fpga/run.py sound
python -B saolei/fpga/run.py mouse
python -B saolei/fpga/run.py mouse-netlist
python -B saolei/fpga/run.py netlist
python -B saolei/fpga/run.py sim
python -B saolei/fpga/run.py victory
```

- `sound` 比对两轮 ADPCM 解码，并验证采样播放、音量混合、MMIO 和游戏启动音效。
- `mouse` 通过 PS/2 引脚发送位移和点击包，检查四档灵敏度、反向移动、切档以及 CPU 读取事件的数量。长按测试覆盖选难度、开局、揭格、插拔旗、返回、失败与胜利。每次长按连续发出五个按下状态包，要求松开前 CPU 只读到一次点击。
- `mouse-netlist` 对综合后的调速模块测试全部 8 位有符号输入和各档可达余量。
- `hud` 检查计时、超量插旗、数值和胜负状态。测试时缩短秒计数周期。
- `netlist` 专门综合信息栏，用门级功能网表逐一检查 0 到 381 的显示值、负号和进度。
- `sim` 和 `victory` 运行完整板级顶层与 CPU，采样 VGA 输出引脚并还原 PNG，覆盖三档、插旗、踩雷、返回和初级通关。仿真里加速按键采样，游戏不会等现实中的一秒才走下一步，截图的计时可以为零。
- `tb_saolei_video` 是像素测试台。既有的 `tb_saolei` 加 `fb2png.py` 只看底层 40 × 30 字符显存，两种输出不同。

## 可选的 JTAG 核验

仅限带 VIO 的版本。先在 Vivado 确认所连接设备及序列号，进入[板上调试](../../FPGA像素扫雷/板上调试)或本次带 VIO 的构建输出目录。三个文件 `saolei.bit`、`saolei.ltx`、`lab.tcl` 应位于同一目录。使用 Vivado 目标路径最后一段，包含通道后缀。只读检查已配置的测试电路用 `read`。显式改为 `load` 会临时替换目标器件的配置。

```powershell
$target = Read-Host 'Vivado 目标路径最后一段'
vivado -mode batch -source lab.tcl -tclargs $target read
```

`play` 用于刚下载后、未开始过游戏的默认菜单。期间保持 SW0～SW3 为 0，不要同时操作外设。它通过 VIO 模拟板载按键，走原按钮采样、事件队列和中断链路，验证初级通关、停表、切换高级、返回、中级踩雷及回到菜单。自动步骤依赖当前 ROM 的确定性首局布局。

`load_test` 会先临时下载再执行 `play`。此模式会替换当前电路并操作游戏，只在需要自动验收时使用。

板上对每帧 307,200 个可见 RGB444 输出值按扫描顺序累积 32 位签名。将 `play` 或 `load_test` 的 Vivado 日志和上述两个像素仿真目录传给 `compare_board.py`，即可核对多组画面。只对输入模式和时间数字使用板上的实际状态，棋盘内容来自仿真输出。签名一致能核对数字显示链路，不能替代对外接 VGA 线材、模拟信号质量和实体显示器的目视检查。
