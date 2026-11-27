import { fileIo as fs } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { common } from '@kit.AbilityKit';
import { AudioItem } from '../core/model/AudioItem';
import { AppState } from './AppState';

import dfaudio, { ZipEntryNative } from 'libdfaudio.so';

/** 播放器封装：沙箱文件直播；zip 条目按需解压到缓存再播 */
export class PlayService {
  private static player: media.AVPlayer | null = null;
  private static currentKey: string = '';

  /** 播放一条（重复单击同一条则忽略；换条则切源） */
  static async play(item: AudioItem, context: common.UIAbilityContext): Promise<void> {
    const key = `${item.root}|${item.relPath}`;
    if (PlayService.currentKey === key && PlayService.player !== null) {
      return;
    }
    const localPath = await PlayService.materialize(item, context);
    if (localPath === null) {
      AppState.log(`[播放] 找不到文件: ${item.relPath}`);
      return;
    }

    await PlayService.stop();
    const avPlayer = await media.createAVPlayer();
    const file = fs.openSync(localPath, fs.OpenMode.READ_ONLY);
    avPlayer.fdSrc = { fd: file.fd };

    avPlayer.on('error', (err: BusinessError) => {
      AppState.log(`[播放] 错误: ${err.message}`);
    });
    avPlayer.on('stateChange', (state: string) => {
      if (state === 'completed') {
        PlayService.currentKey = '';
      }
    });

    PlayService.player = avPlayer;
    PlayService.currentKey = key;
    avPlayer.prepare();
    avPlayer.play();
    AppState.log(`开始播放：${item.fileName}`);
  }

  static async stop(): Promise<void> {
    const p = PlayService.player;
    if (p !== null) {
      PlayService.player = null;
      PlayService.currentKey = '';
      try {
        await p.stop();
        await p.release();
      } catch (e) {
        // 已释放
      }
    }
  }

  static get playing(): boolean {
    return PlayService.player !== null;
  }

  /** 把条目落成沙箱本地文件：普通文件直接用；zip 条目解压到 cache（识别队列复用） */
  static async materialize(item: AudioItem, context: common.UIAbilityContext): Promise<string | null> {
    if (!item.path.startsWith('zip://')) {
      return fs.accessSync(item.path) ? item.path : null;
    }

    const zipPath = `${context.filesDir}/zips/${item.root}`;
    if (!fs.accessSync(zipPath)) {
      AppState.log(`[播放] zip 不在沙箱: ${item.root}`);
      return null;
    }

    // 找到条目偏移（列表量大时仍是一次 native 枚举，~10 万条 < 1s）
    let natives: ZipEntryNative[] = [];
    try {
      natives = dfaudio.listZipEntries(zipPath) as ZipEntryNative[];
    } catch (e) {
      return null;
    }
    let offset = -1;
    for (const n of natives) {
      if (n.name === item.relPath) {
        offset = n.offset;
        break;
      }
    }
    if (offset < 0) return null;

    // 解压到缓存（同名复用）
    const cacheDir = `${context.cacheDir}/wav`;
    try {
      if (!fs.accessSync(cacheDir)) {
        fs.mkdirSync(cacheDir);
      }
    } catch (e) {
      // 目录已存在
    }
    const dest = `${cacheDir}/${item.fileName}`;
    if (fs.accessSync(dest)) return dest;

    const ok: boolean = dfaudio.extractEntry(zipPath, offset, dest) as boolean;
    if (!ok) {
      AppState.log(`[播放] 解压失败: ${item.relPath}`);
      return null;
    }
    return dest;
  }
}

interface BusinessError {
  code: number;
  message: string;
}
