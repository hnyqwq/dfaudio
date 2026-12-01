import { http } from '@kit.NetworkKit';
import { request } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';

/** 默认服务器根地址：模型与示例压缩包都从这里检测/下载 */
export const DEFAULT_SERVER_BASE = 'https://app.hnyqwq.cn/DFAudioStudio';

/** 当前服务器根地址：可在设置面板自定义（持久化到 AppStorage 'serverBase'） */
export function serverBase(): string {
  const v = AppStorage.get<string>('serverBase');
  if (v !== undefined && v.length > 0) {
    return v;
  }
  return DEFAULT_SERVER_BASE;
}

export class RemoteItem {
  name: string = '';   // 显示名 / 文件名
  url: string = '';    // 完整下载地址
  sizeMb: number = 0;
  descRes: Resource | null = null;   // 模型描述（资源引用）
}

/** 各 Whisper 模型的描述资源（按文件名关键字匹配，与 PC 版优先级一致） */
function modelInfoMap(): Map<string, Resource> {
  const m = new Map<string, Resource>();
  m.set('ggml-tiny', $r('app.string.model_desc_tiny'));
  m.set('ggml-base', $r('app.string.model_desc_base'));
  m.set('ggml-small', $r('app.string.model_desc_small'));
  m.set('ggml-medium', $r('app.string.model_desc_medium'));
  m.set('ggml-large-v3-turbo', $r('app.string.model_desc_turbo'));
  m.set('ggml-large-v3', $r('app.string.model_desc_large'));
  return m;
}

export function describeFor(name: string): Resource {
  const lower = name.toLowerCase();
  let best: Resource | null = null;
  let bestLen = 0;
  modelInfoMap().forEach((res: Resource, key: string) => {
    // 命中最长关键字者优先（large-v3-turbo 先于 large-v3）
    if (lower.includes(key) && key.length > bestLen) {
      best = res;
      bestLen = key.length;
    }
  });
  if (best === null) {
    return $r('app.string.model_desc_fallback');
  }
  return best;
}

/** zip 分卷归属分类：voice / music / other（按文件名前缀推断） */
export function zipCategory(name: string): string {
  const lower = name.toLowerCase();
  if (lower.startsWith('voice')) {
    return 'voice';
  }
  if (lower.startsWith('music')) {
    return 'music';
  }
  return 'other';
}

export class RemoteCatalog {
  /** HTTP 可用性检测：只有 2xx 才算可用（404/超时/无网都返回 null） */
  static async reachable(url: string): Promise<boolean> {
    try {
      const httpReq = http.createHttp();
      const res = await httpReq.request(url, {
        method: http.RequestMethod.GET,
        header: { Range: 'bytes=0-0' },   // 只取 1 字节，避免把大文件拉下来
        connectTimeout: 8000,
        readTimeout: 8000,
      });
      httpReq.destroy();
      const code = res.responseCode;
      return code >= 200 && code < 300;
    } catch (e) {
      return false;
    }
  }

  /**
   * 检测可用模型：
   *  1) 先试 manifest.json：{ "models": [{ "name": "...", "file": "..." }] }
   *  2) 兜底：直接探测 <base>/models/ggml-small.bin（与 Windows 版模型同名）
   */
  static async checkModels(): Promise<RemoteItem[]> {
    // manifest 优先
    const manifest = await RemoteCatalog.tryManifest('models');
    if (manifest !== null) return manifest;

    const defaults = [
      // 与 PC 版 FindModels 优先级一致：medium → small → turbo → base → tiny
      'ggml-medium.bin',        // ~1.5GB 最准
      'ggml-small.bin',         // ~465MB 速度/精度均衡（Windows 版默认）
      'ggml-large-v3-turbo.bin',// ~1.6GB 大模型提速版
      'ggml-large-v3.bin',      // ~3.0GB
      'ggml-base.bin',          // ~142MB
      'ggml-tiny.bin',          // ~75MB 最快
    ];
    const out: RemoteItem[] = [];
    for (const name of defaults) {
      const url = `${serverBase()}/models/${name}`;
      if (await RemoteCatalog.reachable(url)) {
        const it = new RemoteItem();
        it.name = name;
        it.url = url;
        it.descRes = describeFor(name);
        out.push(it);
      }
    }
    return out;
  }

  /** 检测可用示例压缩包（manifest 优先，兜底探测 samples.zip） */
  static async checkZips(): Promise<RemoteItem[]> {
    const manifest = await RemoteCatalog.tryManifest('zips');
    if (manifest !== null) return manifest;

    const out: RemoteItem[] = [];
    const url = `${serverBase()}/zips/samples.zip`;
    if (await RemoteCatalog.reachable(url)) {
      const it = new RemoteItem();
      it.name = 'samples.zip';
      it.url = url;
      out.push(it);
    }
    return out;
  }

  /**
   * 检测分卷压缩包：
   *  1) manifest.json 的 "zipParts": [{ "name": "...", "file": "part001.zip" }]
   *  2) 兜底：顺序探测 zips/part001.zip、part002.zip…，第一个探测失败即停止
   * 返回按序号排序的全部分卷。
   */
  static async checkZipParts(): Promise<RemoteItem[]> {
    const manifest = await RemoteCatalog.tryManifest('zipParts');
    if (manifest !== null && manifest.length > 0) return manifest;

    const out: RemoteItem[] = [];
    for (let i = 1; i <= 99; i++) {
      const pad = i.toString().padStart(3, '0');
      const name = `part${pad}.zip`;
      const url = `${serverBase()}/zips/${name}`;
      if (!(await RemoteCatalog.reachable(url))) break;
      const it = new RemoteItem();
      it.name = name;
      it.url = url;
      out.push(it);
    }
    return out;
  }

  /** 检测服务器上的识别结果文件（transcripts.json），可达返回带大小的 RemoteItem */
  static async checkTranscripts(): Promise<RemoteItem | null> {
    const url = `${serverBase()}/transcripts.json`;
    try {
      const httpReq = http.createHttp();
      const res = await httpReq.request(url, {
        method: http.RequestMethod.GET,
        connectTimeout: 8000,
        readTimeout: 8000,
      });
      httpReq.destroy();
      if (res.responseCode !== 200) return null;
      const it = new RemoteItem();
      it.name = 'transcripts.json';
      it.url = url;
      // 响应头键名大小写不敏感地找 content-length
      const header = (res.header ?? {}) as Record<string, string>;
      for (const k of Object.keys(header)) {
        if (k.toLowerCase() === 'content-length') {
          const b = Number(header[k]);
          if (b > 0) {
            it.sizeMb = Math.round(b / 1024 / 1024 * 10) / 10;
          }
          break;
        }
      }
      // 兜底：响应头缺失时按响应体实际字节数计
      if (it.sizeMb === 0 && typeof res.result === 'string' && res.result.length > 0) {
        const enc = new util.TextEncoder();
        const bytes: Uint8Array = enc.encode(res.result);
        it.sizeMb = Math.round(bytes.length / 1024 / 1024 * 10) / 10;
      }
      return it;
    } catch (e) {
      return null;
    }
  }

  private static async tryManifest(kind: string): Promise<RemoteItem[] | null> {
    try {
      const httpReq = http.createHttp();
      const res = await httpReq.request(`${serverBase()}/manifest.json`, {
        method: http.RequestMethod.GET,
        connectTimeout: 8000,
        readTimeout: 8000,
      });
      httpReq.destroy();
      if (res.responseCode !== 200) return null;
      const obj = JSON.parse(res.result as string) as Record<string, Object>;
      const arr = obj[kind];
      if (!Array.isArray(arr)) return null;
      // manifest 分组名 -> 服务器子目录（zipParts 清单里的文件实际放在 zips/ 下）
      const dir = kind === 'zipParts' ? 'zips' : kind;
      const out: RemoteItem[] = [];
      for (const e of arr as Record<string, Object>[]) {
        const it = new RemoteItem();
        it.name = typeof e['name'] === 'string' ? e['name'] as string : '';
        it.url = typeof e['url'] === 'string' ? e['url'] as string : `${serverBase()}/${dir}/${e['file'] ?? ''}`;
        it.sizeMb = typeof e['sizeMb'] === 'number' ? e['sizeMb'] as number : 0;
        if (kind === 'models') {
          it.descRes = describeFor(it.name);
        }
        if (it.name.length > 0 && it.url.length > 0) out.push(it);
      }
      return out;
    } catch (e) {
      return null; // 服务器不可达/无 manifest -> 走兜底
    }
  }

  /** 小文件（如识别结果 JSON）直接 HTTP 拉取并落盘，不依赖设备下载代理（避免 Capability not support / File exists） */
  static async fetchToFile(url: string, destPath: string): Promise<string> {
    const httpReq = http.createHttp();
    try {
      const res = await httpReq.request(url, {
        method: http.RequestMethod.GET,
        connectTimeout: 8000,
        readTimeout: 60000,
      });
      if (res.responseCode !== 200) {
        throw new Error(`HTTP ${res.responseCode}`);
      }
      const data = typeof res.result === 'string' ? res.result : '';
      if (data.length === 0) {
        throw new Error('empty response');
      }
      const file = fs.openSync(destPath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, data);
      fs.closeSync(file.fd);
      return destPath;
    } finally {
      httpReq.destroy();
    }
  }

  /**
   * 批量下载：一次性把全部任务提交给系统下载代理（background: true，退后台后由系统自行排队下载），
   * 全部落盘或失败后 resolve，返回失败文件名列表。进度回调为全部任务的累计字节。
   */
  static async downloadAll(context: common.UIAbilityContext, items: RemoteItem[], destDir: string,
                           onProgress: ((received: number, total: number) => void) | null): Promise<string[]> {
    try {
      if (!fs.accessSync(destDir)) {
        fs.mkdirSync(destDir);
      }
    } catch (e) {
      // 目录已存在
    }
    const receivedMap = new Map<string, number>();
    const totalMap = new Map<string, number>();
    const report = () => {
      if (onProgress === null) return;
      let received = 0;
      let total = 0;
      totalMap.forEach((t: number, name: string) => {
        total += t;
        received += receivedMap.get(name) ?? 0;
      });
      onProgress(received, total);
    };
    const failed: string[] = [];
    const jobs: Promise<void>[] = [];
    for (const item of items) {
      const dest = `${destDir}/${item.name}`;
      // DownloadConfig 不支持 overwrite，先清掉残留
      try {
        if (fs.accessSync(dest)) {
          fs.unlinkSync(dest);
        }
      } catch (e) {
        // 文件不存在
      }
      let task: request.DownloadTask;
      try {
        task = await request.downloadFile(context, {
          url: item.url,
          filePath: dest,
          background: true,
        });
      } catch (e) {
        // 部分设备/场景不支持后台下载（Capability not support），退回前台会话下载
        try {
          task = await request.downloadFile(context, {
            url: item.url,
            filePath: dest,
            background: false,
          });
        } catch (err) {
          failed.push(item.name);
          continue;
        }
      }
      receivedMap.set(item.name, 0);
      totalMap.set(item.name, 0);
      const name = item.name;
      task.on('progress', (received: number, total: number) => {
        receivedMap.set(name, received);
        totalMap.set(name, total);
        report();
      });
      jobs.push(new Promise<void>((resolve) => {
        task.on('complete', () => resolve());
        task.on('fail', (err: number) => {
          failed.push(name);
          resolve();
        });
      }));
    }
    await Promise.all(jobs);
    report();
    return failed;
  }

  /** 下载到沙箱目标目录，返回落盘路径 */
  static async download(context: common.UIAbilityContext, url: string,
                        destDir: string, name: string,
                        onProgress: ((received: number, total: number) => void) | null): Promise<string> {
    try {
      if (!fs.accessSync(destDir)) {
        fs.mkdirSync(destDir);
      }
    } catch (e) {
      // 目录已存在
    }
    const dest = `${destDir}/${name}`;
    // 本 SDK 的 DownloadConfig 不支持 overwrite，先删掉上次中断的残留文件，否则报 File exists
    try {
      if (fs.accessSync(dest)) {
        fs.unlinkSync(dest);
      }
    } catch (e) {
      // 文件不存在，直接下载
    }

    let task: request.DownloadTask;
    try {
      task = await request.downloadFile(context, {
        url: url,
        filePath: dest,
        background: true,
      });
    } catch (e) {
      // 部分设备/场景不支持后台下载（Capability not support），退回前台会话下载
      task = await request.downloadFile(context, {
        url: url,
        filePath: dest,
        background: false,
      });
    }
    task.on('progress', (received: number, total: number) => {
      if (onProgress !== null) onProgress(received, total);
    });
    await new Promise<void>((resolve, reject) => {
      task.on('complete', () => resolve());
      task.on('fail', (err: number) => reject(new Error(`下载失败: ${err}`)));
    });
    return dest;
  }
}
