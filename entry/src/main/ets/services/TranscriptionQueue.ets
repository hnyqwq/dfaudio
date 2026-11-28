import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { AudioItem, TranscribeStatus } from '../core/model/AudioItem';
import { AppState } from './AppState';
import { PlayService } from './PlayService';

import dfaudio, { ZipEntryNative } from 'libdfaudio.so';

/** 识别队列：断点续跑、失败重试、结果按 (FileName,Size) 同步双份 */
export class TranscriptionQueue {
  private static running: boolean = false;
  private static stopRequested: boolean = false;

  static isRunning(): boolean {
    return TranscriptionQueue.running;
  }

  /** 启动：加载模型 -> 循环取待识别条目 -> 转写 -> 写库（双份同步） */
  static async start(context: common.UIAbilityContext, modelPath: string,
                     onProgress: (done: number, remain: number, current: string, text: string) => void): Promise<boolean> {
    if (TranscriptionQueue.running) return true;
    if (!AppState.ready) return false;
    // 自定义设置：识别语言与短音频跳过阈值（秒）
    const lang: string = AppStorage.get<string>('whisperLang') ?? 'zh';
    const minSec: number = AppStorage.get<number>('skipThresholdSec') ?? 0.35;
    AppState.log(`[识别] 语言 ${lang}，跳过阈值 ${minSec}s`);

    // 加载模型（首次约 1 秒，mmap）
    const loaded: boolean = dfaudio.whisperLoad(modelPath) as boolean;
    if (!loaded) {
      AppState.log(`[识别] 模型加载失败：${modelPath}`);
      return false;
    }
    AppState.log(`[识别] 模型已加载：${modelPath}`);

    // 上次异常退出卡在「识别中」的条目复位重跑
    await AppState.db.resetRunning();

    TranscriptionQueue.running = true;
    TranscriptionQueue.stopRequested = false;
    let done = 0;

    try {
      while (!TranscriptionQueue.stopRequested) {
        const batch = await AppState.db.queryPending(10, minSec);
        if (batch.length === 0) break;
        const remain = await AppState.db.pendingCount(minSec);

        for (const item of batch) {
          if (TranscriptionQueue.stopRequested) break;
          onProgress(done, remain, item.fileName, '');

          // 落成本地文件（zip 条目按需解压，带缓存）
          const local = await PlayService.materialize(item, context);
          if (local === null) {
            await AppState.db.setStatus(item.id, TranscribeStatus.Failed,
              Math.floor(Date.now() / 1000));
            AppState.log(`[识别] 找不到音频，标记失败: ${item.fileName}`);
            continue;
          }

          await AppState.db.setStatus(item.id, TranscribeStatus.Running, Math.floor(Date.now() / 1000));
          const text: string = dfaudio.whisperTranscribe(local, lang) as string;
          done++;

          if (text.trim().length > 0) {
            await AppState.db.saveTranscription(item, text.trim(), '', Math.floor(Date.now() / 1000));
            onProgress(done, remain, item.fileName, text.trim());
          } else {
            // 无文本也视为完成（纯音效），但保留状态避免反复重跑
            await AppState.db.saveTranscription(item, '', '', Math.floor(Date.now() / 1000));
            onProgress(done, remain, item.fileName, '');
          }
        }
      }
    } finally {
      TranscriptionQueue.running = false;
      TranscriptionQueue.stopRequested = false;
      const left = await AppState.db.pendingCount(minSec);
      AppState.log(`[识别] 队列结束：本轮 ${done} 条，剩余 ${left}`);
      onProgress(done, left, '', '');
    }
    return true;
  }

  /** 停止：当前条目完成后退出（下次从断点继续） */
  static stop(): void {
    TranscriptionQueue.stopRequested = true;
    AppState.log('[识别] 已请求停止，当前条目完成后退出');
  }

  /** 把「已跳过」的重新排队 */
  static async resetSkipped(): Promise<void> {
    await AppState.db.resetRunning();
    AppState.log('[识别] 已复位识别中/待识别条目');
  }

  /** 扫描模型目录：files/models 下的 *.bin（命名不区分大小写），ggml-* 优先 */
  static async findModels(context: common.UIAbilityContext): Promise<string[]> {
    const dir = `${context.filesDir}/models`;
    let names: string[] = [];
    try {
      if (!fs.accessSync(dir)) {
        AppState.log(`[识别] 模型目录不存在：${dir}`);
        return [];
      }
      names = await fs.listFile(dir);
    } catch (e) {
      AppState.log(`[识别] 模型目录读取失败：${String(e)}`);
      return [];
    }
    AppState.log(`[识别] ${dir} 共 ${names.length} 个文件${names.length > 0 ? '：' + names.join('、') : ''}`);

    const models: string[] = [];
    for (const n of names) {
      if (n.toLowerCase().endsWith('.bin')) {
        models.push(`${dir}/${n}`);
      }
    }
    // ggml-* 优先排前
    models.sort((a: string, b: string) => {
      const ag = a.split('/').pop()?.toLowerCase().startsWith('ggml-') ? 0 : 1;
      const bg = b.split('/').pop()?.toLowerCase().startsWith('ggml-') ? 0 : 1;
      return ag - bg;
    });
    return models;
  }
}
