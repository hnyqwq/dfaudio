import { AppState } from '../services/AppState';
import { ZipImporter } from '../services/ZipImporter';
import { Scanner } from '../core/services/Scanner';
import { RemoteCatalog, RemoteItem, zipCategory } from '../services/RemoteCatalog';
import { TranscriptImporter } from '../services/TranscriptImporter';
import { TranscriptFile, TranscriptImportPlan } from '../core/services/TranscriptTransfer';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';

/** 分卷分组：按 voice / music / other 归类 */
export class ZipGroupData {
  cat: string = '';
  items: RemoteItem[] = [];
}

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
  @State pendingParts: RemoteItem[] = [];
  @State partsStatus: string = '';
  @State partsProgress: number = -1;
  @State downloadPct: number = -1;
  @State zipGroups: ZipGroupData[] = [];
  @State downloadedNames: string[] = [];

  /** 刷新已下载分卷名单（files/zips 下已有文件） */
  refreshDownloaded(): void {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) return;
    try {
      const names: string[] = [];
      const items: string[] = fs.listFileSync(`${ctx.filesDir}/zips`);
      for (const n of items) {
        names.push(n);
      }
      this.downloadedNames = names;
    } catch (e) {
      this.downloadedNames = [];
    }
  }

  /** 单个包是否已下载落盘 */
  isDownloaded(item: RemoteItem): boolean {
    return this.downloadedNames.includes(item.name);
  }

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

  /** 检测服务器上的示例与分卷压缩包（按 voice / music / other 分组） */
  async checkServerZips(): Promise<void> {
    this.zipStatus = this.getStr($r('app.string.checking'));
    const samples = await RemoteCatalog.checkZips();
    const parts = await RemoteCatalog.checkZipParts();
    const all = samples.concat(parts);
    const groups: ZipGroupData[] = [];
    // 识别结果作为同类分组，排在音乐上方
    const t = await RemoteCatalog.checkTranscripts();
    if (t !== null) {
      const tg = new ZipGroupData();
      tg.cat = 'transcripts';
      tg.items = [t];
      groups.push(tg);
    }
    const cats: string[] = ['music', 'voice', 'other'];
    for (const cat of cats) {
      const items: RemoteItem[] = [];
      for (const z of all) {
        if (zipCategory(z.name) === cat) {
          items.push(z);
        }
      }
      if (items.length > 0) {
        const g = new ZipGroupData();
        g.cat = cat;
        g.items = items;
        groups.push(g);
      }
    }
    this.zipGroups = groups;
    this.zipsChecked = true;
    this.zipStatus = '';
    this.refreshDownloaded();
    this.refresh();
  }

  /** 单个包是否已选 */
  isSel(item: RemoteItem): boolean {
    return this.pendingParts.some(p => p.url === item.url);
  }

  /** 切换单个包的选中状态 */
  toggleItem(item: RemoteItem): void {
    if (this.isSel(item)) {
      this.pendingParts = this.pendingParts.filter(p => p.url !== item.url);
    } else {
      this.pendingParts = this.pendingParts.concat(item);
    }
  }

  /** 分组内是否全部已选 */
  groupAllSelected(g: ZipGroupData): boolean {
    for (const z of g.items) {
      if (!this.isSel(z)) {
        return false;
      }
    }
    return g.items.length > 0;
  }

  /** 一键全选/取消该分类下的所有分卷 */
  toggleGroup(g: ZipGroupData): void {
    if (this.groupAllSelected(g)) {
      const urls = new Set<string>();
      for (const z of g.items) {
        urls.add(z.url);
      }
      this.pendingParts = this.pendingParts.filter(p => !urls.has(p.url));
    } else {
      for (const z of g.items) {
        if (!this.isSel(z)) {
          this.pendingParts = this.pendingParts.concat(z);
        }
      }
    }
  }

  /** 分组总大小（MB） */
  groupSize(g: ZipGroupData): number {
    let sum = 0;
    for (const z of g.items) {
      sum += z.sizeMb;
    }
    return sum;
  }

  /** 已选分卷的总大小（MB） */
  pendingSizeMb(): number {
    let sum = 0;
    for (const z of this.pendingParts) {
      sum += z.sizeMb;
    }
    return sum;
  }

  /** 大小显示：统一用 MB */
  fmtSize(sizeMb: number): string {
    return `${Math.round(sizeMb)}MB`;
  }

  /** 小文件（识别结果等）自动匹配 KB/MB 显示 */
  fmtSizeAuto(sizeMb: number): string {
    if (sizeMb < 1) {
      return `${Math.round(sizeMb * 1024)}KB`;
    }
    return `${sizeMb.toFixed(1)}MB`;
  }

  /** 按分组选择大小格式：识别结果自动匹配 KB/MB，其余分卷用 MB */
  fmtSizeFor(cat: string, sizeMb: number): string {
    if (cat === 'transcripts') {
      return this.fmtSizeAuto(sizeMb);
    }
    return this.fmtSize(sizeMb);
  }

  catLabel(cat: string): Resource {
    if (cat === 'voice') {
      return $r('app.string.group_voice');
    }
    if (cat === 'music') {
      return $r('app.string.group_music');
    }
    if (cat === 'transcripts') {
      return $r('app.string.group_transcripts');
    }
    return $r('app.string.group_other');
  }

  getZipOptions(): SelectOption[] {
    const opts: SelectOption[] = [];
    for (const z of this.remoteZips) {
      const o: SelectOption = { value: z.name };
      opts.push(o);
    }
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
      let transcriptFile: TranscriptFile | null = null;
      let transcriptPlan: TranscriptImportPlan | null = null;
      for (const item of this.pendingParts) {
        i++;
        this.partsStatus = this.getStrFmt($r('app.string.part_status'), i, this.pendingParts.length, item.name);
        if (item.name === 'transcripts.json') {
          // 识别结果：小文件直接 HTTP 拉取（不走下载代理），解析预演后弹确认写库
          let path = '';
          try {
            path = await RemoteCatalog.fetchToFile(item.url, `${ctx.cacheDir}/transcripts-server.json`);
          } catch (e) {
            AppState.log(`[transcripts] 下载失败: ${String(e)}`);
            continue;
          }
          try {
            const picked = await TranscriptImporter.planFromPath(ctx, path);
            if (picked !== null) {
              transcriptFile = picked[0];
              transcriptPlan = picked[1];
            }
          } catch (e) {
            AppState.log(`[transcripts] 解析预演失败: ${String(e)}`);
          }
          continue;
        }
        let zipPath = '';
        try {
          zipPath = await RemoteCatalog.download(ctx, item.url, `${ctx.filesDir}/zips`, item.name,
            (received: number, total: number) => {
              if (total > 0) {
                this.downloadPct = Math.floor(received * 100 / total);
              }
            });
        } catch (e) {
          AppState.log(`[parts] download failed, skip: ${item.name}`);
          continue;
        }
        await ZipImporter.scanZipPath(ctx, zipPath, scanner);
      }
      this.partsStatus = this.getStr($r('app.string.parts_done'));
      this.refreshDownloaded();
      await this.refresh();
      if (transcriptFile !== null && transcriptPlan !== null) {
        // 预演成功即直接写库（不再弹确认），写完刷新，分区里立即可见
        if (transcriptPlan.willChange > 0 || transcriptPlan.matched > 0) {
          AppState.log(`[导入] 预演：${transcriptPlan.describe()}，直接写库`);
          const outcome = await TranscriptImporter.apply(ctx, transcriptFile);
          if (outcome !== null) {
            AppState.log(`[导入] 写库完成：${outcome.describe()}`);
          }
        } else {
          AppState.log(`[导入] 预演：${transcriptPlan.describe()}，无命中，跳过写库`);
        }
        await this.refresh();
      }
    } catch (e) {
      this.partsStatus = this.getStr($r('app.string.parts_failed'));
      AppState.log(`[parts] ${String(e)}`);
    } finally {
      this.partsProgress = -1;
      this.downloadPct = -1;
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
    this.confirmImport(ctx, picked[0], picked[1]);
  }

  /** 预演确认弹窗 -> 写库 */
  confirmImport(ctx: common.UIAbilityContext, file: TranscriptFile, plan: TranscriptImportPlan): void {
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
        fontColor: $r('app.color.accent_blue'),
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
        Column({ space: 12 }) {
          Row({ space: 32 }) {
            Column({ space: 2 }) {
              Text(`${this.total}`).fontSize(36).fontWeight(FontWeight.Bold)
              Text($r('app.string.stat_imported')).fontSize(13).fontColor($r('app.color.text_secondary'))
            }.alignItems(HorizontalAlign.Start)

            Column({ space: 2 }) {
              Text(`${this.done}`).fontSize(36).fontWeight(FontWeight.Bold).fontColor($r('app.color.accent_blue'))
              Text($r('app.string.stat_recognized')).fontSize(13).fontColor($r('app.color.text_secondary'))
            }.alignItems(HorizontalAlign.Start)

            Blank()

            if (this.total > 0) {
              Text(`${Math.round(this.done * 100 / this.total)}%`)
                .fontSize(28)
                .fontWeight(FontWeight.Bold)
                .fontColor($r('app.color.accent_blue'))
            }
          }
          .width('100%')

          if (this.total > 0) {
            Progress({ value: this.done, total: this.total, type: ProgressType.Capsule }).width('100%')
          }

          if (this.statsLine.length > 0) {
            Text(this.statsLine).fontSize(12).fontColor($r('app.color.text_secondary'))
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.page_background'))

        // 导入卡
        Column({ space: 12 }) {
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
        .padding(16)
        .borderRadius(16)
        .backgroundColor($r('app.color.page_background'))

        // 示例压缩包卡：检测服务器 → 分类分组（全选/单选）→ 开始下载
        Column({ space: 12 }) {
          Text($r('app.string.sample_zips_title')).fontSize(17).fontWeight(FontWeight.Medium)
          this.menuRow($r('sys.symbol.magnifyingglass'), $r('app.string.check_zips'),
            $r('app.string.sample_zips_desc'), () => {
            this.checkServerZips();
          })
          if (this.zipsChecked) {
            if (this.zipGroups.length === 0) {
              Text($r('app.string.no_sample_zips')).fontSize(13).fontColor($r('app.color.error_red'))
            } else {
              ForEach(this.zipGroups, (g: ZipGroupData) => {
                Column({ space: 8 }) {
                  Row({ space: 8 }) {
                    Text(this.catLabel(g.cat)).fontSize(15).fontWeight(FontWeight.Medium)
                    Text(`${g.items.length}`).fontSize(13).fontColor($r('app.color.text_secondary'))
                    Blank()
                    Text(this.fmtSizeFor(g.cat, this.groupSize(g))).fontSize(13).fontColor($r('app.color.text_secondary'))
                    Button(this.groupAllSelected(g) ? $r('app.string.deselect_all') : $r('app.string.select_all'))
                      .fontSize(12)
                      .height(28)
                      .padding({ left: 10, right: 10 })
                      .enabled(!this.scanning)
                      .onClick(() => {
                        this.toggleGroup(g);
                      })
                  }
                  .width('100%')

                  ForEach(g.items, (z: RemoteItem) => {
                    Row({ space: 10 }) {
                      Checkbox({ name: z.url, group: 'zipItems' })
                        .select(this.isSel(z))
                        .selectedColor($r('app.color.accent_blue'))
                        .width(20)
                        .height(20)
                      Text(z.name).fontSize(14).layoutWeight(1)
                      if (this.isDownloaded(z)) {
                        Text(this.getStr($r('app.string.downloaded')))
                          .fontSize(12)
                          .fontColor($r('app.color.accent_blue'))
                      }
                      Text(this.fmtSizeFor(g.cat, z.sizeMb)).fontSize(12).fontColor($r('app.color.text_secondary'))
                    }
                    .width('100%')
                    .onClick(() => {
                      this.toggleItem(z);
                    })
                  }, (z: RemoteItem) => z.url)
                }
                .width('100%')
                .padding(12)
                .borderRadius(12)
                .backgroundColor($r('app.color.card_background'))
              }, (g: ZipGroupData) => g.cat)
            }
          }
          if (this.pendingParts.length > 0) {
            Text(this.getStrFmt($r('app.string.selected_fmt'), this.pendingParts.length,
              this.fmtSize(this.pendingSizeMb())))
              .fontSize(13).fontColor($r('app.color.accent_blue'))
            Text(this.getStr($r('app.string.download_bg_hint')))
              .fontSize(12).fontColor($r('app.color.text_secondary'))
            Button(this.scanning
              ? this.getStr($r('app.string.parts_processing'))
              : this.getStrFmt($r('app.string.start_download_fmt'), this.pendingParts.length,
                this.fmtSize(this.pendingSizeMb())))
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
            Text(this.partsStatus).fontSize(13).fontColor($r('app.color.accent_blue'))
          }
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
