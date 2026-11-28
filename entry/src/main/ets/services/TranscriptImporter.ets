import { fileIo as fs } from '@kit.CoreFileKit';
import { picker } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { parseTranscriptFile, TranscriptTransfer, TranscriptFile, TranscriptImportPlan, TranscriptImportOutcome } from '../core/services/TranscriptTransfer';
import { AppState } from './AppState';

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
      AppState.log(`[导入] 拷贝失败: ${String(e)}`);
      return null;
    }

    let jsonText = '';
    try {
      jsonText = fs.readTextSync(tmp);
    } catch (e) {
      AppState.log(`[导入] 读取失败: ${String(e)}`);
      return null;
    }

    const parsed = parseTranscriptFile(jsonText);
    const file = parsed[0];
    const err = parsed[1];
    if (file === null) {
      AppState.log(`[导入] ${err}`);
      return null;
    }
    AppState.log(`[导入] 解析成功：${file.count} 条，开始预演`);

    const plan = await TranscriptTransfer.plan(AppState.db, file);
    AppState.log(`[导入] 预演：${plan.describe()}`);
    return [file, plan];
  }

  /** 从本地路径解析并预演（服务器下载后复用），返回与选择器一致的文件+预演结果 */
  static async planFromPath(context: common.UIAbilityContext,
    path: string): Promise<[TranscriptFile, TranscriptImportPlan] | null> {
    let jsonText = '';
    try {
      jsonText = fs.readTextSync(path);
    } catch (e) {
      AppState.log(`[导入] 读取失败: ${String(e)}`);
      return null;
    }
    const parsed = parseTranscriptFile(jsonText);
    const file = parsed[0];
    const err = parsed[1];
    if (file === null) {
      AppState.log(`[导入] ${err}`);
      return null;
    }
    AppState.log(`[导入] 解析成功：${file.count} 条，开始预演`);
    const plan = await TranscriptTransfer.plan(AppState.db, file);
    AppState.log(`[导入] 预演：${plan.describe()}`);
    return [file, plan];
  }

  /** 确认后真正写库 */
  static async apply(context: common.UIAbilityContext, file: TranscriptFile): Promise<TranscriptImportOutcome | null> {
    try {
      const outcome = await TranscriptTransfer.apply(AppState.db, file, null);
      AppState.log(`[导入] 写库完成：${outcome.describe()}`);
      return outcome;
    } catch (e) {
      AppState.log(`[导入] 写库失败: ${String(e)}`);
      return null;
    }
  }
}
