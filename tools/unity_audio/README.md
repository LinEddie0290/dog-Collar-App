# Unity 音频联调 Quick Start

交付源为音频研究提交 `255eab9`。此目录可独立使用。**Unity Editor 实际验收仍为 BLOCKED**，面板尚未在目标 Editor 编译。只做同机研究联调，不能作为喘气识别或健康结论。

## 1　获取代码

```bash
git clone --filter=blob:none --no-checkout --branch feature/unity-audio-integration-release --single-branch --depth 1 git@github.com:LinEddie0290/dog-Collar-App.git dog-audio-demo
cd dog-audio-demo
git sparse-checkout set --no-cone '/tools/unity_audio/'
git checkout feature/unity-audio-integration-release
cd tools/unity_audio
```

需要团队仓库 SSH 读取权限。使用新的稀疏检出目录即可保留原工作树。远端 main 原有的应用资产与此工具无关。若取得单独 ZIP，解压后进入含本 README 的目录。

## 2　准备环境和音频

在同一台机器上使用 Python 3.12、组员授权的 dog-unity 工程副本和兼容 Editor。对照版本为 dog-unity 本地 main `0eae6c4`、Unity `6000.6.5f1`。接入前请核对当前工程仍提供 `Tools → Dog Collar → WebSocket Step 4 (Generated streaming)` 及 v1 消息。

```bash
python3.12 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
```

Windows PowerShell 用 `py -3.12 -m venv .venv` 和 `.\.venv\Scripts\Activate.ps1`。后续两个终端均从本目录启动并激活该环境。也可直接调用虚拟环境中的 Python。

只需准备要演示的场景。将自备、已获授权的 **50 秒、16 kHz、单声道 PCM16 WAV** 放入本机 `private/wav/`。首次可仅放 `bark.wav`，不需要模型。目录下若有 `sources.json`，中继会额外按场景名核对其中的 wav_sha256。交付目录不提供录音、模型、研究数据或开发者配置。

## 3　启动两个进程

终端 A 启动原声学与双触发服务，监听 127.0.0.1:18761。

```bash
python -m collar_audio.integration.server
```

终端 B 启动中继，监听 127.0.0.1:18762。

```bash
python -m editor_acceptance.relay private/wav private/logs
```

**仅在需要 P3、P4 或 post10 时**，向模型负责人取得授权的冻结 CED-tiny 目录及配套研究头，停止终端 A 的基础服务，再在 A 执行以下命令。两个目录分别应包含冻结版配置、模型代码和 model.safetensors，以及 fold1.npz 至 fold5.npz。模型代码会由 transformers 本地加载，只采用团队审核过的完整目录。校验依据为 weights_manifest.json 和 pant_schedule/weights.sha256，不自动下载模型。

```bash
python -m pip install -r requirements-research.txt
export COLLAR_CED="$PWD/private/ced-tiny"
export COLLAR_HEADS="$PWD/private/heads"
python -m collar_audio.integration.server --research
```

PowerShell 对应环境变量为 `$env:COLLAR_CED="$PWD/private/ced-tiny"`、`$env:COLLAR_HEADS="$PWD/private/heads"`。缺失、版本不匹配或未授权时，使用基础服务及 acoustic / dual 模式。研究服务使用独立五头投票，不改原 Model A。

## 4　安装并运行面板

1. 在 **独立 dog-unity 工程副本** 的 `dog/Assets/Editor/` 放入 [CollarAudioAcceptance.cs](editor_acceptance/CollarAudioAcceptance.cs)，只复制此文件。打开 dog 工程，确认 Console 无编译错误。不要改动组员工作树。
2. 在 VirtualCollar 回放场景进入 Play，打开 WebSocket Step 4，选择生成数据并开始监听 `ws://127.0.0.1:8765/imu`。核对 front、100 Hz、原始数值单位 g 和 deg/s。中继仅接收 v1 generated，首批 seq=0，每批 10 行，首行 t_us=0，间隔 10000 μs。
3. 打开 `Tools → Dog Collar → Audio Acceptance`，选择声轨和模式，点击 Connect。面板的场景选择只控制文件音频，犬的动作需在 Unity 中独立操作。建议先做第一行。
4. 每轮运行至少 50 秒。在发送端正常结束流，等面板提示 Stream ended 后切换模式，重新启动发送和连接。断流时检查两个终端和 Unity Console，重连从新会话零时刻开始。

| WAV 文件 | Unity 动作与建议音频位置 | 模式 | 观察项 |
|---|---|---|---|
| bark.wav | 静止，3 s 吠叫 | acoustic | 声学唤醒、高低功耗切换 |
| silent.wav | 4–12 s 跑动，只有底噪 | dual | 无目标声时的 IMU 触发 |
| pant.wav | 4–12 s 跑动后停止，14–28 s 喘气 | post10 或 P3 | 运动后倒计时、实际模型调用 |
| weak.wav | 静止，3 s 弱声音 | acoustic 或 P4 | 声学状态及筛选 |
| noise.wav | 静止，14–19 s 环境干扰 | P3 | 干扰触发和模型输出 |

面板显示最后一次预测及其时间。没有推理时不能视为阴性。所有能耗为 provisional，文件声音与动作的时间搭配属于演示假设。P3 采用原声学或运动后窗口，P4 用轻量声学筛选，post10 额外开启运动后采集。模型输入为 2 s 完整窗口，步长 1 s。

## 5　证据与排障

Unity 的 /imu 只发送，禁止回传控制消息。中继按 IMU 样本时钟每 20 ms 对齐 320 个 PCM 点，每 50 s 循环一次。行为 label 不进入模型。输入不是 Unity 麦克风实采。声学和双触发未启用专项推理，No model result 属正常。端口冲突、缺文件、seq 跳变或时钟偏移会影响连接，应检查上一会话是否退出。

`private/logs/<session_id>/` 保存输入、输出、会话信息和整段 WAV 副本。Unity 侧 TSV 路径在面板底部。只在本机保留，勿上传日志、录音或密钥。分析命令如下。

```bash
python -m editor_acceptance.inspect_run private/logs/会话ID 面板显示的TSV路径
```

检查 matched_end、UI 行数、时间戳及模式切换。tcp_ms 含服务往返，ui_update_ms 仅为发送批次到主线程处理的延迟。需另留 Editor 版本、项目提交、Console、录屏及断连恢复和长时运行证据，人工验收。
