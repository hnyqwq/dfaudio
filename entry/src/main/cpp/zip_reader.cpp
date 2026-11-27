// zip deflate 条目解压：raw deflate 流 -> 目标文件（zlib inflate）
#include <cstdio>
#include <cstdint>
#include <cstddef>
#include <vector>
#include <zlib.h>

// compLeft 传 0 表示按 inflate 返回 Z_STREAM_END 结束（central directory 没给压缩后大小时的兜底）
bool inflateToFile(FILE* src, FILE* dst, uint64_t compLeft, uint64_t uncompSize) {
    const size_t BUF = 1 << 16;
    std::vector<uint8_t> in(BUF), out(BUF);

    z_stream zs{};
    if (inflateInit2(&zs, -15) != Z_OK) return false; // raw deflate（无 zlib 头）

    uint64_t written = 0;
    bool ok = true;
    int ret = Z_OK;

    do {
        if (zs.avail_in == 0) {
            size_t want = BUF;
            if (compLeft > 0) {
                if (compLeft < want) want = (size_t)compLeft;
                if (want == 0) break;
            }
            size_t got = fread(in.data(), 1, want, src);
            if (got == 0) break;
            if (compLeft > 0) compLeft -= got;
            zs.next_in = in.data();
            zs.avail_in = (uInt)got;
        }
        zs.next_out = out.data();
        zs.avail_out = (uInt)out.size();
        ret = inflate(&zs, Z_NO_FLUSH);
        if (ret != Z_OK && ret != Z_STREAM_END && ret != Z_BUF_ERROR) { ok = false; break; }
        size_t produced = out.size() - zs.avail_out;
        if (produced > 0) {
            if (fwrite(out.data(), 1, produced, dst) != produced) { ok = false; break; }
            written += produced;
        }
        if (uncompSize > 0 && written >= uncompSize) break;
    } while (ret != Z_STREAM_END);

    inflateEnd(&zs);
    return ok;
}
