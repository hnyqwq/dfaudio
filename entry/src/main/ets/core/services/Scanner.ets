import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { AudioItem, AudioCategory, TranscribeStatus } from '../model/AudioItem';
import { getPreset } from '../indexing/ClassifierPreset';
import { probeWav } from '../indexing/WavProbe';
import { IndexDb } from '../data/IndexDb';

function logStr(res: Resource, ...args: string[]): string {
  const ctx = AppStorage.get<common.UIAbilityContext>('context');
  return ctx?.resourceManager.getStringSync(res, ...args) ?? '';
}

export class ScanStats {
  totalFiles: number = 0;
  newOrUpdated: number = 0;
  skipped: number = 0;
  failed: number = 0;
  byCategory: Map<number, number> = new Map();
}

export class ScanProgress {
  scanned: number = 0;
  changed: number = 0;
  currentFile: string = '';
}

/** zip 条目描述（由 native 层或解压后的沙箱文件提供） */
export class ZipEntry {
  zipPath: string = '';    // zip 文件沙箱路径
  entryPath: string = '';  // zip 内相对路径，如 WwiseAudio/Media/xxx.wav
  size: number = 0;        // 解压后大小（= PC 版文件大小，配对键的一部分）
}

/** 扫描根（沙箱目录或 zip 包） */
export class ScanRoot {
  rootName: string = '';   // Media / Localized / zip 文件名
  dirPath: string = '';    // 沙箱目录（目录模式）
  zipPath: string = '';    // zip 沙箱路径（zip 模式）
}

/**
 * 全量扫描：把 Media / Localized 两个根目录（或用户给的 zip 压缩包）下所有 wav 分类入库。
 * 配对规则与 PC 版一致：
 *   - 同一音频在 Events 与 Media 各存一份，按 (FileName, Size) 命中双份，识别结果互相同步；
 *   - zip 内条目的虚拟路径直接当作 RelPath/Root，分类与配对逻辑零改动。
 */
export class Scanner {
  private db: IndexDb;
  private presetId: string;

  constructor(db: IndexDb, presetId: string = 'df') {
    this.db = db;
    this.presetId = presetId;
  }

  /** 扫描全部根（目录 + zip 混合），增量：Path+Size+Mtime 未变且已有标签则跳过 */
  async scan(roots: ScanRoot[],
             progress: ((p: ScanProgress) => void) | null,
             log: (msg: string) => void): Promise<ScanStats> {
    const stats = new ScanStats();
    const now = Math.floor(Date.now() / 1000);
    const known = await this.db.loadFileStates();
    log(logStr($r('app.string.log_scan_incremental'), String(known.size)));

    // zip 内条目配对：key = fileName|size -> entry[]（同音频多份共享一次探查/推理）
    const zipBatches: AudioItem[] = [];

    for (const root of roots) {
      if (root.zipPath.length > 0) {
        // zip 模式：条目由调用方通过 listZipEntries(native) 枚举后传入 listZipEntries
        log(logStr($r('app.string.log_scan_zip_start'), root.rootName, root.zipPath));
        continue; // 由 scanZip 驱动
      }
      if (root.dirPath.length === 0) continue;
      log(logStr($r('app.string.log_scan_dir_start'), root.rootName, root.dirPath));
      await this.scanDir(root.rootName, root.dirPath, known, stats, progress, log, now);
    }

    if (zipBatches.length > 0) {
      await this.db.upsertBatch(zipBatches, now);
      zipBatches.length = 0;
    }

    await this.db.setKv('LastScanUtc', new Date().toISOString());
    log(logStr($r('app.string.log_scan_done'), String(stats.totalFiles), String(stats.newOrUpdated), String(stats.skipped), String(stats.failed)));
    if (progress !== null) {
      const p = new ScanProgress();
      p.currentFile = '';
      progress(p);
    }
    return stats;
  }

  /** 扫描 zip 压缩包：entries 来自 native 枚举（zip central directory） */
  async scanZip(zip: ScanRoot, entries: ZipEntry[],
                progress: ((p: ScanProgress) => void) | null,
                log: (msg: string) => void): Promise<ScanStats> {
    const stats = new ScanStats();
    const now = Math.floor(Date.now() / 1000);
    const known = await this.db.loadFileStates();
    // 跨卷去重：其它分卷里已入库的同音频（FileName|Size 相同）不再重复入库
    const nameSizeSet = await this.db.loadNameSizeSet();
    log(logStr($r('app.string.log_scan_zip_entries'), zip.rootName, zip.zipPath, String(entries.length)));

    // 配对：zip 内同名同大小条目（Events/Media 双份）归为一组
    const groups = new Map<string, ZipEntry[]>();
    for (const e of entries) {
      if (!e.entryPath.toLowerCase().endsWith('.wav')) continue;
      const fileName = e.entryPath.split('/').pop() ?? '';
      const key = `${fileName}|${e.size}`;
      const g = groups.get(key);
      if (g) g.push(e); else groups.set(key, [e]);
    }

    let batch: AudioItem[] = [];
    let scanned = 0;
    for (const groupEntries of groups.values()) {
      // 跨卷去重：同音频已在其它分卷入库则整组跳过
      const groupKey = `${groupEntries[0].entryPath.split('/').pop() ?? ''}|${groupEntries[0].size}`;
      if (nameSizeSet.has(groupKey)) {
        stats.totalFiles += groupEntries.length;
        stats.skipped += groupEntries.length;
        scanned += groupEntries.length;
        continue;
      }
      // 同组条目共享分类结果（第一个算出的标签直接复用）
      let head: AudioItem | null = null;
      for (const e of groupEntries) {
        stats.totalFiles++;
        scanned++;
        const fileName = e.entryPath.split('/').pop() ?? '';
        // 虚拟路径：zip://<zip名>/<entryPath>，Root 取 entryPath 第二段（Media / Localized）
        const virtualPath = `zip://${zip.rootName}/${e.entryPath}`;
        const prev = known.get(virtualPath);
        if (prev && prev[0] === e.size && prev[2] > 0) {
          stats.skipped++;
          continue;
        }
        const item = new AudioItem();
        item.path = virtualPath;
        item.root = zip.rootName;
        item.relPath = e.entryPath;
        item.fileName = fileName;
        item.size = e.size;
        item.mtime = 0;
        getPreset(this.presetId).apply(item);
        if (head === null) {
          // 探时长等重操作同组只做一次
          if (item.category === AudioCategory.Voice || item.category === AudioCategory.Music) {
            const info = await this.probeZipEntry(zip.zipPath, e);
            item.durationSec = info.durationSec;
            item.sampleRate = info.sampleRate;
            item.channels = info.channels;
          }
          head = item;
        } else {
          // 双份共享头信息
          item.durationSec = head.durationSec;
          item.sampleRate = head.sampleRate;
          item.channels = head.channels;
        }
        batch.push(item);
        stats.newOrUpdated++;
        stats.byCategory.set(item.category, (stats.byCategory.get(item.category) ?? 0) + 1);
      }

      if (batch.length >= 4000) {
        await this.db.upsertBatch(batch, now);
        batch = [];
      }
      if (scanned % 200 === 0 && progress !== null) {
        const p = new ScanProgress();
        p.scanned = scanned;
        p.currentFile = groupEntries[0]?.entryPath ?? '';
        progress(p);
      }
    }

    if (batch.length > 0) await this.db.upsertBatch(batch, now);
    log(logStr($r('app.string.log_scan_zip_done'), String(stats.totalFiles), String(stats.newOrUpdated), String(stats.skipped)));
    return stats;
  }

  private async scanDir(rootName: string, rootPath: string,
                        known: Map<string, number[]>, stats: ScanStats,
                        progress: ((p: ScanProgress) => void) | null,
                        log: (msg: string) => void,
                        now: number): Promise<void> {
    const batch: AudioItem[] = [];
    const walk = async (dir: string): Promise<void> => {
      let entries: string[] = [];
      try {
        entries = await fs.listFile(dir);
      } catch (e) {
        log(logStr($r('app.string.log_scan_dir_unreadable'), dir));
        return;
      }
      for (const name of entries) {
        const full = `${dir}/${name}`;
        let isDir = false;
        try {
          isDir = fs.statSync(full).isDirectory();
        } catch (e) {
          stats.failed++;
          continue;
        }
        if (isDir) {
          await walk(full);
          continue;
        }
        if (!name.toLowerCase().endsWith('.wav')) continue;
        stats.totalFiles++;

        const item = new AudioItem();
        item.path = full;
        item.root = rootName;
        item.relPath = full.substring(rootPath.length + 1);
        item.fileName = name;
        try {
          const st = fs.statSync(full);
          item.size = st.size;
          item.mtime = Math.floor(st.mtime / 1000);
        } catch (e) {
          stats.failed++;
          continue;
        }

        const prev = known.get(full);
        if (prev && prev[0] === item.size && prev[1] === item.mtime && prev[2] > 0) {
          stats.skipped++;
          continue;
        }

        getPreset(this.presetId).apply(item);
        if (item.category === AudioCategory.Voice || item.category === AudioCategory.Music) {
          const info = probeWav(full);
          item.durationSec = info.durationSec;
          item.sampleRate = info.sampleRate;
          item.channels = info.channels;
        }
        batch.push(item);
        stats.newOrUpdated++;
        stats.byCategory.set(item.category, (stats.byCategory.get(item.category) ?? 0) + 1);

        if (batch.length >= 4000) {
          await this.db.upsertBatch(batch, now);
          batch.length = 0;
        }
        if (stats.totalFiles % 200 === 0 && progress !== null) {
          const p = new ScanProgress();
          p.scanned = stats.totalFiles;
          p.currentFile = full;
          progress(p);
        }
      }
    };
    await walk(rootPath);
    if (batch.length > 0) await this.db.upsertBatch(batch, now);
  }

  /** zip 条目时长探测：native 解出头后写临时文件再 probe（后续由 NDK 直接读头优化） */
  private async probeZipEntry(zipPath: string, e: ZipEntry): Promise<WavInfo2> {
    // Phase 6 的 native 模块接手；此桩返回空（不阻塞扫描与配对）
    return new WavInfo2();
  }
}

/** 内部探测结果桩（native 接手前 durationSec=0） */
class WavInfo2 {
  durationSec: number = 0;
  sampleRate: number = 0;
  channels: number = 0;
}
