import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { promptAction } from '@kit.ArkUI';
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
    TranscriptionQueue.running = true; // 先占位，避免双击并发启动两个队列
    // 自定义设置：识别语言与短音频跳过阈值（秒），以及识别范围（类别/压缩包）
    const lang: string = AppStorage.get<string>('whisperLang') ?? 'zh';
    const minSec: number = AppStorage.get<number>('skipThresholdSec') ?? 0.35;
    const scopeCat: number = AppStorage.get<number>('recScopeCat') ?? -1;
    const scopeZip: string = AppStorage.get<string>('recScopeZip') ?? '';
    const scopeDesc = scopeCat >= 0 ? `类别=${['语音', '音效', '其它', '界面', '音乐', '环境'][scopeCat] ?? scopeCat}`
      : '类别=全部';
    AppState.log(`[识别] 语言 ${lang}，跳过阈值 ${minSec}s，${scopeDesc}，压缩包=${scopeZip === '' ? '全部' : scopeZip}`);

    // 加载模型（首次约 1 秒，mmap）
    const loaded: boolean = await dfaudio.whisperLoad(modelPath);
    if (!loaded) {
      TranscriptionQueue.running = false;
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
        const batch = await AppState.db.queryPending(10, minSec, scopeCat, scopeZip);
        if (batch.length === 0) break;
        const remain = await AppState.db.pendingCount(minSec, scopeCat, scopeZip);

        for (const item of batch) {
          if (TranscriptionQueue.stopRequested) break;
          AppState.log(`[识别] 正在转写: ${item.fileName}`);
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
          // 秒级轮询转写进度：显示文件名/百分比/耗时，进度长时间不动则告警（疑似卡住）
          const t0 = Date.now();
          let lastPct = -1;
          let stallRounds = 0;
          let stallWarned = false;
          const timer = setInterval(() => {
            const pct = dfaudio.whisperProgress() as number;
            const sec = Math.floor((Date.now() - t0) / 1000);
            if (pct === lastPct) {
              stallRounds++;
            } else {
              stallRounds = 0;
            }
            lastPct = pct;
            // -2 = 编码阶段（whisper 编码期不报进度），-1 = 空闲
            let label: string;
            if (pct === -2) {
              const info = dfaudio.whisperEncodeInfo() as number;
              const k = info % 1000;
              const total = Math.floor(info / 1000);
              const encPct = total > 0 ? Math.round(k * 100 / total) : 0;
              label = `编码中 ${k}/${total}（${encPct}%）  ${sec}s`;
            } else {
              label = `${pct}%  ${sec}s`;
            }
            AppStorage.setOrCreate('transcribeStatus', `${item.fileName}  ${label}`);
            if (stallRounds >= 20 && !stallWarned) {
              stallWarned = true;
              AppState.log(`[识别] 注意：进度已 ${stallRounds}s 未变化，疑似卡住（可点停止）`);
            }
          }, 1000);
          const text: string = await dfaudio.whisperTranscribe(local, lang);
          clearInterval(timer);
          AppStorage.setOrCreate('transcribeStatus', '');
          done++;

          if (TranscriptionQueue.stopRequested) {
            // 立即停止：当前条目复位为待识别，下次从断点续跑
            AppState.log(`[识别] 已中断：${item.fileName}，已复位为待识别`);
            await AppState.db.setStatus(item.id, TranscribeStatus.Pending, Math.floor(Date.now() / 1000));
            break;
          }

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

  /** 停止：中断当前条目推理（abort_callback）并退出，条目复位后下次续跑 */
  static stop(): void {
    TranscriptionQueue.stopRequested = true;
    dfaudio.whisperCancel();
    AppState.log('[识别] 已请求停止，当前条目已中断');
  }

  /** 单条识别：只转写指定音频（分区页左滑入口），完成或中断即退出 */
  static async startSingle(item: AudioItem, onProgress: (done: number, remain: number, current: string, text: string) => void): Promise<boolean> {
    hilog.info(0x3200, 'DFAudio', '[识别] startSingle 进入: %{public}s', item.fileName);
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) return false;
    const res = ctx.resourceManager;
    if (TranscriptionQueue.running) {
      promptAction.showToast({ message: res.getStringSync($r('app.string.toast_queue_running')), duration: 2000 });
      AppState.log('[识别] 队列运行中，请先停止再单条识别');
      return false;
    }
    const modelPath: string = AppStorage.get<string>('recModelPath') ?? '';
    if (modelPath.length === 0) {
      promptAction.showToast({ message: res.getStringSync($r('app.string.toast_no_model')), duration: 2000 });
      AppState.log('[识别] 尚未导入模型，无法识别');
      return false;
    }
    promptAction.showToast({ message: res.getStringSync($r('app.string.toast_start_single'), item.fileName), duration: 1500 });
    const lang: string = AppStorage.get<string>('whisperLang') ?? 'zh';
    TranscriptionQueue.running = true;
    TranscriptionQueue.stopRequested = false;
    try {
      const loaded: boolean = await dfaudio.whisperLoad(modelPath);
      if (!loaded) {
        AppState.log('[识别] 模型加载失败，无法单条识别');
        return false;
      }
      onProgress(0, 1, item.fileName, '');
      const local = await PlayService.materialize(item, ctx);
      if (local === null) {
        await AppState.db.setStatus(item.id, TranscribeStatus.Failed, Math.floor(Date.now() / 1000));
        AppState.log(`[识别] 找不到音频，单条识别失败: ${item.fileName}`);
        return false;
      }
      await AppState.db.setStatus(item.id, TranscribeStatus.Running, Math.floor(Date.now() / 1000));
      const t0 = Date.now();
      const timer = setInterval(() => {
        const pct = dfaudio.whisperProgress() as number;
        const sec = Math.floor((Date.now() - t0) / 1000);
        // -2 = 编码阶段（whisper 编码期不报进度），-1 = 空闲
        let label: string;
        if (pct === -2) {
          const info = dfaudio.whisperEncodeInfo() as number;
          const k = info % 1000;
          const total = Math.floor(info / 1000);
          const encPct = total > 0 ? Math.round(k * 100 / total) : 0;
          label = `编码中 ${k}/${total}（${encPct}%）  ${sec}s`;
        } else {
          label = `${pct}%  ${sec}s`;
        }
        AppStorage.setOrCreate('transcribeStatus', `${item.fileName}  ${label}`);
      }, 1000);
      const text: string = await dfaudio.whisperTranscribe(local, lang);
      clearInterval(timer);
      AppStorage.setOrCreate('transcribeStatus', '');

      if (TranscriptionQueue.stopRequested) {
        // 中断：复位为待识别
        await AppState.db.setStatus(item.id, TranscribeStatus.Pending, Math.floor(Date.now() / 1000));
        promptAction.showToast({ message: res.getStringSync($r('app.string.toast_single_aborted')), duration: 2000 });
        return true;
      }
      await AppState.db.saveTranscription(item, text.trim(), '', Math.floor(Date.now() / 1000));
      onProgress(1, 0, item.fileName, text.trim());
      promptAction.showToast({ message: res.getStringSync($r('app.string.toast_single_done'), item.fileName), duration: 2000 });
      hilog.info(0x3200, 'DFAudio', '[识别] startSingle 完成: %{public}s, 文本 %{public}d 字符', item.fileName, text.trim().length);
      AppState.log(`[识别] 单条完成: ${item.fileName}`);
      return true;
    } finally {
      TranscriptionQueue.running = false;
      TranscriptionQueue.stopRequested = false;
      AppStorage.setOrCreate('transcribeStatus', '');
    }
  }

  /** 把「已跳过」的重新排队 */
  static async resetSkipped(): Promise<void> {
    await AppState.db.resetRunning();
    AppState.log('[识别] 已复位识别中/待识别条目');
  }

  /** 把已完成但文本为空的条目（空转中断/纯音效）重新排队重跑 */
  static async resetEmpty(): Promise<void> {
    const n: number = await AppState.db.resetEmpty();
    AppState.log(`[识别] 已复位空文本条目 ${n} 条，重新排队`);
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
