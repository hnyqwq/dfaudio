// whisper.cpp 桥接：模型加载、WAV 解码重采样、转写
// 与 dfaudio_napi.cpp 的 WhisperLoad/WhisperTranscribe 桩对接
#include "whisper.h"
#include <string>
#include <vector>
#include <mutex>
#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdint>
#include <hilog/log.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "DFAudio"

static whisper_context* g_ctx = nullptr;
static std::mutex g_mutex;
static std::atomic<bool> g_cancel{false};
static std::atomic<int> g_progress{-1}; // 当前转写进度百分比，-1 = 空闲，-2 = 编码阶段
static std::atomic<int> g_encodeSeg{0};  // 已开始的编码段数（每段约 30s 音频）
static std::atomic<int> g_encodeTotal{0}; // 估算的编码总段数

// ---------------- WAV 解码（支持 PCM16/PCM8/Float32，含重采样到 16k 单声道） ----------------

static uint16_t rd16(const uint8_t* p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t rd32(const uint8_t* p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

// 解析 RIFF 头并把数据块按 PCM 归一化为 double 采样（多声道取平均）
static bool readWavPcm(const std::string& path, std::vector<float>& mono,
                       int& sampleRate, int& channels, int& bits) {
    FILE* f = fopen(path.c_str(), "rb");
    if (!f) return false;

    uint8_t hdr[12];
    if (fread(hdr, 1, 12, f) != 12 || rd32(hdr) != 0x46464952 /*RIFF*/) { fclose(f); return false; }

    uint32_t fmtRate = 0;
    int fmtBits = 0, fmtChannels = 0;
    uint16_t fmtTag = 1;
    std::vector<uint8_t> data;
    bool haveData = false;

    // 遍历块
    while (true) {
        uint8_t bh[8];
        if (fread(bh, 1, 8, f) != 8) break;
        const uint32_t len = rd32(&bh[4]);
        if (rd32(bh) == 0x20746D66 /*fmt */) {
            uint8_t fmt[40];
            const size_t rl = len < 40 ? len : 40;
            if (fread(fmt, 1, rl, f) != rl) break;
            fmtTag = rd16(&fmt[0]);
            fmtChannels = rd16(&fmt[2]);
            fmtRate = rd32(&fmt[4]);
            fmtBits = rd16(&fmt[14]);
            fseek(f, len - rl + (len % 2), SEEK_CUR);
        } else if (rd32(bh) == 0x61746164 /*data*/) {
            data.resize(len);
            if (fread(data.data(), 1, len, f) != len) { data.clear(); break; }
            haveData = true;
            break;
        } else {
            fseek(f, len + (len % 2), SEEK_CUR);
        }
    }
    fclose(f);

    if (!haveData || fmtRate == 0 || fmtChannels == 0 || fmtBits == 0) return false;
    sampleRate = (int)fmtRate;
    channels = (int)fmtChannels;
    bits = (int)fmtBits;

    if (fmtTag != 1 && fmtTag != 3) return false; // PCM 或 IEEE float
    const int bytesPer = fmtBits / 8;
    if (bytesPer == 0) return false;
    const size_t frames = data.size() / (bytesPer * fmtChannels);
    mono.resize(frames);

    for (size_t i = 0; i < frames; i++) {
        double acc = 0.0;
        for (int c = 0; c < fmtChannels; c++) {
            const uint8_t* p = &data[(i * fmtChannels + c) * bytesPer];
            double v = 0.0;
            if (fmtTag == 3 && fmtBits == 32) {
                float fv;
                memcpy(&fv, p, 4);
                v = fv;
            } else if (fmtBits == 16) {
                int16_t sv = (int16_t)(p[0] | (p[1] << 8));
                v = sv / 32768.0;
            } else if (fmtBits == 8) {
                v = (p[0] - 128) / 128.0;
            }
            acc += v;
        }
        mono[i] = (float)(acc / fmtChannels);
    }
    return true;
}

// 线性插值重采样到 16k 单声道（whisper 要求）
static void resampleTo16k(const std::vector<float>& src, int srcRate,
                          std::vector<float>& dst) {
    if (srcRate == 16000) {
        dst = src;
        return;
    }
    const double ratio = (double)srcRate / 16000.0;
    const size_t outLen = (size_t)((double)src.size() / ratio);
    dst.resize(outLen);
    for (size_t i = 0; i < outLen; i++) {
        const double pos = i * ratio;
        const size_t i0 = (size_t)pos;
        const size_t i1 = i0 + 1 < src.size() ? i0 + 1 : i0;
        const double frac = pos - (double)i0;
        dst[i] = (float)((1.0 - frac) * src[i0] + frac * src[i1]);
    }
}

// ---------------- 对外接口 ----------------

// 加载 ggml 模型；重复加载先释放
bool whisperBridgeLoad(const std::string& modelPath) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_ctx != nullptr) {
        return true; // 已加载
    }
    whisper_context* ctx = whisper_init_from_file_with_params(modelPath.c_str(), whisper_context_default_params());
    if (ctx == nullptr) return false;
    g_ctx = ctx;
    return true;
}

bool whisperBridgeLoaded() {
    std::lock_guard<std::mutex> lock(g_mutex);
    return g_ctx != nullptr;
}

void whisperBridgeFree() {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_ctx != nullptr) {
        whisper_free(g_ctx);
        g_ctx = nullptr;
    }
}

// 中止回调：ggml 约定返回 true = 中止计算
static bool abortCallback(void*) {
    if (g_cancel.load()) {
        OH_LOG_INFO(LOG_APP, "[识别] abort_callback 触发，中断当前图计算");
        return true;
    }
    return false;
}

void whisperBridgeCancel() {
    OH_LOG_INFO(LOG_APP, "[识别] 收到取消请求（cancel flag 置位）");
    g_cancel.store(true);
}

// 进度查询：返回当前转写进度百分比（0-100），-1 = 空闲/未开始
int whisperBridgeProgress() {
    return g_progress.load();
}

// 编码进度信息：返回值 = 已编码段数 + 1000*总段数（每段约 30s 音频）
int whisperBridgeEncodeInfo() {
    return g_encodeSeg.load() + 1000 * g_encodeTotal.load();
}

// 进度回调：whisper 在解码过程中周期性上报 0-100
static void progressCallback(struct whisper_context*, struct whisper_state*, int progress, void*) {
    g_progress.store(progress);
}

// 编码开始回调：编码阶段进度恒为 0%，用阶段标志区分，避免长时间 0% 被误判卡住
static bool encoderBeginCallback(struct whisper_context*, struct whisper_state*, void*) {
    g_encodeSeg.fetch_add(1);
    g_progress.store(-2); // -2 = 编码阶段
    return true;
}

// 转写：返回分段文本拼接（\n 分隔），失败或被中断返回空串
std::string whisperBridgeTranscribe(const std::string& wavPath, const std::string& language) {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_cancel.store(false);
    g_progress.store(0);
    const auto t0 = std::chrono::steady_clock::now();
    OH_LOG_INFO(LOG_APP, "[识别] transcribe 开始: %{public}s (lang=%{public}s)", wavPath.c_str(), language.c_str());
    if (g_ctx == nullptr) return "";

    std::vector<float> mono;
    int rate = 0, channels = 0, bits = 0;
    if (!readWavPcm(wavPath, mono, rate, channels, bits)) return "";

    std::vector<float> pcm16k;
    resampleTo16k(mono, rate, pcm16k);
    if (pcm16k.empty()) return "";

    // 估算编码总段数：whisper 按 30s 窗口分段编码
    g_encodeSeg.store(0);
    g_encodeTotal.store((int)((pcm16k.size() / 16000 + 29) / 30));

    whisper_full_params params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    params.print_progress = false;
    params.print_special = false;
    params.print_realtime = false;
    params.print_timestamps = false;
    params.translate = false;
    params.no_context = true;
    params.single_segment = false;
    params.language = language.empty() ? "zh" : language.c_str();
    params.n_threads = 4;
    // 音乐等无语音音频置信度低会触发最多 5 次升温重试，导致整条极慢；游戏音频一遍解码即可
    params.temperature_inc = 0.0f;
    params.abort_callback = abortCallback;
    params.abort_callback_user_data = nullptr;
    params.progress_callback = progressCallback;
    params.progress_callback_user_data = nullptr;
    params.encoder_begin_callback = encoderBeginCallback;
    params.encoder_begin_callback_user_data = nullptr;

    if (whisper_full(g_ctx, params, pcm16k.data(), (int)pcm16k.size()) != 0) {
        g_progress.store(-1);
        const long ms = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - t0).count();
        OH_LOG_INFO(LOG_APP, "[识别] transcribe 结束(失败/被中断): %{public}ld ms, g_cancel=%{public}d", ms, g_cancel.load());
        return "";
    }

    std::string text;
    const int n = whisper_full_n_segments(g_ctx);
    for (int i = 0; i < n; i++) {
        const char* seg = whisper_full_get_segment_text(g_ctx, i);
        if (seg != nullptr) text += seg;
    }
    g_progress.store(-1);
    {
        const long ms = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - t0).count();
        OH_LOG_INFO(LOG_APP, "[识别] transcribe 完成: %{public}ld ms, 文本 %{public}zu 字符", ms, text.size());
    }
    return text;
}
