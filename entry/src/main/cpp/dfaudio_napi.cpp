// DFAudio 原生模块：
//  1) zip central directory 流式枚举（不整体解压 16GB 素材）
//  2) zip 条目按需解压到沙箱临时文件（store / deflate）
//  3) whisper.cpp 接口桩（third_party/whisper.cpp 就位后启用）
#include <napi/native_api.h>
#include <hilog/log.h>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>
#include <cstdint>

#define LOG_TAG "DFAudio"

// ---------------- zip 解析辅助 ----------------

static uint16_t rd16(const uint8_t* p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t rd32(const uint8_t* p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static uint64_t rd64(const uint8_t* p) {
    uint64_t v = 0;
    for (int i = 7; i >= 0; i--) v = (v << 8) | p[i];
    return v;
}

struct ZipEntryInfo {
    std::string name;
    uint64_t size;    // uncompressed
    uint64_t offset;  // local header 偏移
    uint16_t method;  // 0=store 8=deflate
};

// 从文件尾部搜 EOCD，解析 central directory（含 zip64 兜底）
static bool listZip(const std::string& path, std::vector<ZipEntryInfo>& out) {
    FILE* f = fopen(path.c_str(), "rb");
    if (!f) return false;

    fseek(f, 0, SEEK_END);
    long fileSize = ftell(f);
    if (fileSize < 22) { fclose(f); return false; }

    const long tailMax = fileSize < 65557 ? fileSize : 65557;
    fseek(f, fileSize - tailMax, SEEK_SET);
    std::vector<uint8_t> tail((size_t)tailMax);
    if (fread(tail.data(), 1, (size_t)tailMax, f) != (size_t)tailMax) { fclose(f); return false; }

    long eocd = -1;
    for (long i = tailMax - 22; i >= 0; i--) {
        if (rd32(&tail[i]) == 0x06054b50) { eocd = i; break; }
    }
    if (eocd < 0) { fclose(f); return false; }

    uint64_t cdSize = rd32(&tail[eocd + 12]);
    uint64_t cdOffset = rd32(&tail[eocd + 16]);
    uint64_t cdCount = rd16(&tail[eocd + 10]);

    // zip64：EOCD 定位器指向 zip64 EOCD
    if (cdOffset == 0xFFFFFFFFu || cdCount == 0xFFFF) {
        long loc = eocd - 20;
        if (loc >= 0 && rd32(&tail[loc]) == 0x07064b50) {
            uint64_t z64Rel = rd64(&tail[loc + 8]); // 相对偏移
            fseek(f, (long)z64Rel, SEEK_SET);
            uint8_t z64[56];
            if (fread(z64, 1, 56, f) == 56 && rd32(z64) == 0x06064b50) {
                cdCount = rd64(z64 + 32);
                cdSize = rd64(z64 + 40);
                cdOffset = rd64(z64 + 48);
            }
        }
    }

    if (fseek(f, (long)cdOffset, SEEK_SET) != 0) { fclose(f); return false; }
    std::vector<uint8_t> cd((size_t)cdSize);
    if (cdSize > 0 && fread(cd.data(), 1, (size_t)cdSize, f) != (size_t)cdSize) { fclose(f); return false; }

    size_t pos = 0;
    for (uint64_t i = 0; i < cdCount && pos + 46 <= cd.size(); i++) {
        if (rd32(&cd[pos]) != 0x02014b50) break;
        uint16_t nameLen = rd16(&cd[pos + 28]);
        uint16_t extraLen = rd16(&cd[pos + 30]);
        uint16_t commentLen = rd16(&cd[pos + 32]);
        ZipEntryInfo e;
        e.method = rd16(&cd[pos + 10]);
        e.size = rd32(&cd[pos + 24]);
        e.offset = rd32(&cd[pos + 42]);
        e.name.assign((const char*)&cd[pos + 46], nameLen);
        // zip64 extra（id=0x0001）
        if (e.size == 0xFFFFFFFFu || e.offset == 0xFFFFFFFFu) {
            size_t xp = pos + 46 + nameLen;
            size_t xEnd = xp + extraLen;
            while (xp + 4 <= xEnd && xp + 4 <= cd.size()) {
                uint16_t id = rd16(&cd[xp]);
                uint16_t sz = rd16(&cd[xp + 2]);
                if (id == 0x0001) {
                    size_t fp = xp + 4;
                    if (e.offset == 0xFFFFFFFFu && fp + 8 <= xEnd) { e.offset = rd64(&cd[fp]); fp += 8; }
                    if (e.size == 0xFFFFFFFFu && fp + 8 <= xEnd) { e.size = rd64(&cd[fp]); }
                    break;
                }
                xp += 4 + sz;
            }
        }
        out.push_back(e);
        pos += 46 + nameLen + extraLen + commentLen;
    }
    fclose(f);
    return true;
}

// 把一个条目解压/拷贝到沙箱临时文件（播放与识别前调用）
static bool extractEntry(const std::string& zipPath, const ZipEntryInfo& e, const std::string& dest) {
    FILE* src = fopen(zipPath.c_str(), "rb");
    if (!src) return false;
    FILE* dst = fopen(dest.c_str(), "wb");
    if (!dst) { fclose(src); return false; }

    fseek(src, (long)e.offset, SEEK_SET);
    uint8_t lh[30];
    if (fread(lh, 1, 30, src) != 30 || rd32(lh) != 0x04034b50) { fclose(src); fclose(dst); return false; }
    uint16_t nameLen = rd16(&lh[26]);
    uint16_t extraLen = rd16(&lh[28]);
    fseek(src, nameLen + extraLen, SEEK_CUR);

    bool ok = true;
    if (e.method == 0) {
        // store：直接拷贝
        std::vector<uint8_t> buf(1 << 16);
        uint64_t left = e.size;
        while (left > 0) {
            size_t chunk = left < buf.size() ? (size_t)left : buf.size();
            if (fread(buf.data(), 1, chunk, src) != chunk || fwrite(buf.data(), 1, chunk, dst) != chunk) {
                ok = false;
                break;
            }
            left -= chunk;
        }
    } else {
        // deflate：走 zlib（链接 z 库）
        extern bool inflateToFile(FILE* src, FILE* dst, uint64_t compLeft, uint64_t uncompSize);
        ok = inflateToFile(src, dst, 0, e.size);
    }

    fclose(src);
    fclose(dst);
    return ok;
}

// ---------------- NAPI 绑定 ----------------

static napi_value ListZipEntries(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    char path[1024] = {0};
    size_t len = 0;
    napi_get_value_string_utf8(env, args[0], path, sizeof(path), &len);

    std::vector<ZipEntryInfo> entries;
    napi_value result;
    napi_create_array(env, &result);
    if (!listZip(path, entries)) {
        return result; // 空数组表示失败
    }
    for (size_t i = 0; i < entries.size(); i++) {
        napi_value obj, name, size, offset;
        napi_create_object(env, &obj);
        napi_create_string_utf8(env, entries[i].name.c_str(), NAPI_AUTO_LENGTH, &name);
        napi_create_int64(env, (int64_t)entries[i].size, &size);
        napi_create_int64(env, (int64_t)entries[i].offset, &offset);
        napi_set_named_property(env, obj, "name", name);
        napi_set_named_property(env, obj, "size", size);
        napi_set_named_property(env, obj, "offset", offset);
        napi_set_element(env, result, (uint32_t)i, obj);
    }
    return result;
}

static napi_value ExtractEntry(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    char zipPath[1024] = {0}, dest[1024] = {0};
    napi_get_value_string_utf8(env, args[0], zipPath, sizeof(zipPath), nullptr);
    napi_get_value_string_utf8(env, args[2], dest, sizeof(dest), nullptr);

    int64_t offset = 0;
    napi_get_value_int64(env, args[1], &offset);

    std::vector<ZipEntryInfo> entries;
    if (!listZip(zipPath, entries)) {
        napi_value res;
        napi_get_boolean(env, false, &res);
        return res;
    }
    for (auto& e : entries) {
        if (e.offset == (uint64_t)offset) {
            bool ok = extractEntry(zipPath, e, dest);
            napi_value res;
            napi_get_boolean(env, ok, &res);
            return res;
        }
    }
    napi_value res;
    napi_get_boolean(env, false, &res);
    return res;
}

// whisper 桥接（whisper_bridge.cpp）
#include "whisper_bridge.h"

static napi_value WhisperCancel(napi_env env, napi_callback_info info) {
    whisperBridgeCancel();
    napi_value res;
    napi_get_undefined(env, &res);
    return res;
}

static napi_value WhisperProgress(napi_env env, napi_callback_info info) {
    napi_value res;
    napi_create_int32(env, whisperBridgeProgress(), &res);
    return res;
}

static napi_value WhisperEncodeInfo(napi_env env, napi_callback_info info) {
    napi_value res;
    napi_create_int32(env, whisperBridgeEncodeInfo(), &res);
    return res;
}

static napi_value WhisperLoaded(napi_env env, napi_callback_info info) {
    napi_value res;
    napi_get_boolean(env, whisperBridgeLoaded(), &res);
    return res;
}

// 异步包装：whisper 加载/推理耗时数秒，绝不能阻塞主线程（appfreeze THREAD_BLOCK_6S）
// 通过 napi_create_async_work 把实际工作调度到 libuv 工作线程，完成后在主线程 resolve Promise
struct WhisperWork {
    napi_deferred deferred;
    napi_async_work work;
    std::string modelPath;
    std::string wavPath;
    std::string language;
    std::string text;
    bool ok = false;
};

static void LoadExecute(napi_env env, void* data) {
    auto* w = static_cast<WhisperWork*>(data);
    w->ok = whisperBridgeLoad(w->modelPath);
}

static void LoadComplete(napi_env env, napi_status status, void* data) {
    auto* w = static_cast<WhisperWork*>(data);
    napi_value res;
    napi_get_boolean(env, w->ok, &res);
    napi_resolve_deferred(env, w->deferred, res);
    napi_delete_async_work(env, w->work);
    delete w;
}

static napi_value WhisperLoad(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* w = new WhisperWork();
    if (argc >= 1) {
        size_t len = 0;
        napi_get_value_string_utf8(env, args[0], nullptr, 0, &len);
        w->modelPath.resize(len);
        napi_get_value_string_utf8(env, args[0], w->modelPath.data(), len + 1, &len);
    }

    napi_value promise;
    napi_create_promise(env, &w->deferred, &promise);
    napi_value name;
    napi_create_string_utf8(env, "whisperLoad", NAPI_AUTO_LENGTH, &name);
    napi_value failRes;
    napi_get_boolean(env, false, &failRes);
    if (napi_create_async_work(env, nullptr, name, LoadExecute, LoadComplete, w, &w->work) != napi_ok ||
        napi_queue_async_work(env, w->work) != napi_ok) {
        OH_LOG_INFO(LOG_APP, "[识别] async work 创建/入队失败 (load)");
        napi_resolve_deferred(env, w->deferred, failRes);
        napi_delete_async_work(env, w->work);
        delete w;
        return failRes;
    }
    return promise;
}

static void TranscribeExecute(napi_env env, void* data) {
    auto* w = static_cast<WhisperWork*>(data);
    w->text = whisperBridgeTranscribe(w->wavPath, w->language);
    w->ok = true;
}

static void TranscribeComplete(napi_env env, napi_status status, void* data) {
    auto* w = static_cast<WhisperWork*>(data);
    napi_value res;
    napi_create_string_utf8(env, w->text.c_str(), NAPI_AUTO_LENGTH, &res);
    napi_resolve_deferred(env, w->deferred, res);
    napi_delete_async_work(env, w->work);
    delete w;
}

static napi_value WhisperTranscribe(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);

    auto* w = new WhisperWork();
    if (argc >= 1) {
        size_t len = 0;
        napi_get_value_string_utf8(env, args[0], nullptr, 0, &len);
        w->wavPath.resize(len);
        napi_get_value_string_utf8(env, args[0], w->wavPath.data(), len + 1, &len);
    }
    if (argc >= 2) {
        size_t len = 0;
        napi_get_value_string_utf8(env, args[1], nullptr, 0, &len);
        w->language.resize(len);
        napi_get_value_string_utf8(env, args[1], w->language.data(), len + 1, &len);
    }

    napi_value promise;
    napi_create_promise(env, &w->deferred, &promise);
    napi_value name;
    napi_create_string_utf8(env, "whisperTranscribe", NAPI_AUTO_LENGTH, &name);
    napi_value emptyRes;
    napi_create_string_utf8(env, "", NAPI_AUTO_LENGTH, &emptyRes);
    if (napi_create_async_work(env, nullptr, name, TranscribeExecute, TranscribeComplete, w, &w->work) != napi_ok ||
        napi_queue_async_work(env, w->work) != napi_ok) {
        OH_LOG_INFO(LOG_APP, "[识别] async work 创建/入队失败 (transcribe)");
        napi_resolve_deferred(env, w->deferred, emptyRes);
        napi_delete_async_work(env, w->work);
        delete w;
        return emptyRes;
    }
    return promise;
}

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"listZipEntries", nullptr, ListZipEntries, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"extractEntry", nullptr, ExtractEntry, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"whisperLoad", nullptr, WhisperLoad, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"whisperLoaded", nullptr, WhisperLoaded, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"whisperCancel", nullptr, WhisperCancel, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"whisperProgress", nullptr, WhisperProgress, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"whisperEncodeInfo", nullptr, WhisperEncodeInfo, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"whisperTranscribe", nullptr, WhisperTranscribe, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module dfaudioModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "dfaudio",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterDfaudioModule(void) {
    napi_module_register(&dfaudioModule);
}
