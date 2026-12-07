/** 音频大类，与 PC 版 AudioCategory 对齐 */
export enum AudioCategory {
  Voice = 0,     // 语音
  Sfx = 1,       // 音效
  Other = 2,     // 其它
  Ui = 3,        // 界面
  Music = 4,     // 音乐
  Ambience = 5,  // 环境
}

export const CATEGORY_NAMES: string[] = ['语音', '音效', '其它', '界面', '音乐', '环境'];

/** 各类别的本地化名称资源（顺序与 CATEGORY_NAMES 对应，渲染时经 resourceManager 取值） */
export const CATEGORY_NAME_RES: Resource[] = [
  $r('app.string.cat_name_voice'),
  $r('app.string.cat_name_sfx'),
  $r('app.string.cat_name_other'),
  $r('app.string.cat_name_ui'),
  $r('app.string.cat_name_music'),
  $r('app.string.cat_name_ambient')
];

/** 识别状态：0=待识别 1=识别中 2=已完成 3=已跳过 4=失败 */
export enum TranscribeStatus {
  Pending = 0,
  Running = 1,
  Done = 2,
  Skipped = 3,
  Failed = 4,
}

/** 与 PC 版 AudioItem 对齐的索引条目 */
export class AudioItem {
  id: number = 0;
  path: string = '';        // 虚拟路径（zip:内路径 或 沙箱绝对路径）
  root: string = '';        // Media / Localized / zip 文件名
  relPath: string = '';
  fileName: string = '';
  size: number = 0;
  mtime: number = 0;
  category: AudioCategory = AudioCategory.Other;
  subCategory: string = '';
  operator: string = '';
  eventTag: string = '';
  mapTag: string = '';
  sideTag: string = '';
  skinTag: string = '';
  sceneTag: string = '';
  durationSec: number = 0;
  sampleRate: number = 0;
  channels: number = 0;
  status: TranscribeStatus = TranscribeStatus.Pending;
  text: string = '';
  segmentsJson: string = '';
  updatedAt: number = 0;
}

/** WAV 头探测结果 */
export class WavInfo {
  durationSec: number = 0;
  sampleRate: number = 0;
  channels: number = 0;
  ok: boolean = false;
}

/** 识别分段（与 PC 版 SegmentsJson 内的元素对齐） */
export class TranscriptSegment {
  start: number = 0;
  end: number = 0;
  text: string = '';
}

/** 识别结果交换文件的条目 */
export class TranscriptEntry {
  fileName: string = '';
  size: number = 0;
  path: string = '';
  text: string = '';
  segments: TranscriptSegment[] | null = null;
  durationSec: number = 0;
  category: string = '';
  subCategory: string = '';
  updatedAt: string = '';
}
