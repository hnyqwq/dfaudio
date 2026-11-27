import { AudioItem, TranscriptEntry, TranscriptSegment } from '../model/AudioItem';
import { fileIo as fs } from '@kit.CoreFileKit';
import { IndexDb, ImportSession } from '../data/IndexDb';

const FORMAT = 'dfaudio-transcripts';
const VERSION = 1;
const APP_NAME = '星河星语 · DFAudioStudio (HarmonyOS)';
const SAMPLE_LIMIT = 20;

/** 导出格式：UTF-8、PascalCase 键名，与 PC 版 TranscriptFile 互通 */
export class TranscriptFile {
  format: string = FORMAT;
  version: number = VERSION;
  app: string = APP_NAME;
  exportedAt: string = '';
  count: number = 0;
  entries: TranscriptEntry[] = [];
}

/** 预演结果 */
export class TranscriptImportPlan {
  inFile: number = 0;      // 文件里有效条目数
  matched: number = 0;     // 命中库里的条目数
  rowsAffected: number = 0;// 命中的库记录行数（同名同大小会命中多行）
  willChange: number = 0;  // 内容会变化的行数
  sameText: number = 0;    // 内容相同的行数（将跳过）
  unmatched: number = 0;   // 未命中
  emptyText: number = 0;   // 空文本
  unmatchedSamples: string[] = [];
  emptySamples: string[] = [];

  describe(): string {
    return `文件内 ${this.inFile} 条 · 命中 ${this.matched} 条（${this.rowsAffected} 行）· ` +
      `将更新 ${this.willChange} · 相同跳过 ${this.sameText} · 未命中 ${this.unmatched} · 空文本 ${this.emptyText}`;
  }
}

/** 写库结果 */
export class TranscriptImportOutcome {
  updated: number = 0;
  skippedSame: number = 0;
  unmatched: number = 0;
  emptyText: number = 0;
  seconds: number = 0;

  describe(): string {
    return `更新 ${this.updated} · 相同跳过 ${this.skippedSame} · 未命中 ${this.unmatched} · ` +
      `空文本 ${this.emptyText} · 耗时 ${this.seconds.toFixed(1)}s`;
  }
}

/** 从 JSON 文本解析交换文件（键名大小写不敏感、多余字段忽略） */
export function parseTranscriptFile(jsonText: string): [TranscriptFile | null, string] {
  let obj: Record<string, Object> | null = null;
  try {
    obj = JSON.parse(jsonText) as Record<string, Object>;
  } catch (e) {
    return [null, 'JSON 解析失败：文件不是合法的 JSON'];
  }
  if (obj === null) return [null, 'JSON 解析失败：文件不是合法的 JSON'];

  // Format 校验（大小写不敏感取键）
  const fmt = pickStr(obj, 'Format');
  if (fmt.length === 0 || fmt.toLowerCase() !== FORMAT.toLowerCase()) {
    return [null, `Format 不对：期望 "${FORMAT}"，实际 "${fmt}"`];
  }
  const version = pickNum(obj, 'Version');
  if (version > VERSION) {
    return [null, `Version 比程序新（${version} > ${VERSION}），请先升级应用`];
  }

  const file = new TranscriptFile();
  file.exportedAt = pickStr(obj, 'ExportedAt');
  const rawEntries = obj['Entries'];
  if (Array.isArray(rawEntries)) {
    for (const e of rawEntries as Record<string, Object>[]) {
      const entry = new TranscriptEntry();
      entry.fileName = pickStr(e, 'FileName');
      entry.size = pickNum(e, 'Size');
      entry.path = pickStr(e, 'Path');
      entry.text = pickStr(e, 'Text');
      entry.durationSec = pickNum(e, 'DurationSec');
      entry.category = pickStr(e, 'Category');
      entry.subCategory = pickStr(e, 'SubCategory');
      entry.updatedAt = pickStr(e, 'UpdatedAt');
      const segs = e['Segments'];
      if (Array.isArray(segs)) {
        entry.segments = [];
        for (const sg of segs as Record<string, Object>[]) {
          const seg = new TranscriptSegment();
          seg.start = pickNum(sg, 'Start');
          seg.end = pickNum(sg, 'End');
          seg.text = pickStr(sg, 'Text');
          entry.segments.push(seg);
        }
      }
      file.entries.push(entry);
    }
  }
  file.count = file.entries.length;
  return [file, ''];
}

function pickStr(obj: Record<string, Object>, key: string): string {
  const lower = key.toLowerCase();
  for (const k of Object.keys(obj)) {
    if (k.toLowerCase() === lower) {
      const v = obj[k];
      if (typeof v === 'string') return v;
      if (typeof v === 'number') return String(v);
      return '';
    }
  }
  return '';
}

function pickNum(obj: Record<string, Object>, key: string): number {
  const lower = key.toLowerCase();
  for (const k of Object.keys(obj)) {
    if (k.toLowerCase() === lower) {
      const v = obj[k];
      if (typeof v === 'number') return v;
      if (typeof v === 'string') {
        const n = parseFloat(v);
        return isNaN(n) ? 0 : n;
      }
      return 0;
    }
  }
  return 0;
}

export class TranscriptTransfer {
  /** 导出库里所有带识别文本的条目，返回 JSON 文本 */
  static async exportAll(db: IndexDb, exportDir: string): Promise<string> {
    const session = await db.openImportSession();
    // 简化：直接查全量已识别条目
    const items = await db.queryAllDone();
    const file = new TranscriptFile();
    file.exportedAt = new Date().toISOString();
    file.count = items.length;
    for (const it of items) {
      const e = new TranscriptEntry();
      e.fileName = it.fileName;
      e.size = it.size;
      e.path = it.path;
      e.text = it.text;
      e.durationSec = it.durationSec;
      e.category = String(it.category);
      e.subCategory = it.subCategory;
      file.entries.push(e);
    }
    const json = JSON.stringify(file, null, 2);
    const now = new Date();
    const pad = (n: number) => n.toString().padStart(2, '0');
    const name = `识别结果_${now.getFullYear()}${pad(now.getMonth() + 1)}${pad(now.getDate())}_${pad(now.getHours())}${pad(now.getMinutes())}${pad(now.getSeconds())}.json`;
    const path = `${exportDir}/${name}`;
    const f = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    fs.writeSync(f.fd, json);
    fs.closeSync(f.fd);
    return path;  }

  /** 只读预演：算清楚会命中多少、会改多少，不动数据库 */
  static async plan(db: IndexDb, file: TranscriptFile): Promise<TranscriptImportPlan> {
    const p = new TranscriptImportPlan();
    const session = await db.openImportSession();
    await session.open();
    try {
      for (const entry of file.entries) {
        const text = entry.text.trim();
        if (text.length === 0) {
          p.emptyText++;
          if (p.emptySamples.length < SAMPLE_LIMIT && entry.fileName.length > 0) {
            p.emptySamples.push(entry.fileName);
          }
          continue;
        }
        if (entry.fileName.length === 0 && entry.path.length === 0) {
          p.unmatched++;
          if (p.unmatchedSamples.length < SAMPLE_LIMIT) p.unmatchedSamples.push('(没有文件名)');
          continue;
        }
        p.inFile++;
        const hits = await session.find(entry.path, entry.fileName, entry.size);
        if (hits.length === 0) {
          p.unmatched++;
          if (p.unmatchedSamples.length < SAMPLE_LIMIT) {
            p.unmatchedSamples.push(entry.fileName.length > 0 ? entry.fileName : entry.path);
          }
          continue;
        }
        p.matched++;
        p.rowsAffected += hits.length;
        for (const hit of hits) {
          const existing = (hit[1] ?? '').trim();
          if (existing === text) p.sameText++;
          else p.willChange++;
        }
      }
    } finally {
      await session.rollback();
      await session.close();
    }
    return p;
  }

  /** 真正写库 */
  static async apply(db: IndexDb, file: TranscriptFile,
                     progress: ((done: number, total: number) => void) | null): Promise<TranscriptImportOutcome> {
    const outcome = new TranscriptImportOutcome();
    const start = Date.now();
    const total = file.entries.length;
    const session = await db.openImportSession();
    await session.open();
    let done = 0;
    try {
      const now = Math.floor(Date.now() / 1000);
      for (const entry of file.entries) {
        done++;
        if (done % 500 === 0 || done === total) {
          if (progress !== null) progress(done, total);
        }
        const text = entry.text.trim();
        if (text.length === 0) {
          outcome.emptyText++;
          continue;
        }
        if (entry.fileName.length === 0 && entry.path.length === 0) {
          outcome.unmatched++;
          continue;
        }
        const hits = await session.find(entry.path, entry.fileName, entry.size);
        if (hits.length === 0) {
          outcome.unmatched++;
          continue;
        }
        const segJson = entry.segments !== null && entry.segments.length > 0
          ? JSON.stringify(entry.segments) : '';
        for (const hit of hits) {
          const existing = (hit[1] ?? '').trim();
          if (existing === text) {
            outcome.skippedSame++;
            continue;
          }
          await session.update(hit[0], text, segJson, now);
          outcome.updated++;
        }
      }
      await session.commit();
    } catch (e) {
      await session.rollback();
      throw new Error(String(e));
    } finally {
      await session.close();
    }
    outcome.seconds = (Date.now() - start) / 1000;
    return outcome;
  }
}
