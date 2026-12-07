import { AppState } from '../services/AppState';
import { TranscriptionQueue } from '../services/TranscriptionQueue';
import { RemoteCatalog, RemoteItem } from '../services/RemoteCatalog';
import { AudioCategory, AudioItem, CATEGORY_NAME_RES } from '../core/model/AudioItem';
import { common, Want } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { picker } from '@kit.CoreFileKit';

const PRIVACY_URL = 'https://agreement-drcn.hispace.dbankcloud.cn/index.html?lang=zh&agreementId=2093979091819615488';
const MIIT_URL = 'https://beian.miit.gov.cn/';

@Component
export struct RecognizePage {
  scroller: Scroller = new Scroller();
  @StorageProp('topRectHeight') topRectPx: number = 0;
  @State modelPath: string = '';
  @State running: boolean = TranscriptionQueue.isRunning();
  @State progressText: string = '';
  @StorageLink('transcribeStatus') transcribeStatus: string = '';
  @State currentText: string = '';
  @StorageLink('logText') logText: string = '暂无日志';
  @State remoteModels: RemoteItem[] = [];
  @State checked: boolean = false;
  @State downloadPct: number = -1;
  @State downloadingUrl: string = '';
  @State downloadedNames: string[] = [];
  @State modelNames: string[] = [];
  @State zipNames: string[] = [];
  @State scopeCat: number = -1;   // -1=全部，否则 AudioCategory 值
  @State scopeZip: string = '';   // ''=全部分卷

  getStr(res: Resource): string {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) return '';
    return ctx.resourceManager.getStringSync(res);
  }

  getStrFmt(res: Resource, ...args: Array<string | number>): string {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) return '';
    let s: string = ctx.resourceManager.getStringSync(res);
    // 手动格式化 %1$d / %1$s（部分 SDK 重载不接受 Resource + 参数）
    for (let i = 0; i < args.length; i++) {
      const token = `%${i + 1}$` + (typeof args[i] === 'number' ? 'd' : 's');
      s = s.split(token).join(String(args[i]));
    }
    s = s.split('%%').join('%');
    return s;
  }

  aboutToAppear(): void {
    this.refreshModel();
  }

  /** 检测服务器在线模型：可用才显示，否则「暂无可用模型」 */
  async checkRemote(): Promise<void> {
    const items = await RemoteCatalog.checkModels();
    this.remoteModels = items;
    this.checked = true;
  }

  async downloadModel(item: RemoteItem): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) return;
    this.downloadingUrl = item.url;
    this.downloadPct = 0;
    try {
      const dest = await RemoteCatalog.download(ctx, item.url, `${ctx.filesDir}/models`, item.name,
        (received: number, total: number) => {
          if (total > 0) this.downloadPct = Math.floor(received * 100 / total);
        });
      AppState.log(`[recognize] ${dest}`);
      await this.refreshModel();
    } catch (e) {
      AppState.log(`[recognize] download failed: ${String(e)}`);
    } finally {
      this.downloadPct = -1;
      this.downloadingUrl = '';
    }
  }

  /** 识别范围下拉选项：全部 + 语音/音乐 */
  catOptions(): SelectOption[] {
    const res = getContext(this).resourceManager;
    return [
      { value: res.getStringSync($r('app.string.scope_all_cat')) } as SelectOption,
      { value: res.getStringSync($r('app.string.scope_cat_fmt'), res.getStringSync(CATEGORY_NAME_RES[AudioCategory.Voice])) } as SelectOption,
      { value: res.getStringSync($r('app.string.scope_cat_fmt'), res.getStringSync(CATEGORY_NAME_RES[AudioCategory.Music])) } as SelectOption
    ];
  }

  /** 压缩包范围下拉选项：全部 + 各分卷名 */
  zipOptions(): SelectOption[] {
    const res = getContext(this).resourceManager;
    return [
      { value: res.getStringSync($r('app.string.scope_all_zip')) } as SelectOption,
      ...this.zipNames.map((n: string) => { return { value: n } as SelectOption; })
    ];
  }

  /** 类别名的本地化文案 */
  catName(cat: number): string {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (cat < 0 || cat >= CATEGORY_NAME_RES.length) {
      return ctx?.resourceManager.getStringSync($r('app.string.cat_all')) ?? '';
    }
    return ctx?.resourceManager.getStringSync(CATEGORY_NAME_RES[cat]) ?? '';
  }

  /** 模型下拉选项：全部已下载模型 */
  modelOptions(): SelectOption[] {
    return this.modelNames.map((m: string) => { return { value: m.split('/').pop() ?? m } as SelectOption; });
  }

  async refreshModel(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) return;
    const models = await TranscriptionQueue.findModels(ctx);
    // 记录已下载模型的文件名，用于隐藏在线模型列表里的下载按钮
    this.downloadedNames = models.map((m: string) => m.split('/').pop() ?? '');
    // 模型下拉数据源（models > 1 时才渲染下拉）
    this.modelNames = models;
    // 已落盘分卷名单：识别范围选择用
    try {
      const zipDir = `${ctx.filesDir}/zips`;
      this.zipNames = fs.accessSync(zipDir) ? await fs.listFile(zipDir) : [];
    } catch (e) {
      this.zipNames = [];
    }
    if (models.length === 0) {
      this.modelPath = '';
      AppState.log('[recognize] no .bin model in files/models/');
    } else if (this.modelPath.length > 0 && models.includes(this.modelPath)) {
      // 保留用户已选模型（下拉选择后仍有效）
    } else {
      this.modelPath = models[0];
    }
    // 单条识别入口：分区页左滑"识别"用
    AppStorage.setOrCreate('recModelPath', this.modelPath);
  }

  /** 手动导入模型：文件选择器选 .bin -> 拷入 files/models -> 刷新 */
  async importModel(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) return;
    const docPicker = new picker.DocumentViewPicker();
    const opts = new picker.DocumentSelectOptions();
    opts.fileSuffixFilters = ['.bin'];
    opts.maxSelectNumber = 1;
    const uris: string[] = await docPicker.select(opts);
    if (uris.length === 0) return;

    const modelsDir = `${ctx.filesDir}/models`;
    try {
      if (!fs.accessSync(modelsDir)) {
        fs.mkdirSync(modelsDir);
      }
    } catch (e) {
      // 目录已存在
    }
    const srcName = uris[0].split('/').pop() ?? 'ggml-model.bin';
    const dest = `${modelsDir}/${srcName}`;
    try {
      fs.copyFileSync(uris[0], dest);
      AppState.log(`[recognize] model imported: ${dest} (${Math.round(fs.statSync(dest).size / 1048576)}MB)`);
    } catch (e) {
      AppState.log(`[recognize] model import failed: ${String(e)}`);
    }
    await this.refreshModel();
  }

  build() {
    Scroll(this.scroller) {
      Column({ space: 16 }) {
        // 模型卡
        Column({ space: 12 }) {
          Text($r('app.string.model_title')).fontSize(17).fontWeight(FontWeight.Medium)
          Text(this.modelPath.length > 0 ? this.modelPath : $r('app.string.model_not_found'))
            .fontSize(13)
            .fontColor(this.modelPath.length > 0 ? $r('app.color.text_primary') : $r('app.color.text_secondary'))
            .maxLines(3)
          if (this.modelNames.length > 1) {
            Select(this.modelOptions())
            .selected(this.modelNames.indexOf(this.modelPath))
            .value(getContext(this).resourceManager.getStringSync($r('app.string.model_select_value'), this.modelPath.split('/').pop() ?? ''))
            .fontColor($r('app.color.text_primary'))
            .width('100%')
            .onSelect((index: number) => {
              this.modelPath = this.modelNames[index] ?? this.modelPath;
              AppStorage.setOrCreate('recModelPath', this.modelPath);
              AppState.log(`[recognize] model switched: ${this.modelPath}`);
            })
          }
          this.menuRow($r('sys.symbol.square_and_arrow_down'), $r('app.string.import_model_btn'),
            $r('app.string.import_model_desc'), async () => {
            await this.importModel();
          })
          this.menuRow($r('sys.symbol.arrow_counterclockwise'), $r('app.string.reset_empty_btn'),
            $r('app.string.reset_empty_desc'), async () => {
            await TranscriptionQueue.resetEmpty();
          })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.page_background'))

        // 在线模型卡
        Column({ space: 12 }) {
          Text($r('app.string.online_models_card')).fontSize(17).fontWeight(FontWeight.Medium)
          this.menuRow($r('sys.symbol.magnifyingglass'), $r('app.string.check_models'),
            this.getStr($r('app.string.server_hint')), () => {
            this.checkRemote();
          })
          if (this.checked) {
            if (this.remoteModels.length === 0) {
              Text($r('app.string.no_models')).fontSize(13).fontColor($r('app.color.error_red'))
            } else {
              ForEach(this.remoteModels, (m: RemoteItem) => {
                Row({ space: 12 }) {
                  Column({ space: 2 }) {
                    Text(m.name).fontSize(14)
                    if (m.descRes !== null) {
                      Text(m.descRes).fontSize(12).fontColor($r('app.color.text_secondary'))
                    }
                    if (m.sizeMb > 0) {
                      Text(this.getStrFmt($r('app.string.model_size_fmt'), m.sizeMb))
                        .fontSize(12).fontColor($r('app.color.text_secondary'))
                    }
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  if (this.downloadedNames.includes(m.name)) {
                    Text($r('app.string.downloaded'))
                      .fontSize(13)
                      .fontColor($r('app.color.ok'))
                  } else {
                    Button(this.downloadingUrl === m.url
                      ? this.getStrFmt($r('app.string.download_progress'), this.downloadPct)
                      : $r('app.string.download'))
                      .enabled(this.downloadingUrl !== m.url)
                      .onClick(() => {
                        this.downloadModel(m);
                      })
                  }
                }
                .width('100%')
                .padding(10)
                .borderRadius(10)
                .backgroundColor($r('app.color.card_background'))
              }, (m: RemoteItem) => m.url)
            }
          }
          if (this.downloadPct >= 0) {
            Progress({ value: this.downloadPct, total: 100, type: ProgressType.Capsule }).width('100%')
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.page_background'))

        // 识别操作卡
        Column({ space: 12 }) {
          Text($r('app.string.recognize_title')).fontSize(17).fontWeight(FontWeight.Medium)
          // 识别范围：类别 + 压缩包
          Row({ space: 8 }) {
            Select(this.catOptions())
            .selected(this.scopeCat === -1 ? 0 : this.scopeCat + 1)
            .value(this.scopeCat === -1 ? getContext(this).resourceManager.getStringSync($r('app.string.scope_all_cat')) : getContext(this).resourceManager.getStringSync($r('app.string.scope_cat_fmt'), this.catName(this.scopeCat)))
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
            .onSelect((index: number) => {
              this.scopeCat = index === 0 ? -1 : index - 1;
              AppStorage.setOrCreate('recScopeCat', this.scopeCat);
            })
            Select(this.zipOptions())
            .selected(this.scopeZip === '' ? 0 : this.zipNames.indexOf(this.scopeZip) + 1)
            .value(this.scopeZip === '' ? getContext(this).resourceManager.getStringSync($r('app.string.scope_all_zip')) : this.scopeZip)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
            .onSelect((index: number) => {
              this.scopeZip = index === 0 ? '' : (this.zipNames[index - 1] ?? '');
              AppStorage.setOrCreate('recScopeZip', this.scopeZip);
            })
          }
          .width('100%')
          Button(this.running ? $r('app.string.stop_recognize') : $r('app.string.start_recognize'))
            .enabled(this.modelPath.length > 0)
            .onClick(() => {
              if (TranscriptionQueue.isRunning()) {
                TranscriptionQueue.stop();
                this.running = false;
              } else {
                const ctx = AppStorage.get<common.UIAbilityContext>('context');
                if (ctx === undefined) return;
                this.running = true;
                TranscriptionQueue.start(ctx, this.modelPath,
                  (done: number, remain: number, current: string, text: string) => {
                    this.progressText = this.getStrFmt($r('app.string.progress_fmt'), done, remain);
                    if (current.length > 0) {
                      this.currentText = `${current}\n${text}`;
                    }
                  }).then(() => {
                  this.running = false;
                });
              }
            })
          if (this.progressText.length > 0) {
            Text(this.progressText).fontSize(14).fontColor($r('app.color.accent_blue'))
          }
          if (this.transcribeStatus.length > 0) {
            Text(this.transcribeStatus).fontSize(13).fontColor($r('app.color.text_secondary'))
          }
          if (this.currentText.length > 0) {
            Text(this.currentText)
              .fontSize(13)
              .fontColor($r('app.color.text_primary'))
              .maxLines(6)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .padding(12)
              .backgroundColor($r('app.color.card_background'))
              .borderRadius(10)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.page_background'))

        // 识别策略卡
        Column({ space: 8 }) {
          Text($r('app.string.policy_title')).fontSize(17).fontWeight(FontWeight.Medium)
          Text($r('app.string.policy_body'))
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.page_background'))

        // 日志卡
        Column({ space: 8 }) {
          Text($r('app.string.logs')).fontSize(17).fontWeight(FontWeight.Medium)
          Scroll() {
            Text(this.logText)
              .fontSize(12)
              .fontFamily('monospace')
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
              .padding(12)
          }
          .width('100%')
          .height(320)
          .align(Alignment.Bottom)
          .scrollBar(BarState.Auto)
          .backgroundColor($r('app.color.card_background'))
          .borderRadius(10)
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.page_background'))

        // 开源信息卡
        Column({ space: 6 }) {
          Row({ space: 6 }) {
            Text($r('app.string.opensource_repo_label'))
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
            Text('GitHub')
              .fontSize(12)
              .fontColor($r('app.color.accent_blue'))
              .onClick(() => {
                this.openUrl('https://github.com/hnyqwq/dfaudio');
              })
            Text('|').fontSize(12).fontColor($r('app.color.divider'))
            Text('Gitee')
              .fontSize(12)
              .fontColor($r('app.color.accent_blue'))
              .onClick(() => {
                this.openUrl('https://gitee.com/hnyqwq/dfaudio');
              })
            Text('|').fontSize(12).fontColor($r('app.color.divider'))
            Text('GitCode')
              .fontSize(12)
              .fontColor($r('app.color.accent_blue'))
              .onClick(() => {
                this.openUrl('https://gitcode.com/hnyqwq/dfaudio');
              })
          }
          .width('100%')

          Row({ space: 6 }) {
            Text($r('app.string.opensource_orig_label'))
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
            Text('pufferpan/DFAudioStudio')
              .fontSize(12)
              .fontColor($r('app.color.accent_blue'))
              .onClick(() => {
                this.openUrl('https://github.com/pufferpan/DFAudioStudio');
              })
          }
          .width('100%')

          Text($r('app.string.opensource_mit'))
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
          Text($r('app.string.opensource_speed'))
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
          Text($r('app.string.opensource_components'))
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.page_background'))

        // 隐私协议与备案号
        Column() {
          Row() {
            Text($r('app.string.privacy_policy'))
              .fontSize(12)
              .fontColor($r('app.color.accent_blue'))
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .onClick(() => {
            this.openUrl(PRIVACY_URL);
          })

          Row() {
            Text('yylx.hnyqwq.dfaudio')
              .fontSize(11)
              .fontColor($r('app.color.text_secondary'))
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)

          Row() {
            Text('蜀ICP备2025142744号-15A')
              .fontSize(11)
              .fontColor($r('app.color.accent_blue'))
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .onClick(() => {
            this.openUrl(MIIT_URL);
          })
        }
        .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding({ left: 16, right: 16, top: 110, bottom: 120 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.Top)
  }

  /** 用系统浏览器打开链接 */
  openUrl(url: string): void {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) {
      return;
    }
    const want: Want = {
      action: 'ohos.want.action.viewData',
      uri: url,
    };
    ctx.startAbility(want);
  }

  /** 菜单行：图标 + 标题 + 副标题，整行可点击，右侧箭头 */
  @Builder
  menuRow(icon: Resource, title: Resource, desc: ResourceStr, action: () => void) {
    Row({ space: 12 }) {
      Column() {
        SymbolGlyph(icon)
          .fontSize(22)
          .fontColor([$r('app.color.accent_blue')])
      }
      .width(40)
      .height(40)
      .borderRadius(10)
      .backgroundColor($r('app.color.icon_bg'))
      .justifyContent(FlexAlign.Center)

      Column({ space: 2 }) {
        Text(title).fontSize(15).fontWeight(FontWeight.Medium)
        Text(desc).fontSize(12).fontColor($r('app.color.text_secondary'))
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text('›').fontSize(18).fontColor($r('app.color.text_secondary'))
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor($r('app.color.card_background'))
    .onClick(() => action())
  }
}
