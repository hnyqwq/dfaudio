import { fileIo as fs } from '@kit.CoreFileKit';
import { picker } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { ZipEntry, Scanner, ScanProgress, ScanStats, ScanRoot } from '../core/services/Scanner';
import { AppState, logStr } from './AppState';
import { RemoteCatalog, RemoteItem } from './RemoteCatalog';

// 原生模块：zip 枚举与按需解压
import dfaudio, { ZipEntryNative } from 'libdfaudio.so';

export class ZipImporter {
  /** 弹出文件选择器选 zip -> 拷入沙箱 -> 枚举条目 -> 扫描入库（虚拟路径配对），任意 zip 均可 */
  static async pickAndImport(context: common.UIAbilityContext): Promise<ScanStats | null> {
    const docPicker = new picker.DocumentViewPicker();
    const opts = new picker.DocumentSelectOptions();
    opts.fileSuffixFilters = ['.zip'];
    opts.maxSelectNumber = 10;
    const uris: string[] = await docPicker.select(opts);
    if (uris.length === 0) return null;

    const presetId = AppStorage.get<string>('presetId') ?? 'df';
    const scanner = new Scanner(AppState.db, presetId);
    let stats: ScanStats | null = null;
    for (const uri of uris) {
      const statsOne = await ZipImporter.importOne(context, uri, scanner);
      if (statsOne !== null) {
        stats = statsOne;
      }
    }
    return stats;
  }

  static async importOne(context: common.UIAbilityContext, uri: string,
                         scanner: Scanner): Promise<ScanStats | null> {
    const zipDir = `${context.filesDir}/zips`;
    try {
      if (!fs.accessSync(zipDir)) {
        fs.mkdirSync(zipDir);
      }
    } catch (e) {
      // 目录已存在
    }
    const name = ZipImporter.baseName(uri);
    const zipPath = `${zipDir}/${name}`;

    // 拷入沙箱：选择器 URI 不是沙箱路径，必须先 open 拿 fd，再按 fd 拷贝
    let src: fs.File | null = null;
    try {
      src = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      fs.copyFileSync(src.fd, zipPath);
    } catch (e) {
      AppState.log(logStr($r('app.string.log_zip_copy_fail'), name, String(e)));
      return null;
    } finally {
      if (src !== null) {
        try {
          fs.closeSync(src);
        } catch (e) {
          // 关闭失败不影响导入
        }
      }
    }

    return ZipImporter.scanZipPath(context, zipPath, scanner);
  }

  /**
   * 顺序下载全部分卷并逐卷扫描入库。
   * parts 来自 RemoteCatalog.checkZipParts()；跨卷去重由 Scanner 内部按 (FileName,Size) 处理。
   */
  static async importParts(context: common.UIAbilityContext, parts: RemoteItem[],
                           presetId: string,
                           onProgress: (partIndex: number, total: number, phase: string) => void,
                           onDownloadProgress: (received: number, total: number) => void): Promise<ScanStats | null> {
    let last: ScanStats | null = null;
    let index = 0;
    const scanner = new Scanner(AppState.db, presetId);
    for (const part of parts) {
      index++;
      onProgress(index, parts.length, `下载 ${part.name}`);
      let zipPath = '';
      try {
        zipPath = await RemoteCatalog.download(context, part.url, `${context.filesDir}/zips`,
          part.name, onDownloadProgress);
      } catch (e) {
        AppState.log(logStr($r('app.string.log_part_download_fail'), part.name));
        continue;
      }
      onProgress(index, parts.length, `扫描 ${part.name}`);
      const stats = await ZipImporter.scanZipPath(context, zipPath, scanner);
      if (stats !== null) last = stats;
    }
    return last;
  }

  /** 枚举一个沙箱 zip 并扫描入库（native 读 central directory，不整体解压） */
  static async scanZipPath(context: common.UIAbilityContext, zipPath: string,
                           scanner: Scanner): Promise<ScanStats | null> {
    const name = ZipImporter.baseName(zipPath);

    let natives: ZipEntryNative[] = [];
    try {
      natives = dfaudio.listZipEntries(zipPath) as ZipEntryNative[];
    } catch (e) {
      AppState.log(logStr($r('app.string.log_zip_enum_fail'), name));
      return null;
    }
    if (natives.length === 0) {
      AppState.log(logStr($r('app.string.log_zip_no_entries'), name));
      return null;
    }

    // 只留 wav，映射为扫描条目；Root = zip 文件名（配对键与 PC 版一致）
    const entries: ZipEntry[] = [];
    for (const n of natives) {
      if (n.name.endsWith('.wav') || n.name.endsWith('.WAV')) {
        const e = new ZipEntry();
        e.zipPath = zipPath;
        e.entryPath = n.name;
        e.size = n.size;
        entries.push(e);
      }
    }
    AppState.log(logStr($r('app.string.log_zip_entries'), name, String(natives.length), String(entries.length)));

    const root = new ScanRoot();
    root.rootName = name;
    root.dirPath = '';
    root.zipPath = zipPath;
    const noopProgress = (p: ScanProgress): void => {};
    const stats = await scanner.scanZip(root, entries, noopProgress, (msg: string) => AppState.log(msg));
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx !== undefined) {
      AppState.lastStats = ctx.resourceManager.getStringSync($r('app.string.zip_stats_fmt'), name,
        String(stats.totalFiles), String(stats.newOrUpdated), String(stats.skipped));
    } else {
      AppState.lastStats = `zip ${name}：共 ${stats.totalFiles} · 新/更 ${stats.newOrUpdated} · 跳过 ${stats.skipped}`;
    }
    return stats;
  }

  private static baseName(pathOrUri: string): string {
    const clean = pathOrUri.split('?')[0];
    const parts = clean.split('/');
    return parts[parts.length - 1] || 'audio.zip';
  }
}
