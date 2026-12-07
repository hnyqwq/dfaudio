import { AppState, logStr } from '../services/AppState';
import { PlayService } from '../services/PlayService';
import { TranscriptionQueue } from '../services/TranscriptionQueue';
import { AudioItem, CATEGORY_NAMES, CATEGORY_NAME_RES } from '../core/model/AudioItem';
import { tagStr } from '../core/indexing/Classifier';
import { BrowseFilter } from '../core/data/IndexDb';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { promptAction } from '@kit.ArkUI';

/** 分类筛选选项：-1 = 全部 */
class CatOption {
  label: string = '';
  value: number = -1;
  constructor(label: string, value: number) {
    this.label = label;
    this.value = value;
  }
}

const CAT_OPTIONS: CatOption[] = (() => {
  const all = new CatOption('全部', -1);
  const out: CatOption[] = [all];
  for (let i = 0; i < CATEGORY_NAMES.length; i++) {
    out.push(new CatOption(CATEGORY_NAMES[i], i));
  }
  return out;
})();

/** 排序维度（与 IndexDb.query 白名单对应） */
const SORT_KEYS: string[] = ['name', 'size', 'duration'];

/** 变速倍率（AVPlayer 支持档位） */
const SPEEDS: number[] = [0.75, 1.0, 1.25, 1.5, 2.0];

@Component
export struct BrowsePage {
  scroller: Scroller = new Scroller();
  @State items: AudioItem[] = [];
  @State search: string = '';
  @State loading: boolean = false;
  @State playingKey: string = '';
  @State selCategory: number = -1;
  @State subCategory: string = '';
  @State subCats: string[] = [];
  @State tagCats: string[] = [];
  @State selTag: string = '';
  @State favItems: AudioItem[] = [];
  @State availableZips: string[] = [];
  @State sortBy: string = 'name';
  @State sortDesc: boolean = false;
  @State sortIndex: number = 0;
  @State detailItem: AudioItem | null = null;
  @State detailOpen: boolean = false;
  @StorageProp('nowPlayingTitle') nowPlayingTitle: string = '';
  @StorageProp('playPos') playPos: number = 0;
  @StorageProp('playDur') playDur: number = 0;
  @StorageProp('playPaused') playPaused: boolean = false;
  @StorageProp('playLoopMode') playLoopMode: number = 0;
  @StorageProp('playSpeed') playSpeed: number = 1.0;
  @StorageProp('spatialActive') spatialActive: boolean = false;
  @StorageProp('playerBarMode') playerBarMode: string = 'miniBar';
  @StorageProp('dbReadyTick') @Watch('onDbReady') dbReadyTick: number = 0;
  @StorageProp('indexUpdatedTick') @Watch('onIndexUpdated') indexUpdatedTick: number = 0;

  aboutToAppear(): void {
    this.refreshSubCats();
    this.refreshFavorites();
    this.load();
  }

  /** 数据库就绪（补扫完成）后自动刷新列表 */
  onDbReady(): void {
    this.refreshSubCats();
    this.refreshFavorites();
    this.load();
  }

  /** 扫描/下载入库完成后自动刷新列表 */
  onIndexUpdated(): void {
    this.refreshSubCats();
    this.refreshFavorites();
    this.load();
  }

  /** 从 kv 加载已收藏条目 */
  async refreshFavorites(): Promise<void> {
    if (!AppState.ready) return;
    try {
      this.favItems = JSON.parse(await AppState.db.getKv('favoriteItems')) as AudioItem[];
    } catch (e) {
      this.favItems = [];
    }
  }

  isFav(it: AudioItem): boolean {
    return this.favItems.some(f => `${f.root}|${f.relPath}` === `${it.root}|${it.relPath}`);
  }

  /** 收藏/取消收藏并写回 kv */
  async toggleFav(it: AudioItem): Promise<void> {
    if (this.isFav(it)) {
      this.favItems = this.favItems.filter(f => `${f.root}|${f.relPath}` !== `${it.root}|${it.relPath}`);
    } else {
      this.favItems = this.favItems.concat(it);
    }
    await AppState.db.setKv('favoriteItems', JSON.stringify(this.favItems));
  }

  /** 单独提取到 filesDir/extracted，并记入已下载列表 */
  async extractItem(it: AudioItem): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx === undefined) return;
    const path = await PlayService.exportItem(it, ctx);
    if (path === null) {
      AppState.log(logStr($r('app.string.log_extract_fail'), it.fileName));
      return;
    }
    // 首次提取时 getKv 返回空串，JSON.parse('') 会抛异常，需先判空
    let arr: AudioItem[] = [];
    try {
      const raw = await AppState.db.getKv('extractedItems');
      if (raw.length > 0) arr = JSON.parse(raw) as AudioItem[];
    } catch (e) {
      arr = [];
    }
    if (!arr.some(f => `${f.root}|${f.relPath}` === `${it.root}|${it.relPath}`)) {
      arr.push(it);
      await AppState.db.setKv('extractedItems', JSON.stringify(arr));
    }
    AppState.log(logStr($r('app.string.log_extract_saved'), it.fileName));
    promptAction.showToast({ message: ctx?.resourceManager.getStringSync($r('app.string.toast_extracted'), it.fileName) ?? '', duration: 2000 });
  }

  /** 类别名的本地化文案（-1 = 全部） */
  catName(cat: number): string {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (cat < 0 || cat >= CATEGORY_NAME_RES.length) {
      return ctx?.resourceManager.getStringSync($r('app.string.cat_all')) ?? '';
    }
    return ctx?.resourceManager.getStringSync(CATEGORY_NAME_RES[cat]) ?? CATEGORY_NAMES[cat];
  }

  /** 大类切换后刷新子分类候选 */
  async refreshSubCats(): Promise<void> {
    if (!AppState.ready) return;
    this.subCats = await AppState.db.querySubCategories(this.selCategory >= 0 ? this.selCategory : null);
    this.tagCats = await AppState.db.queryTags(this.selCategory >= 0 ? this.selCategory : null);
  }

  /** 时长格式化：m:ss */
  fmtDuration(sec: number): string {
    const s = Math.round(sec);
    return `${Math.floor(s / 60)}:${(s % 60).toString().padStart(2, '0')}`;
  }

  /** 大小格式化 */
  fmtSize(bytes: number): string {
    if (bytes >= 1048576) {
      return `${(bytes / 1048576).toFixed(1)} MB`;
    }
    return `${Math.ceil(bytes / 1024)} KB`;
  }

  async load() {
    if (!AppState.ready) return;
    this.loading = true;
    try {
      // 刷新当前落盘的分卷名单：提取按钮按此判断可否点击
      const ctx0 = AppStorage.get<common.UIAbilityContext>('context');
      if (ctx0 !== undefined) {
        try {
          this.availableZips = fs.listFileSync(`${ctx0.filesDir}/zips`);
        } catch (e) {
          this.availableZips = [];
        }
      }
      const filter: BrowseFilter = {
        category: this.selCategory >= 0 ? this.selCategory : null,
        tag: this.selTag.length > 0 ? this.selTag : null,
        subCategory: this.subCategory.length > 0 ? this.subCategory : null,
        search: this.search, onlyDone: false,
        sortBy: this.sortBy, desc: this.sortDesc
      };
      this.items = await AppState.db.query(filter, 200, 0);
    } finally {
      this.loading = false;
    }
  }

  build() {
    Column({ space: 12 }) {
      // 第一行：搜索
      Row({ space: 8 }) {
        TextInput({ placeholder: $r('app.string.search_hint'), text: this.search })
          .layoutWeight(1)
          .onChange((v: string) => {
            this.search = v;
          })
        Button($r('app.string.search_btn')).onClick(async () => {
          await this.load();
        })
      }
      .width('100%')

      // 第二行：排序 + 分类筛选 chips（横向滚动，不显示滚动条）
      Row({ space: 8 }) {
        Select([
          { value: getContext(this).resourceManager.getStringSync($r('app.string.sort_name')) } as SelectOption,
          { value: getContext(this).resourceManager.getStringSync($r('app.string.sort_size')) } as SelectOption,
          { value: getContext(this).resourceManager.getStringSync($r('app.string.sort_duration')) } as SelectOption])
          .selected(this.sortIndex)
          .value(this.sortIndex === 0 ? getContext(this).resourceManager.getStringSync($r('app.string.sort_name')) : (this.sortIndex === 1 ? getContext(this).resourceManager.getStringSync($r('app.string.sort_size')) : getContext(this).resourceManager.getStringSync($r('app.string.sort_duration'))))
          .width(100)
          .onSelect((index: number) => {
            if (this.sortIndex === index) return;
            this.sortIndex = index;
            this.sortBy = SORT_KEYS[index];
            this.load();
          })
        Button() {
          SymbolGlyph(this.sortDesc ? $r('sys.symbol.arrow_down') : $r('sys.symbol.arrow_up'))
            .fontSize(14)
            .fontColor([$r('app.color.text_on_accent')])
        }
          .type(ButtonType.Circle)
          .width(28)
          .height(28)
          .backgroundColor($r('app.color.accent_blue'))
          .onClick(() => {
            this.sortDesc = !this.sortDesc;
            this.load();
          })
        Scroll() {
          Row({ space: 8 }) {
            ForEach(CAT_OPTIONS, (opt: CatOption) => {
              Text(this.catName(opt.value))
                .fontSize(13)
                .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                .borderRadius(14)
                .backgroundColor(this.selCategory === opt.value ? $r('app.color.accent_blue') : $r('app.color.page_background'))
                .fontColor(this.selCategory === opt.value ? $r('app.color.text_on_accent') : $r('app.color.text_secondary'))
                .onClick(() => {
                  if (this.selCategory === opt.value) return;
                  this.selCategory = opt.value;
                  this.subCategory = '';
                  this.selTag = '';
                  this.refreshSubCats();
                  this.load();
                })
            }, (opt: CatOption) => opt.value.toString())
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .layoutWeight(1)
      }
      .width('100%')

      // 子分类 chips + 标签筛选（选中大类后显示，二级筛选与标签筛选同一行横向滚动）
      if (this.subCats.length > 0 || this.tagCats.length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            Text($r('app.string.cat_all'))
              .fontSize(12)
              .padding({ left: 10, right: 10, top: 4, bottom: 4 })
              .borderRadius(12)
              .border({ width: 1, color: $r('app.color.divider') })
              .backgroundColor(this.subCategory.length === 0 ? $r('app.color.icon_bg') : $r('app.color.page_background'))
              .fontColor(this.subCategory.length === 0 ? $r('app.color.accent_blue') : $r('app.color.text_secondary'))
              .onClick(() => {
                if (this.subCategory.length === 0) return;
                this.subCategory = '';
                this.load();
              })
            ForEach(this.subCats, (sub: string) => {
              Text(tagStr(sub))
                .fontSize(12)
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .borderRadius(12)
                .border({ width: 1, color: $r('app.color.divider') })
                .backgroundColor(this.subCategory === sub ? $r('app.color.icon_bg') : $r('app.color.page_background'))
                .fontColor(this.subCategory === sub ? $r('app.color.accent_blue') : $r('app.color.text_secondary'))
                .onClick(() => {
                  if (this.subCategory === sub) return;
                  this.subCategory = sub;
                  this.load();
                })
            }, (sub: string) => sub)
            ForEach(this.tagCats, (tg: string) => {
              Text(tagStr(tg))
                .fontSize(12)
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .borderRadius(12)
                .border({ width: 1, color: this.selTag === tg ? $r('app.color.accent_blue') : $r('app.color.divider') })
                .backgroundColor(this.selTag === tg ? $r('app.color.icon_bg') : $r('app.color.page_background'))
                .fontColor(this.selTag === tg ? $r('app.color.accent_blue') : $r('app.color.text_secondary'))
                .onClick(() => {
                  this.selTag = this.selTag === tg ? '' : tg;
                  this.load();
                })
            }, (tg: string) => `tag_${tg}`)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
      }

      // 正在播放条（经典模式显示）：循环 + 上一首 + 播放/暂停 + 下一首 + 标题 + 进度条 + 变速
      if (this.nowPlayingTitle.length > 0 && this.playerBarMode === 'classic') {
        Row({ space: 6 }) {
          Button() {
            SymbolGlyph(this.playLoopMode === 1 ? $r('sys.symbol.repeat_1') : $r('sys.symbol.repeat'))
              .fontSize(14)
              .fontColor([this.playLoopMode === 0 ? $r('app.color.text_secondary') : $r('app.color.accent_blue')])
          }
            .type(ButtonType.Circle)
            .width(28)
            .height(28)
            .backgroundColor($r('app.color.icon_bg'))
            .onClick(() => {
              PlayService.setLoopMode((this.playLoopMode + 1) % 3);
            })
          Button() {
            SymbolGlyph($r('sys.symbol.backward_end_fill'))
              .fontSize(14)
              .fontColor([$r('app.color.text_primary')])
          }
            .type(ButtonType.Circle)
            .width(28)
            .height(28)
            .backgroundColor($r('app.color.icon_bg'))
            .onClick(() => {
              PlayService.prevTrack();
            })
          Button() {
            SymbolGlyph(this.playPaused ? $r('sys.symbol.play_fill') : $r('sys.symbol.pause_fill'))
              .fontSize(14)
              .fontColor([$r('app.color.text_on_accent')])
          }
            .type(ButtonType.Circle)
            .width(28)
            .height(28)
            .backgroundColor($r('app.color.accent_blue'))
            .onClick(() => {
              if (this.playPaused) {
                PlayService.resume();
              } else {
                PlayService.pause();
              }
            })
          Button() {
            SymbolGlyph($r('sys.symbol.forward_end_fill'))
              .fontSize(14)
              .fontColor([$r('app.color.text_primary')])
          }
            .type(ButtonType.Circle)
            .width(28)
            .height(28)
            .backgroundColor($r('app.color.icon_bg'))
            .onClick(() => {
              PlayService.nextTrack();
            })
          Column({ space: 0 }) {
            Row({ space: 6 }) {
              Text(this.nowPlayingTitle)
                .fontSize(12)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.MARQUEE })
                .layoutWeight(1)
              if (this.spatialActive) {
                Text($r('app.string.spatial_audio_badge'))
                  .fontSize(10)
                  .fontColor($r('app.color.accent_blue'))
                  .padding({ left: 6, right: 6, top: 1, bottom: 1 })
                  .border({ width: 1, color: $r('app.color.accent_blue') })
                  .borderRadius(8)
              }
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
            Row({ space: 6 }) {
              Slider({
                value: Math.min(this.playPos, this.playDur > 0 ? this.playDur : 1),
                min: 0,
                max: this.playDur > 0 ? this.playDur : 1
              })
                .layoutWeight(1)
                .trackThickness(3)
                .blockSize({ width: 10, height: 10 })
                .height(22)
                .onChange((value: number, mode: SliderChangeMode) => {
                  if (mode === SliderChangeMode.End) {
                    PlayService.seek(value);
                  }
                })
              Text(this.playDur > 0 ? `${this.fmtDuration(this.playPos / 1000)}/${this.fmtDuration(this.playDur / 1000)}` : '')
                .fontSize(11)
                .fontColor($r('app.color.text_secondary'))
              Button(`${this.playSpeed}x`)
                .fontSize(11)
                .padding({ left: 6, right: 6 })
                .height(20)
                .backgroundColor($r('app.color.icon_bg'))
                .fontColor($r('app.color.accent_blue'))
                .onClick(() => {
                  PlayService.setSpeed(SPEEDS[(SPEEDS.indexOf(this.playSpeed) + 1) % SPEEDS.length]);
                })
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .borderRadius(12)
        .backgroundColor($r('app.color.icon_bg'))
      }

      // 结果列表（单独滚动，占据剩余空间；左滑显示收藏/提取）
      List({ space: 8, scroller: this.scroller }) {
        ForEach(this.items, (it: AudioItem) => {
          ListItem() {
            Column({ space: 2 }) {
              Text(it.fileName).fontSize(15)
              Row({ space: 8 }) {
                Text(this.catName(it.category)).fontSize(12).fontColor($r('app.color.accent_blue'))
                if (it.subCategory.length > 0) {
                  Text(tagStr(it.subCategory)).fontSize(12).fontColor($r('app.color.text_secondary'))
                }
                if (it.sceneTag.length > 0) {
                  Text(tagStr(it.sceneTag)).fontSize(12).fontColor($r('app.color.text_secondary'))
                }
                if (it.eventTag.length > 0) {
                  Text(tagStr(it.eventTag)).fontSize(12).fontColor($r('app.color.ok'))
                }
                if (it.mapTag.length > 0) {
                  Text(tagStr(it.mapTag)).fontSize(12).fontColor($r('app.color.text_secondary'))
                }
                if (it.sideTag.length > 0) {
                  Text(tagStr(it.sideTag)).fontSize(12).fontColor($r('app.color.text_secondary'))
                }
                if (it.text.length > 0) {
                  Text($r('app.string.recognized_tag')).fontSize(12).fontColor($r('app.color.ok'))
                }
                Text(this.fmtSize(it.size)).fontSize(12).fontColor($r('app.color.text_secondary'))
                if (it.durationSec > 0) {
                  Text(this.fmtDuration(it.durationSec)).fontSize(12).fontColor($r('app.color.text_secondary'))
                }
              }
              if (it.text.length > 0) {
                Text(it.text).fontSize(13).fontColor($r('app.color.text_secondary')).maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .onClick(() => {
                    // 点识别文本查看全文，不触发整行播放
                    this.detailItem = it;
                    this.detailOpen = true;
                  })
              }
            }
            .alignItems(HorizontalAlign.Start)
            .width('100%')
            .padding(12)
            .borderRadius(12)
            .backgroundColor(this.playingKey === `${it.root}|${it.relPath}` ? $r('app.color.icon_bg') : $r('app.color.page_background'))
            .onClick(async () => {
              const ctx = AppStorage.get<common.UIAbilityContext>('context');
              if (ctx === undefined) return;
              PlayService.setQueue(this.items, it);
              await PlayService.play(it, ctx);
              this.playingKey = `${it.root}|${it.relPath}`;
            })
          }
          .swipeAction({ end: this.swipeEnd(it) })
        }, (it: AudioItem) => `${it.id}_${it.updatedAt}_${it.text.length}`)
        // 底部避让占位：跟随内容滚动，不占固定区域
        ListItem() {
          Column()
            .width('100%')
            .height(120)
        }
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .padding({ left: 16, right: 16 })
    }
    .width('100%')
    .height('100%')
    .padding({ left: 8, right: 8, top: 110 })
    .bindSheet(this.detailOpen, this.detailSheetBuilder(), {
      preferType: SheetType.BOTTOM,
      height: SheetSize.FIT_CONTENT,
      dragBar: true,
      showClose: true,
      onDisappear: () => {
        this.detailOpen = false;
        this.detailItem = null;
      }
    })
  }

  /** 条目详情半模态：标题与叉叉由系统标题栏提供，完整识别文本在下方；高度随内容自适应，超长封顶后内部滚动 */
  @Builder
  detailSheetBuilder() {
    Column({ space: 4 }) {
      Row({ space: 8 }) {
        Text(this.detailItem?.fileName ?? '')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.MARQUEE })
          .layoutWeight(1)
      }
      .width('100%')
      .height(48)
      .alignItems(VerticalAlign.Center)
      // 右侧留出系统叉叉的位置
      .padding({ right: 44, top: 8 })
      Scroll() {
        Column() {
          Text(this.detailItem?.text ?? '')
            .fontSize(14)
            .lineHeight(22)
            .fontColor($r('app.color.text_primary'))
            .copyOption(CopyOptions.InApp)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .align(Alignment.Top)
      .scrollBar(BarState.Auto)
      .constraintSize({ maxHeight: 480 })
      .width('100%')
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 4, bottom: 16 })
    .alignItems(HorizontalAlign.Start)
  }

  /** 左滑操作区：单条识别 / 收藏 / 单独提取 */
  @Builder
  swipeEnd(it: AudioItem) {
    Row({ space: 8 }) {
      Button() {
        SymbolGlyph($r('sys.symbol.doc_text_badge_magnifyingglass'))
          .fontSize(16)
          .fontColor([$r('app.color.text_on_accent')])
      }
        .type(ButtonType.Circle)
        .width(40)
        .height(40)
        .backgroundColor($r('app.color.accent_blue'))
        .onClick(() => {
          TranscriptionQueue.startSingle(it, (done: number, remain: number, current: string, text: string) => {
            if (done >= 1 && current.length > 0) {
              // 完成提示由 startSingle 统一弹出，这里只刷新列表
              this.load();
            }
          });
        })
      Button() {
        SymbolGlyph(this.isFav(it) ? $r('sys.symbol.star_fill') : $r('sys.symbol.star'))
          .fontSize(16)
          .fontColor([this.isFav(it) ? $r('app.color.star_yellow') : $r('app.color.text_secondary')])
      }
        .type(ButtonType.Circle)
        .width(40)
        .height(40)
        .backgroundColor($r('app.color.icon_bg'))
        .onClick(() => {
          this.toggleFav(it);
        })
      Button() {
        SymbolGlyph($r('sys.symbol.download'))
          .fontSize(16)
          .fontColor([$r('app.color.text_on_accent')])
      }
        .type(ButtonType.Circle)
        .width(40)
        .height(40)
        .backgroundColor($r('app.color.ok'))
        // 对应分卷已删除（或不存在）时不可提取
        .enabled(this.availableZips.includes(it.root))
        .opacity(this.availableZips.includes(it.root) ? 1 : 0.4)
        .onClick(() => {
          this.extractItem(it);
        })
    }
    .padding({ left: 8, right: 8 })
    .height('100%')
    .alignItems(VerticalAlign.Center)
  }
}
