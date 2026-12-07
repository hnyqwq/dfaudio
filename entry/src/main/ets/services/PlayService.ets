import { fileIo as fs } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { avSession as AVSessionManager } from '@kit.AVSessionKit';
import { audio } from '@kit.AudioKit';
import { image } from '@kit.ImageKit';
import { common } from '@kit.AbilityKit';
import { AudioItem } from '../core/model/AudioItem';
import { AppState, logStr } from './AppState';

import dfaudio, { ZipEntryNative } from 'libdfaudio.so';

/** 播放器封装：沙箱文件直播；zip 条目按需解压到缓存再播；接入播控中心（AVSession） */
export class PlayService {
  private static player: media.AVPlayer | null = null;
  private static currentKey: string = '';
  private static paused: boolean = false;
  private static session: AVSessionManager.AVSession | null = null;
  private static openFd: number = -1;
  /** 循环模式：0 不循环 / 1 单曲循环 / 2 列表循环 */
  private static loopMode: number = 0;
  private static queue: AudioItem[] = [];
  private static queueIndex: number = -1;
  private static lastContext: common.UIAbilityContext | null = null;
  private static speedFactor: number = 1.0;
  private static spatialInit: boolean = false;

  /** 播放一条（重复单击同一条则忽略；换条则切源） */
  static async play(item: AudioItem, context: common.UIAbilityContext): Promise<void> {
    const key = `${item.root}|${item.relPath}`;
    if (PlayService.currentKey === key && PlayService.player !== null) {
      return;
    }
    PlayService.lastContext = context;
    PlayService.queueIndex = PlayService.indexOfKey(key);
    const localPath = await PlayService.materialize(item, context);
    if (localPath === null) {
      AppState.log(logStr($r('app.string.log_play_file_missing'), item.relPath));
      return;
    }

    await PlayService.stop();
    const avPlayer = await media.createAVPlayer();
    const file = fs.openSync(localPath, fs.OpenMode.READ_ONLY);
    const st = fs.statSync(localPath);
    AppState.log(logStr($r('app.string.log_play_fd_info'), String(file.fd), String(st.size), localPath));

    avPlayer.on('error', (err: BusinessError) => {
      AppState.log(logStr($r('app.string.log_play_error'), String(err.message), localPath));
    });
    avPlayer.on('stateChange', (state: string) => {
      if (state === 'completed') {
        PlayService.currentKey = '';
        PlayService.reportState(AVSessionManager.PlaybackState.PLAYBACK_STATE_STOP);
        if (PlayService.loopMode === 2) {
          // 列表循环：播完自动切下一首（到末尾回到第一首）
          PlayService.playNext();
        }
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
    AppStorage.setOrCreate<string>('nowPlayingArtist', item.root);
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
      AppState.log(logStr($r('app.string.log_play_start_fail'), String(e), localPath));
      PlayService.closeOpenFd();
      PlayService.player = null;
      PlayService.currentKey = '';
      return;
    }
    // 新播放器沿用当前循环设置
    avPlayer.loop = PlayService.loopMode === 1;
    if (PlayService.speedFactor !== 1.0) {
      avPlayer.setSpeed(PlayService.speedEnum(PlayService.speedFactor));
    }

    // 上报到播控中心：标题/来源 + 时长 + 封面（应用图标） + 播放状态
    await PlayService.ensureSession(context);
    if (PlayService.session !== null) {
      const meta: AVSessionManager.AVMetadata = {
        assetId: key,
        title: item.fileName,
        artist: item.root,
        duration: avPlayer.duration,
      };
      const icon = await PlayService.loadAppIcon(context);
      if (icon !== null) {
        meta.mediaImage = icon;
      }
      await PlayService.session.setAVMetadata(meta);
      await PlayService.reportState(AVSessionManager.PlaybackState.PLAYBACK_STATE_PLAY, avPlayer.duration);
    }
    AppStorage.setOrCreate<number>('playDur', avPlayer.duration);
    AppState.log(logStr($r('app.string.log_play_start'), item.fileName));
  }

  /** 加载应用图标作为播控封面 */
  private static async loadAppIcon(context: common.UIAbilityContext): Promise<image.PixelMap | null> {
    try {
      const buf = await context.resourceManager.getMediaContent($r('app.media.foreground').id);
      const src = image.createImageSource(buf.buffer as ArrayBuffer);
      return await src.createPixelMap();
    } catch (e) {
      return null;
    }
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
    // 播控中心拖动进度条
    session.on('seek', (time: number) => {
      PlayService.seek(time);
    });
    // 播控中心设置循环：映射为内部三态（1 单曲 / 2 列表 / 其它不循环）
    session.on('setLoopMode', (mode: AVSessionManager.LoopMode) => {
      PlayService.setLoopMode(mode === AVSessionManager.LoopMode.LOOP_MODE_SINGLE ? 1
        : mode === AVSessionManager.LoopMode.LOOP_MODE_LIST ? 2 : 0);
    });
    // 播控中心上一首/下一首
    session.on('playNext', () => {
      PlayService.nextTrack();
    });
    session.on('playPrevious', () => {
      PlayService.prevTrack();
    });
    await session.activate();
    PlayService.session = session;
    PlayService.initSpatialMonitor();
    PlayService.logSpatialStatus();
  }

  /** 空间音频：订阅开关变化（只订阅一次） */
  static initSpatialMonitor(): void {
    if (PlayService.spatialInit) return;
    PlayService.spatialInit = true;
    try {
      const spatial = audio.getAudioManager().getSpatializationManager();
      spatial.on('spatializationEnabledChangeForCurrentDevice', (enabled: boolean) => {
        PlayService.logSpatialStatus();
      });
    } catch (e) {
      AppState.log(logStr($r('app.string.log_spatial_sub_fail'), String(e)));
    }
  }

  /** 查询并打印空间音频状态（每次播放时调用，日志卡底部可见） */
  static logSpatialStatus(): void {
    try {
      const audioManager = audio.getAudioManager();
      const spatial = audioManager.getSpatializationManager();
      let supported = false;
      let supportedNames = '';
      const routing = audioManager.getRoutingManager();
      const devices = routing.getDevicesSync(audio.DeviceFlag.OUTPUT_DEVICES_FLAG);
      for (let i = 0; i < devices.length; i++) {
        if (devices[i].spatializationSupported) {
          supported = true;
          supportedNames += `${devices[i].name};`;
        }
      }
      const enabled = spatial.isSpatializationEnabledForCurrentDevice();
      AppStorage.setOrCreate<boolean>('spatialActive', enabled && supported);
      AppState.log(logStr($r('app.string.log_spatial_support'), String(supported), supportedNames, String(enabled)));
    } catch (e) {
      AppState.log(logStr($r('app.string.log_spatial_query_fail'), String(e)));
    }
  }

  private static async reportState(state: AVSessionManager.PlaybackState, durationMs: number = -1): Promise<void> {
    if (PlayService.session === null) return;
    try {
      const ps: AVSessionManager.AVPlaybackState = { state: state };
      if (durationMs >= 0) {
        ps.duration = durationMs;
      }
      // 上报当前播放位置，播控中心据此显示进度条
      const pos = AppStorage.get<number>('playPos') ?? 0;
      ps.position = { elapsedTime: pos, updateTime: Date.now() };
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

  /** 变速播放（0.75/1.0/1.25/1.5/2.0） */
  static setSpeed(factor: number): void {
    PlayService.speedFactor = factor;
    AppStorage.setOrCreate<number>('playSpeed', factor);
    if (PlayService.player !== null) {
      PlayService.player.setSpeed(PlayService.speedEnum(factor));
    }
  }

  private static speedEnum(factor: number): media.PlaybackSpeed {
    if (factor === 0.75) return media.PlaybackSpeed.SPEED_FORWARD_0_75_X;
    if (factor === 1.25) return media.PlaybackSpeed.SPEED_FORWARD_1_25_X;
    if (factor === 1.5) return media.PlaybackSpeed.SPEED_FORWARD_1_50_X;
    if (factor === 1.75) return media.PlaybackSpeed.SPEED_FORWARD_1_75_X;
    if (factor === 2.0) return media.PlaybackSpeed.SPEED_FORWARD_2_00_X;
    return media.PlaybackSpeed.SPEED_FORWARD_1_00_X;
  }

  /** 下一首：列表循环时到末尾回到第一首，否则到最后为止 */
  static nextTrack(): void {
    if (PlayService.queue.length === 0 || PlayService.lastContext === null) return;
    let idx = PlayService.queueIndex + 1;
    if (idx >= PlayService.queue.length) {
      if (PlayService.loopMode === 2) {
        idx = 0;
      } else {
        return;
      }
    }
    PlayService.queueIndex = idx;
    PlayService.play(PlayService.queue[idx], PlayService.lastContext);
  }

  /** 上一首：播放超过 3 秒先回到开头，否则切到上一条 */
  static prevTrack(): void {
    if (PlayService.queue.length === 0 || PlayService.lastContext === null) return;
    const pos = AppStorage.get<number>('playPos') ?? 0;
    if (pos > 3000) {
      PlayService.seek(0);
      return;
    }
    let idx = PlayService.queueIndex - 1;
    if (idx < 0) {
      idx = PlayService.loopMode === 2 ? PlayService.queue.length - 1 : 0;
    }
    PlayService.queueIndex = idx;
    PlayService.play(PlayService.queue[idx], PlayService.lastContext);
  }

  /** 单独提取：解压/复制音频到 filesDir/extracted，返回落盘路径 */
  static async exportItem(item: AudioItem, context: common.UIAbilityContext): Promise<string | null> {
    const src = await PlayService.materialize(item, context);
    if (src === null) return null;
    const dir = `${context.filesDir}/extracted`;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir);
      }
    } catch (e) {
      // 目录已存在
    }
    const dest = `${dir}/${item.fileName}`;
    fs.copyFileSync(src, dest);
    if (!fs.accessSync(dest) || fs.statSync(dest).size <= 0) {
      AppState.log(logStr($r('app.string.log_extract_empty'), item.fileName));
      return null;
    }
    return dest;
  }

  /** 设置循环模式：0 不循环 / 1 单曲循环 / 2 列表循环 */
  static setLoopMode(mode: number): void {
    PlayService.loopMode = mode;
    AppStorage.setOrCreate<number>('playLoopMode', mode);
    if (PlayService.player !== null) {
      PlayService.player.loop = mode === 1;
    }
  }

  /** 同步当前播放队列（分区页当前筛选列表，点击条目时调用） */
  static setQueue(items: AudioItem[], current: AudioItem): void {
    PlayService.queue = items;
    PlayService.queueIndex = PlayService.indexOfKey(`${current.root}|${current.relPath}`);
  }

  private static indexOfKey(key: string): number {
    for (let i = 0; i < PlayService.queue.length; i++) {
      const it = PlayService.queue[i];
      if (`${it.root}|${it.relPath}` === key) return i;
    }
    return -1;
  }

  /** 列表循环：播完自动切下一首，到末尾回到第一首 */
  private static playNext(): void {
    if (PlayService.queue.length === 0 || PlayService.lastContext === null) return;
    if (PlayService.queueIndex < 0) return;
    const idx = (PlayService.queueIndex + 1) % PlayService.queue.length;
    PlayService.queueIndex = idx;
    PlayService.play(PlayService.queue[idx], PlayService.lastContext);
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
    // 已单独提取过的优先用 extracted 里的文件：删掉压缩包也能听
    const extractedPath = `${context.filesDir}/extracted/${item.fileName}`;
    try {
      if (fs.accessSync(extractedPath) && fs.statSync(extractedPath).size > 0) {
        return extractedPath;
      }
    } catch (e) {
      // 无已提取文件，走原逻辑
    }
    if (!item.path.startsWith('zip://')) {
      return fs.accessSync(item.path) ? item.path : null;
    }

    const zipPath = `${context.filesDir}/zips/${item.root}`;
    if (!fs.accessSync(zipPath)) {
      AppState.log(logStr($r('app.string.log_play_zip_missing'), item.root));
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
        AppState.log(logStr($r('app.string.log_play_unzip_fail'), item.relPath));
        return null;
      }
      if (fs.statSync(dest).size <= 0) {
        AppState.log(logStr($r('app.string.log_play_unzip_empty'), item.relPath));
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
