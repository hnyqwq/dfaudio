import { fileIo as fs } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { avSession as AVSessionManager } from '@kit.AVSessionKit';
import { common } from '@kit.AbilityKit';
import { AudioItem } from '../core/model/AudioItem';
import { AppState } from './AppState';

import dfaudio, { ZipEntryNative } from 'libdfaudio.so';

/** 播放器封装：沙箱文件直播；zip 条目按需解压到缓存再播；接入播控中心（AVSession） */
export class PlayService {
  private static player: media.AVPlayer | null = null;
  private static currentKey: string = '';
  private static paused: boolean = false;
  private static session: AVSessionManager.AVSession | null = null;
  private static openFd: number = -1;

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
    const st = fs.statSync(localPath);
    AppState.log(`[播放] fd=${file.fd} size=${st.size} ${localPath}`);

    avPlayer.on('error', (err: BusinessError) => {
      AppState.log(`[播放] 错误: ${err.message}`);
    });
    avPlayer.on('stateChange', (state: string) => {
      if (state === 'completed') {
        PlayService.currentKey = '';
        PlayService.reportState(AVSessionManager.PlaybackState.PLAYBACK_STATE_STOP);
      }
    });
    // 进度：timeUpdate 回调当前毫秒，供页面进度条与播控中心时长显示
    avPlayer.on('timeUpdate', (t: number) => {
      AppStorage.setOrCreate<number>('playPos', t);
    });

    PlayService.player = avPlayer;
    PlayService.currentKey = key;
    PlayService.paused = false;
    AppStorage.setOrCreate<string>('nowPlayingTitle', item.fileName);
    AppStorage.setOrCreate<number>('playPos', 0);
    AppStorage.setOrCreate<number>('playDur', 0);
    AppStorage.setOrCreate<boolean>('playPaused', false);
    try {
      // SetSource 异步生效：fdSrc 设置后状态 idle -> initialized，必须等 initialized 再 prepare
      await new Promise<void>((resolve, reject) => {
        avPlayer.on('stateChange', (state: string) => {
          if (state === 'initialized') {
            avPlayer.prepare().then(() => {
              return avPlayer.play();
            }).then(() => {
              resolve();
            }).catch((err: BusinessError) => {
              reject(new Error(err.message));
            });
          }
        });
        // 赋值 fdSrc 触发 idle -> initialized
        avPlayer.fdSrc = { fd: file.fd, offset: 0, length: st.size };
        PlayService.openFd = file.fd;
      });
    } catch (e) {
      AppState.log(`[播放] 启动失败: ${String(e)} (文件: ${localPath})`);
      PlayService.closeOpenFd();
      PlayService.player = null;
      PlayService.currentKey = '';
      return;
    }

    // 上报到播控中心：标题/来源 + 时长 + 播放状态
    await PlayService.ensureSession(context);
    if (PlayService.session !== null) {
      const meta: AVSessionManager.AVMetadata = {
        assetId: key,
        title: item.fileName,
        artist: item.root,
        duration: avPlayer.duration,
      };
      await PlayService.session.setAVMetadata(meta);
      await PlayService.reportState(AVSessionManager.PlaybackState.PLAYBACK_STATE_PLAY, avPlayer.duration);
    }
    AppStorage.setOrCreate<number>('playDur', avPlayer.duration);
    AppState.log(`开始播放：${item.fileName}`);
  }

  /** 关闭当前播放持有的文件描述符 */
  private static closeOpenFd(): void {
    if (PlayService.openFd >= 0) {
      try {
        fs.closeSync(PlayService.openFd);
      } catch (e) {
        // fd 已关闭
      }
      PlayService.openFd = -1;
    }
  }

  /** 播控中心会话：懒创建一次，注册系统播控命令 */
  private static async ensureSession(context: common.UIAbilityContext): Promise<void> {
    if (PlayService.session !== null) return;
    const session = await AVSessionManager.createAVSession(context, 'dfaudio-playback', 'audio');
    session.on('play', () => {
      PlayService.resume();
    });
    session.on('pause', () => {
      PlayService.pause();
    });
    session.on('stop', () => {
      PlayService.stop();
    });
    await session.activate();
    PlayService.session = session;
  }

  private static async reportState(state: AVSessionManager.PlaybackState, durationMs: number = -1): Promise<void> {
    if (PlayService.session === null) return;
    try {
      const ps: AVSessionManager.AVPlaybackState = { state: state };
      if (durationMs >= 0) {
        ps.duration = durationMs;
      }
      await PlayService.session.setAVPlaybackState(ps);
    } catch (e) {
      // 播控状态上报失败不影响本地播放
    }
  }

  static async pause(): Promise<void> {
    if (PlayService.player === null || PlayService.paused) return;
    await PlayService.player.pause();
    PlayService.paused = true;
    AppStorage.setOrCreate<boolean>('playPaused', true);
    await PlayService.reportState(AVSessionManager.PlaybackState.PLAYBACK_STATE_PAUSE,
      PlayService.player?.duration ?? -1);
  }

  static async resume(): Promise<void> {
    if (PlayService.player === null || !PlayService.paused) return;
    await PlayService.player.play();
    PlayService.paused = false;
    AppStorage.setOrCreate<boolean>('playPaused', false);
    await PlayService.reportState(AVSessionManager.PlaybackState.PLAYBACK_STATE_PLAY,
      PlayService.player?.duration ?? -1);
  }

  /** 跳转到指定毫秒（进度条拖动） */
  static seek(ms: number): void {
    if (PlayService.player !== null) {
      PlayService.player.seek(ms);
    }
  }

  static async stop(): Promise<void> {
    const p = PlayService.player;
    if (p !== null) {
      PlayService.player = null;
      PlayService.currentKey = '';
      PlayService.paused = false;
      try {
        await p.stop();
        await p.release();
      } catch (e) {
        // 已释放
      }
      await PlayService.reportState(AVSessionManager.PlaybackState.PLAYBACK_STATE_STOP);
    }
    PlayService.closeOpenFd();
    AppStorage.setOrCreate<string>('nowPlayingTitle', '');
    AppStorage.setOrCreate<boolean>('playPaused', false);
    AppStorage.setOrCreate<number>('playPos', 0);
    AppStorage.setOrCreate<number>('playDur', 0);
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

    // 解压到缓存（同名且有效则复用；0 字节等坏缓存删除重解压）
    const cacheDir = `${context.cacheDir}/wav`;
    try {
      if (!fs.accessSync(cacheDir)) {
        fs.mkdirSync(cacheDir);
      }
    } catch (e) {
      // 目录已存在
    }
    const dest = `${cacheDir}/${item.fileName}`;
    let cached = false;
    try {
      if (fs.accessSync(dest)) {
        cached = fs.statSync(dest).size > 0;
      }
    } catch (e) {
      cached = false;
    }
    if (!cached) {
      try {
        if (fs.accessSync(dest)) {
          fs.unlinkSync(dest);
        }
      } catch (e) {
        // 无需删除
      }
      const ok: boolean = dfaudio.extractEntry(zipPath, offset, dest) as boolean;
      if (!ok) {
        AppState.log(`[播放] 解压失败: ${item.relPath}`);
        return null;
      }
      if (fs.statSync(dest).size <= 0) {
        AppState.log(`[播放] 解压结果为空文件: ${item.relPath}`);
        return null;
      }
    }
    return dest;
  }
}

interface BusinessError {
  code: number;
  message: string;
}
