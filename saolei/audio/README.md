# 像素扫雷声音

[返回仓库首页](../../README.md) · [开发板使用说明](../../FPGA像素扫雷/使用说明.md) · [桌面版控制](../desktop/README.md) · [FPGA 仿真解码试听](../../FPGA像素扫雷/CustomBGM_FPGA试听.wav)

## 操作

Nexys4 DDR 从 J8 音频口输出。将有源音箱或耳机音量先调低。背景音乐用 SW7、SW6，音效用 SW9、SW8。开为 1，关为 0。两组开关相互独立，游戏中即时生效。

| 音量 | 音乐 SW7、SW6 | 音效 SW9、SW8 |
| --- | --- | --- |
| 中 | 00 | 00 |
| 低 | 01 | 01 |
| 高 | 10 | 10 |
| 静音 | 11 | 11 |

桌面版点击顶栏的「音乐」「音效」按钮，或按 B、V，按中、高、静音、低的顺序循环。声音由 PyQt5.QtMultimedia 播放。桌面版根据 XSim 完成的操作播放 WAV，开发板直接输出 PWM。

## 背景音乐

本地演示使用项目组提供的 202612142136.mp4 音轨。原文件 SHA-256 为 `ad952516c8c7354beef49c62feef5a2fbf42ed8336bc2816ad9b6f469d06984d`。曲目演奏者及授权情况未核实，下文的 CC0 许可仅指交互音效。

桌面版循环播放 [music.wav](music.wav)。该音轨由 48 kHz 双声道 AAC 转成 31,250 Hz 单声道，移去开头约 0.12 秒的静音，调整响度，结尾做 32 毫秒淡出，并在循环接点补上短休止。每轮约 16.5 秒。该文件也是 FPGA 构建输入，重新构建无需原始 MP4。

像素版通过 bgm.py 低通滤波和二倍降采样，用 4 位 IMA ADPCM 压缩。片内 bgm.mem 的首字低 18 位为末样本地址，最高位选择播放速率，其余每个字从低位起存放八个样本。bgm_steps.mem 存储步长索引和增量。50 MHz 下每 3,200 拍解码一个样本，整段音乐共 257,813 个样本。循环时同时复位预测值和步长索引。较长的音轨仍能使用每样本 6,400 拍的模式。原有 CPU 音频使能、音效通道及两组音量开关保持有效。未启用 SAOLEI_PIXEL 的旧版电路仍走原有音符寄存器。

## 音效素材及许可

表中“文件”列对应本目录内的 WAV。“原始文件”列记录下载时的名称，原始素材包与项目组提供的 MP4 不随仓库分发。

以下五段交互音效来自两套 [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) 素材，采用复古扫雷风格。未使用微软 Windows 扫雷原始录音。

| 游戏事件 | 文件 | 原始文件 | 作者与来源 |
| --- | --- | --- | --- |
| 插旗 | [flag.wav](flag.wav) | sfx_coin_double7.wav | Juhani Junkala / SubspaceAudio，[512 Sound Effects](https://opengameart.org/content/512-sound-effects-8-bit-style) |
| 拔旗 | [unflag.wav](unflag.wav) | sfx_coin_single2.wav | 同上 |
| 踩雷 | [mine.wav](mine.wav) | sfx_exp_short_hard12.wav | 同上 |
| 胜利 | [win.wav](win.wav) | jingles_NES12.ogg | Kenney，[85 Short Music Jingles](https://opengameart.org/content/85-short-music-jingles) |
| 失败 | [loss.wav](loss.wav) | jingles_NES07.ogg | 同上 |

五个源片段已转成 16 kHz 单声道，去除低频偏移，裁剪静音并调整峰值。open.wav、select.wav 对应普通点击和菜单提示。defeat.wav 按 FPGA 顺序拼接踩雷和失败两段。

## 重建与验证

从包含 `鼠标扫雷.cmd` 的仓库根目录执行 `python -B saolei/audio/pack.py` 重新生成游戏采样 ROM 和桌面辅助 WAV。附加 `--check` 可只校验 ROM。采样 ROM 含 40,960 个有符号 8 位样本，板级时钟为 50 MHz 时每 3,125 拍播放一个。踩雷播放爆炸声，512 毫秒后切换到失败提示。提前返回菜单会中止上一局的音效。

板级电路监听游戏通过 MMIO 写出的剩余雷数和结算状态，首次写入只初始化计数。剩余雷数减一触发插旗，加一触发拔旗。胜利码 0xF00D 和失败码 0xDEAD 直接选择不同片段。音乐和音效在混合前分别调节振幅。两路静音后 PWM 保持在中点，音量切换不改变游戏逻辑。

运行 `python -B saolei/fpga/run.py sound` 逐点比对两轮音乐解码，并检查完整音效采样序列、16 组音量组合、PWM、原 MMIO 和菜单声音。运行 `python -B saolei/fpga/run.py mouse` 检查实际 CPU 的插旗、拔旗、踩雷与通关事件。
