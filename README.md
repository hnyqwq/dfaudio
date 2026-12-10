# 星河星语 Xinghe Xingyu

HarmonyOS（鸿蒙）端音频库浏览与离线语音识别应用。对大体量 WwiseAudio 音频导出目录（约 7.6 万条 / 16GB 级别）进行全量分类入库、按分区树浏览试听、离线 Whisper 语音识别，并提供变速播放（0.75x–2.0x，AVPlayer 原生档位）与识别结果导入导出。

> 原项目：[DFAudioStudio（桌面版）](https://github.com/pufferpan/DFAudioStudio) —— 本应用为其鸿蒙端复刻实现，分类规则、索引结构与识别结果交换格式与桌面版互通。

## 下载 Download

正式版（华为应用市场）：[https://appgallery.huawei.com/app/detail?id=yylx.hnyqwq.dfaudio](https://appgallery.huawei.com/app/detail?id=yylx.hnyqwq.dfaudio)

与桌面版共用同一套数据结构与识别结果交换格式，两端互通。

## 功能特性 Features

### 导入与索引
- **任意 zip 压缩包导入**：不挑压缩包内部结构，导入后自动枚举条目、提取元信息入库
- **流式扫描**：原生层直接读取 zip central directory，不整体解压（16GB 级素材无需先解压）
- **增量索引**：路径 + 大小 + 修改时间三元组增量比较，重复扫描自动跳过
- **跨包去重**：同一音频多份存放时按 `(FileName, Size)` 配对，只入库/识别一次
- **自动分类**：内置默认预设（分区 + 干员/活动/地图/皮肤/场景全套标签）与「通用预设」（按目录名推断），可扩展
- **双来源支持**：本地文件选择器导入，或从服务器在线检测 + 下载（支持 manifest.json 自定义清单）

### 浏览与播放
- 卡片化条目列表，按分区/标签浏览，支持按文件名与识别文本搜索
- 单击播放，zip 条目按需解压到缓存（同名复用）
- 播放中的条目高亮显示

### 离线识别
- whisper.cpp 原生推理引擎（OHOS NDK 交叉编译，arm64）
- 模型从服务器在线检测下载，或手动导入 `.bin` 文件
- WAV 解码 + 线性插值重采样到 16k 单声道
- 识别队列：断点续跑、失败重试、双份结果自动同步
- 时长 < 0.35 秒的碎片自动跳过

### 识别结果导入导出
- 交换文件与 PC 桌面版完全互通（UTF-8、PascalCase 键名、大小写不敏感读取）
- 导入前先预演（命中/将更新计数），确认后写库
- 配对键 `(FileName, Size)` 与桌面版一致，双份自动同步

## 服务器部署 Server Deployment

App 通过 `manifest.json` 检测服务器上的可用资源，格式如下：

```json
{
  "models": [
    { "name": "ggml-medium.bin", "file": "models/ggml-medium.bin", "sizeMb": 1530.0 }
  ],
  "zips": [
    { "name": "示例压缩包.zip", "file": "zips/示例压缩包.zip" }
  ],
  "zipParts": [
    { "name": "分卷1", "file": "zips/part001.zip", "sizeMb": 1900.0 }
  ]
}
```

目录约定（无 manifest 时 App 会按固定路径探测）：

```
<SERVER_BASE>/
├─ manifest.json
├─ models/          # Whisper ggml 模型（tiny/base/small/medium/large-v3-turbo/large-v3）
└─ zips/            # 音频压缩包（独立 zip，支持分卷）
```

- `SERVER_BASE` 在 `entry/src/main/ets/services/RemoteCatalog.ets` 中配置
- 检测标准：HTTP 2xx 才算可用，404/超时一律显示「暂无可用」
- zip 分卷说明：每个分卷必须是**独立完整的 zip**（不能用切割式分卷），建议每卷 2GB

## 本地构建 Build

```bash
export DEVECO_SDK_HOME="<DevEco Studio 安装目录>/sdk"
"<DevEco Studio 安装目录>/tools/hvigor/bin/hvigorw.bat" --mode module \
  -p module=entry@default -p product=default assembleHap --no-daemon
```

- 构建产物：`entry/build/default/outputs/default/entry-default-signed.hap`（需配置签名）
- 原生库：`entry/src/main/cpp/`（zip 解析 + whisper.cpp 桥接，CMake 构建，arm64-v8a）

## 项目结构 Project Structure

```
entry/src/main/
├─ ets/
│  ├─ core/
│  │ ├─ data/IndexDb.ets            # 索引库（SQLite WAL，配对键 FileName+Size）
│  │ ├─ indexing/Classifier.ets     # 分类规则（默认预设核心）
│  │ ├─ indexing/ClassifierPreset.ets # 预设机制（DF/通用，可扩展）
│  │ ├─ indexing/WavProbe.ets       # WAV 头解析
│  │ └─ services/                   # Scanner / TranscriptTransfer / TranscriptionQueue
│  ├─ pages/Index.ets               # 沉浸光感框架
│  └─ services/                     # ZipImporter / RemoteCatalog / PlayService / AppState
├─ cpp/
│  ├─ dfaudio_napi.cpp              # NAPI：zip 枚举/解压 + whisper 桥接
├  └─ whisper_bridge.cpp            # whisper.cpp 推理封装
├  ├─ whisper_bridge.cpp
│  └─ third_party/whisper.cpp/      # 推理引擎源码
└─ resources/                       # 中英双语文案（无硬编码）
```

## 注意事项 Notes

- 识别模型体积较大（465MB~3GB），建议 Wi-Fi 环境下载；下载支持断点续传
- 手机存储需预留模型 + 素材的空间（分卷导入按需进行）
- whisper 推理使用设备 CPU，medium 模型速度较慢，优先建议 small 及以下
- 识别结果交换文件键 `Format` 保持不变，与 PC 版互导不受应用改名影响

## LICENSE

本项目遵循原项目 [DFAudioStudio](https://github.com/pufferpan/DFAudioStudio) 的 **MIT 协议**开源，感谢原作者 [pufferpan](https://github.com/pufferpan) 的贡献。

- 本仓库自身的源码同样以 MIT 协议发布
- 第三方组件：whisper.cpp（MIT）等，各自遵循其原始协议
