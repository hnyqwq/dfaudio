import { fileIo as fs } from '@kit.CoreFileKit';
import { WavInfo } from '../model/AudioItem';

/**
 * 只读 WAV（RIFF/WAVE）头部，拿时长/采样率/声道数。
 * 与 PC 版 WavProbe.Probe 对齐：不读数据体，只扫 fmt 块。
 */
export function probeWav(filePath: string): WavInfo {
  const info = new WavInfo();
  let file: fs.File | null = null;
  try {
    file = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
    const stat = fs.statSync(file.fd);
    const headerLen = Math.min(stat.size, 4096);
    if (headerLen < 44) return info;

    const buf = new ArrayBuffer(headerLen);
    const read = fs.readSync(file.fd, buf, { offset: 0 });
    const view = new DataView(buf);

    // RIFF 头
    if (read < 44) return info;
    const riff = String.fromCharCode(
      view.getUint8(0), view.getUint8(1), view.getUint8(2), view.getUint8(3));
    const wave = String.fromCharCode(
      view.getUint8(8), view.getUint8(9), view.getUint8(10), view.getUint8(11));
    if (riff !== 'RIFF' || wave !== 'WAVE') return info;

    // 遍历块找 fmt 与 data
    let pos = 12;
    let byteRate = 0;
    let bits = 0;
    let dataLen = 0;
    while (pos + 8 <= read) {
      const id = String.fromCharCode(
        view.getUint8(pos), view.getUint8(pos + 1), view.getUint8(pos + 2), view.getUint8(pos + 3));
      const len = view.getUint32(pos + 4, true);
      if (id === 'fmt ') {
        if (pos + 16 > read) break;
        info.channels = view.getUint16(pos + 10, true);
        info.sampleRate = view.getUint32(pos + 12, true);
        byteRate = view.getUint32(pos + 16, true);
        bits = view.getUint16(pos + 22, true);
      } else if (id === 'data') {
        dataLen = len;
        break;
      }
      pos += 8 + len + (len % 2); // 块按 2 字节对齐
    }

    if (info.sampleRate > 0 && info.channels > 0) {
      if (byteRate > 0 && dataLen > 0) {
        info.durationSec = dataLen / byteRate;
      } else if (byteRate === 0 && bits > 0 && dataLen > 0) {
        info.durationSec = dataLen / (info.sampleRate * info.channels * (bits / 8));
      }
      info.ok = true;
    }
    return info;
  } catch (e) {
    return info;
  } finally {
    if (file !== null) {
      try { fs.closeSync(file.fd); } catch (e) { /* ignore */ }
    }
  }
}
