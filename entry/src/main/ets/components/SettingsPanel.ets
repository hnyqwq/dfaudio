import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { AppState, logStr } from '../services/AppState';
import { PRESETS, ClassifierPreset } from '../core/indexing/ClassifierPreset';
import { DEFAULT_SERVER_BASE } from '../services/RemoteCatalog';
import { TabSegmentButtonV2, SegmentButtonV2Item, SegmentButtonV2Items } from '@ohos.arkui.advanced.SegmentButtonV2';

/** 可选识别语言（Whisper 语言代码） */
const LANG_CODES: string[] = ['auto', 'zh', 'en', 'ja'];

/** 分卷条目：文件名 + 大小（MB） */
class ZipEntryInfo {
  name: string = '';
  sizeMb: number = 0;
  constructor(name: string, sizeMb: number) {
    this.name = name;
    this.sizeMb = sizeMb;
  }
}

@Component
export struct SettingsPanel {
  @Link showPanel: boolean;
  @StorageLink('presetId') presetId: string = 'df';
  @StorageLink('serverBase') serverBase: string = DEFAULT_SERVER_BASE;
  @StorageLink('whisperLang') whisperLang: string = 'zh';
  @StorageLink('skipThresholdSec') skipThresholdSec: number = 0.35;
  @State zipsSizeMb: number = 0;
  @State modelsSizeMb: number = 0;
  @State extractedSizeMb: number = 0;
  @State listenedSizeMb: number = 0;
  @State cleaning: boolean = false;
  @State zipEntries: ZipEntryInfo[] = [];
  @StorageLink('playerBarMode') playerBarMode: string = 'miniBar';

  aboutToAppear(): void {
    this.refreshStorage();
  }

  getStr(res: Resource): string {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) {
      return '';
    }
    return ctx.resourceManager.getStringSync(res);
  }

  /** 统计目录内文件总大小（MB），目录不存在按 0 计；逐文件打诊断日志 */
  dirSizeMb(dir: string): number {
    let sum = 0;
    let files: string[] = [];
    const label = dir.split('/').pop() ?? dir;
    try {
      files = fs.listFileSync(dir);
    } catch (e) {
      AppState.log(logStr($r('app.string.log_storage_unreadable'), label));
      return 0;
    }
    for (const f of files) {
      try {
        const st = fs.statSync(`${dir}/${f}`);
        sum += st.size;
        AppState.log(`[storage] ${label}/${f} ${Math.round(st.size / 1024 / 1024 * 10) / 10}MB`);
      } catch (e) {
        // 单个文件读取失败忽略
      }
    }
    return Math.round(sum / 1024 / 1024 * 10) / 10;
  }

  /** 重新统计占用 */
  refreshStorage(): void {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) {
      return;
    }
    this.zipsSizeMb = this.dirSizeMb(`${ctx.filesDir}/zips`);
    this.modelsSizeMb = this.dirSizeMb(`${ctx.filesDir}/models`);
    this.extractedSizeMb = this.dirSizeMb(`${ctx.filesDir}/extracted`);
    this.listenedSizeMb = this.dirSizeMb(`${ctx.cacheDir}/wav`);
    this.zipEntries = this.listZipEntries(ctx);
  }

  /** 列出每个分卷文件（名字 + 大小） */
  private listZipEntries(ctx: common.UIAbilityContext): ZipEntryInfo[] {
    const out: ZipEntryInfo[] = [];
    try {
      const names: string[] = fs.listFileSync(`${ctx.filesDir}/zips`);
      for (const n of names) {
        let sizeMb = 0;
        try {
          sizeMb = Math.round(fs.statSync(`${ctx.filesDir}/zips/${n}`).size / 1024 / 1024 * 10) / 10;
        } catch (e) {
          // 单个文件读取失败忽略
        }
        out.push(new ZipEntryInfo(n, sizeMb));
      }
    } catch (e) {
      // 目录不存在
    }
    return out;
  }

  /** 删除单个分卷文件并同步清理入库条目 */
  cleanZipFile(name: string): void {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) return;
    try {
      fs.unlinkSync(`${ctx.filesDir}/zips/${name}`);
    } catch (e) {
      // 文件可能已不存在
    }
    try {
      AppState.db.deleteByRoot(name);
    } catch (e) {
      // 数据库未就绪等
    }
    this.refreshStorage();
  }

  /** 可选识别语言（Whisper 语言代码） */
  getLangOptions(): SelectOption[] {
    const keys: Resource[] = [$r('app.string.lang_auto'), $r('app.string.lang_zh'),
      $r('app.string.lang_en'), $r('app.string.lang_ja')];
    const opts: SelectOption[] = [];
    for (const k of keys) {
      const o: SelectOption = { value: this.getStr(k) };
      opts.push(o);
    }
    return opts;
  }

  langIndex(): number {
    const i = LANG_CODES.indexOf(this.whisperLang);
    return i >= 0 ? i : 0;
  }

  langLabel(code: string): Resource {
    const i = LANG_CODES.indexOf(code);
    if (i === 1) {
      return $r('app.string.lang_zh');
    }
    if (i === 2) {
      return $r('app.string.lang_en');
    }
    if (i === 3) {
      return $r('app.string.lang_ja');
    }
    return $r('app.string.lang_auto');
  }

  /** 清理目录下全部文件，返回删除数量 */
  private cleanDir(dir: string): number {
    let files: string[] = [];
    try {
      files = fs.listFileSync(dir);
    } catch (e) {
      return 0;
    }
    let removed = 0;
    for (const f of files) {
      try {
        fs.unlinkSync(`${dir}/${f}`);
        removed++;
      } catch (e) {
        // 单个文件删除失败忽略
      }
    }
    return removed;
  }

  /** 清理指定类别（zips / models / extracted）并刷新统计 */
  cleanKind(kind: string): void {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) {
      return;
    }
    let removed = 0;
    if (kind === 'zips') {
      removed = this.cleanDir(`${ctx.filesDir}/zips`);
    } else if (kind === 'models') {
      removed = this.cleanDir(`${ctx.filesDir}/models`);
    } else if (kind === 'extracted') {
      removed = this.cleanDir(`${ctx.filesDir}/extracted`);
    } else if (kind === 'listened') {
      removed = this.cleanDir(`${ctx.cacheDir}/wav`);
    }
    this.refreshStorage();
    AppState.log(`[storage] cleared ${kind}: ${removed}`);
  }

  /** 全部删除 */
  cleanAll(): void {
    this.cleanKind('zips');
    this.cleanKind('models');
    this.cleanKind('extracted');
  }

  /** 清理确认弹窗 */
  private confirmClean(message: ResourceStr, action: () => void): void {
    AlertDialog.show({
      title: this.getStr($r('app.string.storage_confirm_title')),
      message: message,
      primaryButton: {
        value: this.getStr($r('app.string.cancel')),
        action: () => {}
      },
      secondaryButton: {
        value: this.getStr($r('app.string.storage_confirm_ok')),
        fontColor: $r('app.color.error_red'),
        action: action
      }
    });
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Text($r('app.string.player_bar_style')).fontSize(17).fontWeight(FontWeight.Medium)
        TabSegmentButtonV2({
          items: new SegmentButtonV2Items([
            new SegmentButtonV2Item({ text: $r('app.string.player_mode_minibar') }),
            new SegmentButtonV2Item({ text: $r('app.string.player_mode_classic') })
          ]),
          selectedIndex: this.playerBarMode === 'classic' ? 1 : 0,
          $selectedIndex: (index: number): void => {
            const mode = index === 1 ? 'classic' : 'miniBar';
            if (mode !== this.playerBarMode) {
              this.playerBarMode = mode;
              AppState.savePlayerBarMode(mode);
            }
          }
        })
        .width('100%')
        Text($r('app.string.player_mode_desc'))
          .fontSize(12).fontColor($r('app.color.text_secondary'))

        Text($r('app.string.preset_title')).fontSize(17).fontWeight(FontWeight.Medium)
        Text($r('app.string.preset_hint'))
          .fontSize(13).fontColor($r('app.color.text_secondary'))
        ForEach(PRESETS, (p: ClassifierPreset) => {
          Row({ space: 12 }) {
            Radio({ value: p.id, group: 'preset' })
              .checked(this.presetId === p.id)
              .onChange((selected: boolean) => {
                if (selected) {
                  this.presetId = p.id;
                  AppState.savePreset(p.id);
                }
              })
              .width(20).height(20)
            Column({ space: 2 }) {
              Text(p.nameRes).fontSize(15)
              Text(p.describeRes).fontSize(12).fontColor($r('app.color.text_secondary'))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .padding(10)
          .borderRadius(10)
          .backgroundColor($r('app.color.page_background'))
        }, (p: ClassifierPreset) => p.id)

        Text($r('app.string.settings_pairing')).fontSize(17).fontWeight(FontWeight.Medium).margin({ top: 16 })
        Text($r('app.string.settings_pairing_desc'))
          .fontSize(13).fontColor($r('app.color.text_secondary'))

        Text($r('app.string.settings_exchange')).fontSize(17).fontWeight(FontWeight.Medium).margin({ top: 16 })
        Text($r('app.string.settings_exchange_desc'))
          .fontSize(13).fontColor($r('app.color.text_secondary'))

        Text($r('app.string.settings_server')).fontSize(17).fontWeight(FontWeight.Medium).margin({ top: 16 })
        Text($r('app.string.settings_server_hint'))
          .fontSize(13).fontColor($r('app.color.text_secondary'))
        TextInput({ placeholder: DEFAULT_SERVER_BASE, text: this.serverBase === DEFAULT_SERVER_BASE ? '' : this.serverBase })
          .onChange((v: string) => {
            AppState.saveServerBase(v);
          })
        Button($r('app.string.settings_server_reset'))
          .width('100%')
          .onClick(() => {
            this.serverBase = DEFAULT_SERVER_BASE;
            AppState.saveServerBase(DEFAULT_SERVER_BASE);
          })

        Text($r('app.string.storage_title')).fontSize(17).fontWeight(FontWeight.Medium).margin({ top: 16 })

        Row({ space: 8 }) {
          Text($r('app.string.storage_zips')).fontSize(14).layoutWeight(1)
          Text(`${this.zipsSizeMb}MB`).fontSize(14).fontColor($r('app.color.text_secondary'))
          Button($r('app.string.clean_zips_btn'))
            .fontSize(12)
            .fontColor($r('app.color.error_red'))
            .backgroundColor($r('app.color.card_background'))
            .border({ width: 1, color: $r('app.color.error_red') })
            .padding({ left: 10, right: 10 })
            .height(26)
            .enabled(this.zipsSizeMb > 0 && !this.cleaning)
            .onClick(() => {
              this.confirmClean(this.getStr($r('app.string.storage_confirm_msg')), () => {
                this.cleanKind('zips');
              });
            })
        }
        .width('100%')

        ForEach(this.zipEntries, (z: ZipEntryInfo) => {
          Row({ space: 8 }) {
            Text(z.name)
              .fontSize(13)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.MARQUEE })
              .layoutWeight(1)
              .padding({ left: 16 })
            Text(`${z.sizeMb}MB`).fontSize(13).fontColor($r('app.color.text_secondary'))
            Button() {
              SymbolGlyph($r('sys.symbol.trash')).fontSize(14).fontColor([$r('app.color.error_red')])
            }
              .type(ButtonType.Circle)
              .width(26)
              .height(26)
              .backgroundColor($r('app.color.card_background'))
              .border({ width: 1, color: $r('app.color.error_red') })
              .onClick(() => {
                this.confirmClean(z.name, () => {
                  this.cleanZipFile(z.name);
                });
              })
          }
          .width('100%')
        }, (z: ZipEntryInfo) => z.name)

        Row({ space: 8 }) {
          Text($r('app.string.storage_models')).fontSize(14).layoutWeight(1)
          Text(`${this.modelsSizeMb}MB`).fontSize(14).fontColor($r('app.color.text_secondary'))
          Button($r('app.string.clean_models_btn'))
            .fontSize(12)
            .fontColor($r('app.color.error_red'))
            .backgroundColor($r('app.color.card_background'))
            .border({ width: 1, color: $r('app.color.error_red') })
            .padding({ left: 10, right: 10 })
            .height(26)
            .enabled(this.modelsSizeMb > 0 && !this.cleaning)
            .onClick(() => {
              this.confirmClean(this.getStr($r('app.string.storage_confirm_msg')), () => {
                this.cleanKind('models');
              });
            })
        }
        .width('100%')

        Row({ space: 8 }) {
          Text($r('app.string.storage_listened')).fontSize(14).layoutWeight(1)
          Text(`${this.listenedSizeMb}MB`).fontSize(14).fontColor($r('app.color.text_secondary'))
          Button($r('app.string.clean_listened_btn'))
            .fontSize(12)
            .fontColor($r('app.color.error_red'))
            .backgroundColor($r('app.color.card_background'))
            .border({ width: 1, color: $r('app.color.error_red') })
            .padding({ left: 10, right: 10 })
            .height(26)
            .enabled(this.listenedSizeMb > 0 && !this.cleaning)
            .onClick(() => {
              this.confirmClean(this.getStr($r('app.string.storage_confirm_msg')), () => {
                this.cleanKind('listened');
              });
            })
        }
        .width('100%')

        Row({ space: 8 }) {
          Text($r('app.string.storage_extracted')).fontSize(14).layoutWeight(1)
          Text(`${this.extractedSizeMb}MB`).fontSize(14).fontColor($r('app.color.text_secondary'))
          Button($r('app.string.clean_extracted_btn'))
            .fontSize(12)
            .fontColor($r('app.color.error_red'))
            .backgroundColor($r('app.color.card_background'))
            .border({ width: 1, color: $r('app.color.error_red') })
            .padding({ left: 10, right: 10 })
            .height(26)
            .enabled(this.extractedSizeMb > 0 && !this.cleaning)
            .onClick(() => {
              this.confirmClean(this.getStr($r('app.string.storage_confirm_msg')), () => {
                this.cleanKind('extracted');
              });
            })
        }
        .width('100%')

        Button(this.cleaning ? $r('app.string.parts_processing') : $r('app.string.storage_clean_all'))
          .width('100%')
          .fontColor($r('app.color.error_red'))
          .backgroundColor($r('app.color.card_background'))
          .border({ width: 1, color: $r('app.color.error_red') })
          .enabled((this.zipsSizeMb > 0 || this.modelsSizeMb > 0 || this.extractedSizeMb > 0) && !this.cleaning)
          .onClick(() => {
            this.confirmClean(this.getStr($r('app.string.storage_confirm_msg')), () => {
              this.cleanAll();
            });
          })

        Text($r('app.string.storage_clean_note'))
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))

        Text($r('app.string.settings_recognition')).fontSize(17).fontWeight(FontWeight.Medium).margin({ top: 16 })
        Text($r('app.string.settings_recognition_hint'))
          .fontSize(13).fontColor($r('app.color.text_secondary'))

        Select(this.getLangOptions())
          .selected(this.langIndex())
          .value(this.getStr(this.langLabel(this.whisperLang)))
          .onSelect((index: number) => {
            this.whisperLang = LANG_CODES[index];
            AppState.saveWhisperLang(this.whisperLang);
          })

        Text($r('app.string.skip_threshold_label')).fontSize(14).margin({ top: 8 })
        TextInput({ text: this.skipThresholdSec.toString() })
          .onChange((v: string) => {
            const n = parseFloat(v);
            if (!Number.isNaN(n) && n >= 0) {
              this.skipThresholdSec = n;
              AppState.saveSkipThreshold(n);
            }
          })
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding({ left: 16, right: 16, top: 8, bottom: 24 })
    }
    .scrollBar(BarState.Off)
    .width('100%')
    .height(620)
  }
}
