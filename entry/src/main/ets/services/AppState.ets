import { preferences } from '@kit.ArkData';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { IndexDb } from '../core/data/IndexDb';
import { Scanner, ScanRoot, ScanProgress, ScanStats } from '../core/services/Scanner';
import { DEFAULT_SERVER_BASE } from './RemoteCatalog';

/** 本地化日志文案：按资源取当前语言字符串（无占位符时不带参数） */
export function logStr(res: Resource, ...args: string[]): string {
  const ctx = AppStorage.get<common.UIAbilityContext>('context');
  return ctx?.resourceManager.getStringSync(res, ...args) ?? '';
}

/** 全局单例：数据库、扫描器与共享状态 */
export class AppState {
  static db: IndexDb = new IndexDb();
  static ready: boolean = false;
  static logs: string[] = [];
  static lastStats: string = '';
  private static prefs: preferences.Preferences | null = null;

  static async init(context: Context): Promise<void> {
    if (AppState.ready) return;
    await AppState.db.init(context);
    // 读取持久化的预设（默认 df）
    try {
      AppState.prefs = await preferences.getPreferences(context, { name: 'settings' });
      AppStorage.setOrCreate<string>('presetId', await AppState.prefs.get('presetId', 'df') as string);
      AppStorage.setOrCreate<string>('serverBase', await AppState.prefs.get('serverBase', DEFAULT_SERVER_BASE) as string);
      AppStorage.setOrCreate<string>('whisperLang', await AppState.prefs.get('whisperLang', 'zh') as string);
      AppStorage.setOrCreate<number>('skipThresholdSec',
        await AppState.prefs.get('skipThresholdSec', 0.35) as number);
      AppStorage.setOrCreate<string>('playerBarMode',
        await AppState.prefs.get('playerBarMode', 'miniBar') as string);
    } catch (e) {
      AppStorage.setOrCreate<string>('presetId', 'df');
      AppStorage.setOrCreate<string>('serverBase', DEFAULT_SERVER_BASE);
      AppStorage.setOrCreate<string>('whisperLang', 'zh');
      AppStorage.setOrCreate<number>('skipThresholdSec', 0.35);
    }
    AppState.ready = true;
    // 广播数据库就绪：页面据此触发下载补扫（页面 aboutToAppear 可能早于建库完成）
    AppStorage.setOrCreate<number>('dbReadyTick', Date.now());
    AppStorage.setOrCreate<string>('logText', '暂无日志');
    AppState.log(logStr($r('app.string.log_db_ready')));
  }

  /** 保存规则预设（AppStorage + 持久化） */
  static async savePreset(presetId: string): Promise<void> {
    AppStorage.setOrCreate<string>('presetId', presetId);
    if (AppState.prefs !== null) {
      await AppState.prefs.put('presetId', presetId);
      await AppState.prefs.flush();
    }
  }

  /** 保存自定义服务器地址（去除首尾空格与末尾斜杠） */
  static async saveServerBase(base: string): Promise<void> {
    let v = base.trim();
    while (v.endsWith('/')) {
      v = v.slice(0, v.length - 1);
    }
    AppStorage.setOrCreate<string>('serverBase', v);
    if (AppState.prefs !== null) {
      await AppState.prefs.put('serverBase', v);
      await AppState.prefs.flush();
    }
  }

  /** 保存识别语言（Whisper 语言代码） */
  static async saveWhisperLang(lang: string): Promise<void> {
    AppStorage.setOrCreate<string>('whisperLang', lang);
    if (AppState.prefs !== null) {
      await AppState.prefs.put('whisperLang', lang);
      await AppState.prefs.flush();
    }
  }

  static async savePlayerBarMode(mode: string): Promise<void> {
    AppStorage.setOrCreate<string>('playerBarMode', mode);
    if (AppState.prefs !== null) {
      await AppState.prefs.put('playerBarMode', mode);
      await AppState.prefs.flush();
    }
  }

  /** 保存短音频跳过阈值（秒） */
  static async saveSkipThreshold(sec: number): Promise<void> {
    AppStorage.setOrCreate<number>('skipThresholdSec', sec);
    if (AppState.prefs !== null) {
      await AppState.prefs.put('skipThresholdSec', sec);
      await AppState.prefs.flush();
    }
  }

  static log(msg: string): void {
    const now = new Date();
    const t = `${now.getHours()}:${now.getMinutes()}:${now.getSeconds()}`;
    AppState.logs.push(`[${t}] ${msg}`);
    if (AppState.logs.length > 200) AppState.logs.shift();
    // 全局同步：首页/识别页通过 @StorageLink 共用同一份日志
    AppStorage.setOrCreate<string>('logText', AppState.logs.join('\n'));
  }

  static makeRoot(rootName: string, dirPath: string): ScanRoot {
    const r = new ScanRoot();
    r.rootName = rootName;
    r.dirPath = dirPath;
    r.zipPath = '';
    return r;
  }

  static async scanSandbox(context: Context): Promise<void> {
    const root = `${context.filesDir}/audio`;
    // 只扫描实际存在的目录：zip 下载流程不产生 audio/Media、audio/Localized，
    // 目录不存在时静默跳过，避免刷"目录不可读"误导
    const candidates: ScanRoot[] = [
      AppState.makeRoot('Media', `${root}/Media`),
      AppState.makeRoot('Localized', `${root}/Localized`),
    ];
    const roots: ScanRoot[] = [];
    for (const r of candidates) {
      try {
        if (fs.accessSync(r.dirPath)) {
          roots.push(r);
        }
      } catch (e) {
        // 目录不存在，跳过
      }
    }
    if (roots.length === 0) {
      AppState.log(logStr($r('app.string.log_scan_sandbox_empty')));
      return;
    }
    const presetId = AppStorage.get<string>('presetId') ?? 'df';
    const scanner = new Scanner(AppState.db, presetId);
    const noopProgress = (p: ScanProgress): void => {};
    const noopLog = (msg: string): void => AppState.log(msg);
    const stats: ScanStats = await scanner.scan(roots, noopProgress, noopLog);
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx !== undefined) {
      AppState.lastStats = ctx.resourceManager.getStringSync($r('app.string.stats_line_fmt'),
        String(stats.totalFiles), String(stats.newOrUpdated), String(stats.skipped), String(stats.failed));
    } else {
      AppState.lastStats = `共 ${stats.totalFiles} · 新/更 ${stats.newOrUpdated} · 跳过 ${stats.skipped} · 失败 ${stats.failed}`;
    }
  }
}
