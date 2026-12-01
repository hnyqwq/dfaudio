import { AppState } from '../services/AppState';
import { PlayService } from '../services/PlayService';
import { AudioItem, CATEGORY_NAMES } from '../core/model/AudioItem';
import { BrowseFilter } from '../core/data/IndexDb';
import { common } from '@kit.AbilityKit';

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

@Component
export struct BrowsePage {
  scroller: Scroller = new Scroller();
  @State items: AudioItem[] = [];
  @State search: string = '';
  @State loading: boolean = false;
  @State playingKey: string = '';
  @State selCategory: number = -1;
  @State sortBy: string = 'name';
  @State sortDesc: boolean = false;
  @State sortIndex: number = 0;
  @StorageProp('nowPlayingTitle') nowPlayingTitle: string = '';
  @StorageProp('playPos') playPos: number = 0;
  @StorageProp('playDur') playDur: number = 0;
  @StorageProp('playPaused') playPaused: boolean = false;
  @StorageProp('dbReadyTick') @Watch('onDbReady') dbReadyTick: number = 0;
  @StorageProp('indexUpdatedTick') @Watch('onIndexUpdated') indexUpdatedTick: number = 0;

  aboutToAppear(): void {
    this.load();
  }

  /** 数据库就绪（补扫完成）后自动刷新列表 */
  onDbReady(): void {
    this.load();
  }

  /** 扫描/下载入库完成后自动刷新列表 */
  onIndexUpdated(): void {
    this.load();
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
      const filter: BrowseFilter = {
        category: this.selCategory >= 0 ? this.selCategory : null,
        tag: null, search: this.search, onlyDone: false,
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
        Select([{ value: '名称' } as SelectOption,
          { value: '大小' } as SelectOption,
          { value: '时长' } as SelectOption])
          .selected(this.sortIndex)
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
              Text(opt.label)
                .fontSize(13)
                .padding({ left: 12, right: 12, top: 5, bottom: 5 })
                .borderRadius(14)
                .backgroundColor(this.selCategory === opt.value ? $r('app.color.accent_blue') : $r('app.color.page_background'))
                .fontColor(this.selCategory === opt.value ? $r('app.color.text_on_accent') : $r('app.color.text_secondary'))
                .onClick(() => {
                  if (this.selCategory === opt.value) return;
                  this.selCategory = opt.value;
                  this.load();
                })
            }, (opt: CatOption) => opt.label)
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .layoutWeight(1)
      }
      .width('100%')

      // 正在播放条（固定）：播放/暂停 + 标题 + 进度条
      if (this.nowPlayingTitle.length > 0) {
        Row({ space: 8 }) {
          Button(this.playPaused ? '播放' : '暂停')
            .fontSize(12)
            .padding({ left: 10, right: 10 })
            .onClick(() => {
              if (this.playPaused) {
                PlayService.resume();
              } else {
                PlayService.pause();
              }
            })
          Column({ space: 2 }) {
            Text(this.nowPlayingTitle).fontSize(12).maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            Slider({
              value: Math.min(this.playPos, this.playDur > 0 ? this.playDur : 1),
              min: 0,
              max: this.playDur > 0 ? this.playDur : 1
            })
              .width('100%')
              .onChange((value: number, mode: SliderChangeMode) => {
                if (mode === SliderChangeMode.End) {
                  PlayService.seek(value);
                }
              })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Text(this.playDur > 0 ? `${this.fmtDuration(this.playPos / 1000)}/${this.fmtDuration(this.playDur / 1000)}` : '')
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .padding(10)
        .borderRadius(12)
        .backgroundColor($r('app.color.card_background'))
      }

      // 结果列表（单独滚动，占据剩余空间）
      Scroll(this.scroller) {
        Column({ space: 8 }) {
          ForEach(this.items, (it: AudioItem) => {
            Column({ space: 2 }) {
              Text(it.fileName).fontSize(15)
              Row({ space: 8 }) {
                Text(CATEGORY_NAMES[it.category]).fontSize(12).fontColor($r('app.color.accent_blue'))
                if (it.subCategory.length > 0) {
                  Text(it.subCategory).fontSize(12).fontColor($r('app.color.text_secondary'))
                }
                if (it.sceneTag.length > 0) {
                  Text(it.sceneTag).fontSize(12).fontColor($r('app.color.text_secondary'))
                }
                if (it.text.length > 0) {
                  Text($r('app.string.recognized_tag')).fontSize(12).fontColor($r('app.color.ok'))
                }
                Blank()
                if (it.durationSec > 0) {
                  Text(this.fmtDuration(it.durationSec)).fontSize(12).fontColor($r('app.color.text_secondary'))
                }
                Text(this.fmtSize(it.size)).fontSize(12).fontColor($r('app.color.text_secondary'))
              }
              if (it.text.length > 0) {
                Text(it.text).fontSize(13).fontColor($r('app.color.text_secondary')).maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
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
              await PlayService.play(it, ctx);
              this.playingKey = `${it.root}|${it.relPath}`;
            })
          }, (it: AudioItem) => it.id.toString())
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 120 })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 8, right: 8, top: 110 })
  }
}
