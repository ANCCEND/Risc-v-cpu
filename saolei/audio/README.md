# 像素扫雷声音

## 操作

Nexys4 DDR 从 J8 音频口输出。将有源音箱或耳机音量先调低。背景音乐用 SW7、SW6，音效用 SW9、SW8。开为 1，关为 0。两组开关相互独立，游戏中即时生效。

| 音量 | 音乐 SW7、SW6 | 音效 SW9、SW8 |
| --- | --- | --- |
| 中 | 00 | 00 |
| 低 | 01 | 01 |
| 高 | 10 | 10 |
| 静音 | 11 | 11 |

桌面版点击顶栏的「音乐」「音效」按钮，或按 B、V，按中、高、静音、低的顺序循环。声音由 PyQt5.QtMultimedia 播放。桌面版根据 XSim 完成的操作播放 WAV，开发板直接输出 PWM。

## 下载素材及许可

以下录音来自两套 [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/) 素材，采用复古扫雷风格。未使用微软 Windows 扫雷原始录音。

| 游戏事件 | 文件 | 原始文件 | 作者与来源 |
| --- | --- | --- | --- |
| 插旗 | flag.wav | sfx_coin_double7.wav | Juhani Junkala / SubspaceAudio，[512 Sound Effects](https://opengameart.org/content/512-sound-effects-8-bit-style) |
| 拔旗 | unflag.wav | sfx_coin_single2.wav | 同上 |
| 踩雷 | mine.wav | sfx_exp_short_hard12.wav | 同上 |
| 胜利 | win.wav | jingles_NES12.ogg | Kenney，[85 Short Music Jingles](https://opengameart.org/content/85-short-music-jingles) |
| 失败 | loss.wav | jingles_NES07.ogg | 同上 |

五个源片段已转成 16 kHz 单声道，去除低频偏移，裁剪静音并调整峰值。桌面版的 music.wav 按游戏 ROM 内的八音序列生成，open.wav、select.wav 对应普通点击和菜单提示。defeat.wav 按 FPGA 顺序拼接踩雷和失败两段。

## 重建与验证

在工程根目录执行 `python -B saolei/audio/pack.py` 重新生成游戏采样 ROM 和桌面辅助 WAV。附加 `--check` 可只校验 ROM。采样 ROM 含 40,960 个有符号 8 位样本，板级时钟为 50 MHz 时每 3,125 拍播放一个。踩雷播放爆炸声，512 毫秒后切换到失败提示。提前返回菜单会中止上一局的音效。

板级电路监听游戏通过 MMIO 写出的剩余雷数和结算状态，首次写入只初始化计数。剩余雷数减一触发插旗，加一触发拔旗。胜利码 0xF00D 和失败码 0xDEAD 直接选择不同片段。音乐和音效在混合前分别调节振幅。两路静音后 PWM 保持在中点，音量切换不改变游戏逻辑。

运行 `python -B saolei/fpga/run.py sound` 检查完整采样序列、16 组音量组合、PWM、原 MMIO 和菜单声音。运行 `python -B saolei/fpga/run.py mouse` 检查实际 CPU 的插旗、拔旗、踩雷与通关事件。
