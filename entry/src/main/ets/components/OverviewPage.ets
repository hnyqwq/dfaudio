import { AppState } from '../services/AppState';
import { ZipImporter } from '../services/ZipImporter';
import { Scanner } from '../core/services/Scanner';
import { RemoteCatalog, RemoteItem, SERVER_BASE } from '../services/RemoteCatalog';
import { TranscriptImporter } from '../services/TranscriptImporter';
import { TranscriptFile, TranscriptImportPlan } from '../core/services/TranscriptTransfer';
import { common } from '@kit.AbilityKit';

@Component
export struct OverviewPage {
  scroller: Scroller = new Scroller();
  @StorageProp('topRectHeight') topRectPx: number = 0;
  @State total: number = 0;
  @State done: number = 0;
  @State statsLine: string = '';
  @StorageLink('logText') logText: string = '暂无日志';
  @State scanning: boolean = false;
  @State remoteZips: RemoteItem[] = [];
  @State zipsChecked: boolean = false;
  @State zipStatus: string = '';
  @State zipSource: string = 'server'; // 'local' | 'server'
  @State pendingParts: RemoteItem[] = [];
  @State downloadPct: number = -1;
  @State remoteParts: RemoteItem[] = [];
  @State partsChecked: boolean = false;
  @State partsStatus: string = '';
  @State partsProgress: number = -1;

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

  async aboutToAppear() {
    await this.refresh();
  }

  async refresh() {
    if (!AppState.ready) return;
    const counts = await AppState.db.totalCounts();
    this.total = counts[0];
    this.done = counts[1];
    this.statsLine = AppState.lastStats;
  }

  /** 检测服务器上的示例与分卷压缩包（合并为一个下拉清单） */
  async checkServerZips(): Promise<void> {
    this.zipStatus = this.getStr($r('app.string.checking'));
    const samples = await RemoteCatalog.checkZips();
    const parts = await RemoteCatalog.checkZipParts();
    this.remoteZips = samples.concat(parts);
    this.zipsChecked = true;
    this.zipStatus = '';
    this.refresh();
  }

  getZipOptions(): SelectOption[] {
    const opts: SelectOption[] = [];
    for (const z of this.remoteZips) {
      const o: SelectOption = { value: z.name };
      opts.push(o);
    }
    return opts;
  }

  getSourceOptions(): SelectOption[] {
    const opts: SelectOption[] = [];
    const local: SelectOption = { value: this.getStr($r('app.string.source_local')) };
    const server: SelectOption = { value: this.getStr($r('app.string.source_server')) };
    opts.push(local);
    opts.push(server);
    return opts;
  }

  /** 下拉选中：攒入待下载列表（已存在的不重复加） */
  addPending(item: RemoteItem): void {
    const exists = this.pendingParts.some(p => p.url === item.url);
    if (!exists) {
      const next = this.pendingParts.concat(item);
      this.pendingParts = next;
    }
  }

  /** 开始下载：顺序下载列表中的每一项并扫描入库 */
  async downloadPending(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined || this.pendingParts.length === 0) return;
    this.scanning = true;
    try {
      const presetId = AppStorage.get<string>('presetId') ?? 'df';
      const scanner = new Scanner(AppState.db, presetId);
      let i = 0;
      for (const item of this.pendingParts) {
        i++;
        this.partsStatus = this.getStrFmt($r('app.string.part_status'), i, this.pendingParts.length, item.name);
        let zipPath = '';
        try {
          zipPath = await RemoteCatalog.download(ctx, item.url, `${ctx.filesDir}/zips`, item.name,
            (received: number, total: number) => {
              if (total > 0) {
                this.downloadPct = Math.floor(received * 100 / total);
              }
            });
        } catch (e) {
          AppState.log(`[分卷] 下载失败，跳过: ${item.name}`);
          continue;
        }
        await ZipImporter.scanZipPath(ctx, zipPath, scanner);
      }
      this.partsStatus = this.getStr($r('app.string.parts_done'));
      await this.refresh();
    } catch (e) {
      this.partsStatus = this.getStr($r('app.string.parts_failed'));
      AppState.log(`[parts] ${String(e)}`);
    } finally {
      this.partsProgress = -1;
      this.downloadPct = -1;
      this.scanning = false;
    }
  }

  /** 下载示例压缩包到沙箱并直接走 zip 导入（扫描/配对/分类） */
  async downloadZip(item: RemoteItem): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) return;
    this.scanning = true;
    this.zipStatus = this.getStrFmt($r('app.string.download_status'), 0);
    this.downloadPct = 0;
    try {
      const dest = await RemoteCatalog.download(ctx, item.url, `${ctx.filesDir}/zips`, item.name,
        (received: number, total: number) => {
          if (total > 0) {
            this.downloadPct = Math.floor(received * 100 / total);
            this.zipStatus = this.getStrFmt($r('app.string.download_status'), this.downloadPct);
          }
        });
      AppState.log(`[zip] ${dest}`);
      const presetId = AppStorage.get<string>('presetId') ?? 'df';
      const scanner = new Scanner(AppState.db, presetId);
      await ZipImporter.importOne(ctx, dest, scanner);
      this.zipStatus = '';
      await this.refresh();
    } catch (e) {
      this.zipStatus = this.getStr($r('app.string.download_failed'));
      AppState.log(`[zip] ${String(e)}`);
    } finally {
      this.downloadPct = -1;
      this.scanning = false;
    }
  }

  /** 检测服务器上的分卷压缩包：可用才显示，否则「暂无可用示例压缩包」 */
  async checkRemoteParts(): Promise<void> {
    this.partsStatus = this.getStr($r('app.string.checking'));
    this.remoteParts = await RemoteCatalog.checkZipParts();
    this.partsChecked = true;
    this.partsStatus = '';
    this.refresh();
  }

  /** 一键：顺序下载全部分卷并逐卷扫描入库（跨卷按 FileName+Size 自动去重） */
  async downloadAllParts(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) return;
    this.scanning = true;
    try {
      const presetId = AppStorage.get<string>('presetId') ?? 'df';
      const stats = await ZipImporter.importParts(ctx, this.remoteParts, presetId,
        (partIndex: number, total: number, phase: string) => {
          this.partsStatus = this.getStrFmt($r('app.string.part_status'), partIndex, total, phase);
        },
        (received: number, total: number) => {
          if (total > 0) {
            this.partsProgress = Math.floor(received * 100 / total);
            this.downloadPct = this.partsProgress;
            this.partsStatus = this.getStrFmt($r('app.string.download_status'), this.partsProgress);
          }
        });
      this.partsStatus = stats !== null
        ? this.getStr($r('app.string.parts_done'))
        : this.getStr($r('app.string.parts_none'));
      await this.refresh();
    } catch (e) {
      this.partsStatus = this.getStr($r('app.string.parts_failed'));
      AppState.log(`[parts] ${String(e)}`);
    } finally {
      this.partsProgress = -1;
      this.scanning = false;
    }
  }

  /** 手动导入识别结果 JSON：选择器 -> 解析 -> 预演 -> 确认弹窗 -> 写库 */
  async importTranscripts(): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) return;
    this.scanning = true;
    let picked: [TranscriptFile, TranscriptImportPlan] | null = null;
    try {
      picked = await TranscriptImporter.pickAndPlan(ctx);
    } finally {
      this.scanning = false;
      await this.refresh();
    }
    if (picked === null) return;
    const file = picked[0];
    const plan = picked[1];
    if (plan.willChange === 0 && plan.matched === 0) return;
    const ctxTitle = this.getStr($r('app.string.confirm_import_title'));
    const ctxMsg = `${plan.describe()}\n${this.getStr($r('app.string.confirm_import_msg'))}`;
    const cancelText = this.getStr($r('app.string.cancel'));
    const writeText = this.getStr($r('app.string.confirm_write'));
    AlertDialog.show({
      title: ctxTitle,
      message: ctxMsg,
      primaryButton: {
        value: cancelText,
        action: () => {}
      },
      secondaryButton: {
        value: writeText,
        fontColor: '#0071E3',
        action: () => {
          TranscriptImporter.apply(ctx, file).then(() => {
            this.refresh();
          });
        }
      }
    });
  }

  build() {
    Scroll(this.scroller) {
      Column({ space: 16 }) {
        // 统计卡
        Column({ space: 8 }) {
          Row() {
            Column() {
              Text(`${this.total}`).fontSize(44).fontWeight(FontWeight.Bold)
              Text($r('app.string.stat_imported')).fontSize(14).fontColor('#6E6E73')
            }.alignItems(HorizontalAlign.Start)
            Column() {
              Text(`${this.done}`).fontSize(44).fontWeight(FontWeight.Bold)
              Text($r('app.string.stat_recognized')).fontSize(14).fontColor('#6E6E73')
            }.alignItems(HorizontalAlign.Start).margin({ left: 40 })
            Blank()
          }.width('100%')
          if (this.statsLine.length > 0) {
            Text(this.statsLine).fontSize(12).fontColor('#6E6E73')
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor('#F5F5F7')

        // 导入卡
        Column({ space: 4 }) {
          Text($r('app.string.import_title')).fontSize(17).fontWeight(FontWeight.Medium)
          this.menuRow($r('sys.symbol.square_and_arrow_down'), $r('app.string.import_zip'),
            $r('app.string.import_zip_desc'), async () => {
            this.scanning = true;
            try {
              const ctx = AppStorage.get<common.UIAbilityContext>('context');
              if (ctx !== undefined) {
                await ZipImporter.pickAndImport(ctx);
                await this.refresh();
              }
            } finally {
              this.scanning = false;
            }
          })
          this.menuRow($r('sys.symbol.doc_text'), $r('app.string.import_transcripts'),
            $r('app.string.import_transcripts_desc'), () => {
            this.importTranscripts();
          })
          this.menuRow($r('sys.symbol.magnifyingglass'), $r('app.string.full_scan'),
            $r('app.string.full_scan_desc'), async () => {
            this.scanning = true;
            try {
              const ctx = AppStorage.get<common.UIAbilityContext>('context');
              if (ctx !== undefined) {
                await AppState.scanSandbox(ctx);
                await this.refresh();
              }
            } finally {
              this.scanning = false;
            }
          })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(8)
        .borderRadius(16)
        .backgroundColor('#F5F5F7')

        // 示例压缩包卡：来源（本地/服务器）→ 选择下拉 → 下载导入
        Column({ space: 12 }) {
          Text($r('app.string.sample_zips_title')).fontSize(17).fontWeight(FontWeight.Medium)
          Select(this.getSourceOptions())
            .selected(this.zipSource === 'local' ? 0 : 1)
            .value(this.zipSource === 'local'
              ? this.getStr($r('app.string.source_local'))
              : this.getStr($r('app.string.source_server')))
            .onSelect((index: number) => {
              this.zipSource = index === 0 ? 'local' : 'server';
              this.zipsChecked = false;
            })

          if (this.zipSource === 'local') {
            Button($r('app.string.pick_zip_btn'))
              .width('100%')
              .enabled(!this.scanning)
              .onClick(async () => {
                this.scanning = true;
                try {
                  const ctx = AppStorage.get<common.UIAbilityContext>('context');
                  if (ctx !== undefined) {
                    await ZipImporter.pickAndImport(ctx);
                    await this.refresh();
                  }
                } finally {
                  this.scanning = false;
                }
              })
          } else {
            Button(this.zipsChecked ? $r('app.string.recheck') : $r('app.string.check_zips'))
              .onClick(() => {
                this.checkServerZips();
              })
            if (this.zipsChecked) {
              if (this.remoteZips.length === 0) {
                Text($r('app.string.no_sample_zips')).fontSize(13).fontColor('#B00020')
              } else {
                Select(this.getZipOptions())
                  .value(this.getStr($r('app.string.select_part')))
                  .onSelect((index: number) => {
                    this.addPending(this.remoteZips[index]);
                  })
              }
            }
            if (this.pendingParts.length > 0) {
              ForEach(this.pendingParts, (z: RemoteItem) => {
                Row({ space: 12 }) {
                  Text(z.name).fontSize(14).layoutWeight(1)
                  Button($r('app.string.cancel')).enabled(!this.scanning)
                    .onClick(() => {
                      this.pendingParts = this.pendingParts.filter(p => p.url !== z.url);
                    })
                }
                .width('100%')
              }, (z: RemoteItem) => z.url)
              Button(this.scanning
                ? this.getStr($r('app.string.parts_processing'))
                : `${this.getStr($r('app.string.download_all_parts'))}（${this.pendingParts.length}）`)
                .width('100%')
                .enabled(!this.scanning)
                .onClick(() => {
                  this.downloadPending();
                })
            }
            if (this.partsProgress >= 0) {
              Progress({ value: this.downloadPct, total: 100, type: ProgressType.Capsule }).width('100%')
            }
            if (this.partsStatus.length > 0) {
              Text(this.partsStatus).fontSize(13).fontColor('#0071E3')
            }
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor('#F5F5F7')

        // 日志卡
        Column({ space: 8 }) {
          Text($r('app.string.logs')).fontSize(17).fontWeight(FontWeight.Medium)
          Text(this.logText)
            .fontSize(12)
            .fontFamily('monospace')
            .fontColor('#6E6E73')
            .width('100%')
            .padding(12)
            .backgroundColor('#FFFFFF')
            .borderRadius(10)
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor('#F5F5F7')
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

  /** 菜单行：图标 + 标题 + 副标题，整行可点击，右侧箭头 */
  @Builder
  menuRow(icon: Resource, title: Resource, desc: Resource, action: () => void) {
    Row({ space: 12 }) {
      Column() {
        SymbolGlyph(icon)
          .fontSize(22)
          .fontColor(['#0071E3'])
      }
      .width(40)
      .height(40)
      .borderRadius(10)
      .backgroundColor('#E8F0FE')
      .justifyContent(FlexAlign.Center)

      Column({ space: 2 }) {
        Text(title).fontSize(15).fontWeight(FontWeight.Medium)
        Text(desc).fontSize(12).fontColor('#6E6E73')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text('›').fontSize(18).fontColor('#86868B')
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor('#FFFFFF')
    .onClick(() => action())
  }
}
