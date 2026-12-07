import { fileIo as fs } from '@kit.CoreFileKit';
import { picker } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { parseTranscriptFile, TranscriptTransfer, TranscriptFile, TranscriptImportPlan, TranscriptImportOutcome } from '../core/services/TranscriptTransfer';
import { AppState, logStr } from './AppState';

/** 手动导入识别结果 JSON：选择器 -> 解析 -> 预演 -> 确认 -> 写库 */
export class TranscriptImporter {
  /** 选择并解析 JSON，返回预演结果（失败在日志里说明原因） */
  static async pickAndPlan(context: common.UIAbilityContext): Promise<[TranscriptFile, TranscriptImportPlan] | null> {
    const docPicker = new picker.DocumentViewPicker();
    const opts = new picker.DocumentSelectOptions();
    opts.fileSuffixFilters = ['.json'];
    opts.maxSelectNumber = 1;
    const uris: string[] = await docPicker.select(opts);
    if (uris.length === 0) return null;

    // 拷入缓存再读（选择器 URI 只读）
    const tmp = `${context.cacheDir}/import-transcripts.json`;
    try {
      fs.copyFileSync(uris[0], tmp);
    } catch (e) {
      AppState.log(logStr($r('app.string.log_import_copy_fail'), String(e)));
      return null;
    }

    let jsonText = '';
    try {
      jsonText = fs.readTextSync(tmp);
    } catch (e) {
      AppState.log(logStr($r('app.string.log_import_read_fail'), String(e)));
      return null;
    }

    const parsed = parseTranscriptFile(jsonText);
    const file = parsed[0];
    const err = parsed[1];
    if (file === null) {
      AppState.log(logStr($r('app.string.log_import_err'), String(err)));
      return null;
    }
    AppState.log(logStr($r('app.string.log_import_parsed'), String(file.count)));

    const plan = await TranscriptTransfer.plan(AppState.db, file);
    AppState.log(logStr($r('app.string.log_import_preview'), plan.describe()));
    return [file, plan];
  }

  /** 从本地路径解析并预演（服务器下载后复用），返回与选择器一致的文件+预演结果 */
  static async planFromPath(context: common.UIAbilityContext,
    path: string): Promise<[TranscriptFile, TranscriptImportPlan] | null> {
    let jsonText = '';
    try {
      jsonText = fs.readTextSync(path);
    } catch (e) {
      AppState.log(logStr($r('app.string.log_import_read_fail'), String(e)));
      return null;
    }
    const parsed = parseTranscriptFile(jsonText);
    const file = parsed[0];
    const err = parsed[1];
    if (file === null) {
      AppState.log(logStr($r('app.string.log_import_err'), String(err)));
      return null;
    }
    AppState.log(logStr($r('app.string.log_import_parsed'), String(file.count)));
    const plan = await TranscriptTransfer.plan(AppState.db, file);
    AppState.log(logStr($r('app.string.log_import_preview'), plan.describe()));
    return [file, plan];
  }

  /** 确认后真正写库 */
  static async apply(context: common.UIAbilityContext, file: TranscriptFile): Promise<TranscriptImportOutcome | null> {
    try {
      const outcome = await TranscriptTransfer.apply(AppState.db, file, null);
      AppState.log(logStr($r('app.string.log_import_apply_done'), outcome.describe()));
      return outcome;
    } catch (e) {
      AppState.log(logStr($r('app.string.log_import_apply_fail'), String(e)));
      return null;
    }
  }
}
