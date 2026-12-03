import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { LengthMetrics, SymbolGlyphModifier } from '@kit.ArkUI';
import {
  HdsBarStyle,
  HdsNavigation,
  HdsNavigationTitleMode,
  HdsTabs,
  HdsTabsController,
  hdsMaterial,
  ScrollEffectType,
} from '@kit.UIDesignKit';
import { OverviewPage } from '../components/OverviewPage';
import { BrowsePage } from '../components/BrowsePage';
import { RecognizePage } from '../components/RecognizePage';
import { SettingsPanel } from '../components/SettingsPanel';
import { PlayerDetailPanel } from '../components/PlayerDetailPanel';
import { AppState } from '../services/AppState';
import { PlayService } from '../services/PlayService';
import { AudioItem, CATEGORY_NAMES } from '../core/model/AudioItem';

@Entry
@Component
struct Index {
  @State currentTab: number = 0;
  @State tabMaterialType: number = hdsMaterial.MaterialType.ADAPTIVE;
  @State tabMaterialLevel: number = hdsMaterial.MaterialLevel.SMOOTH;
  @State activeSheet: string = '';
  @State sheetOpen: boolean = false;
  @State showSettings: boolean = false;
  @State favItems: AudioItem[] = [];
  @State extractedItems: AudioItem[] = [];
  @StorageProp('nowPlayingTitle') nowPlayingTitle: string = '';
  @StorageProp('nowPlayingArtist') nowPlayingArtist: string = '';
  @StorageProp('playPos') playPos: number = 0;
  @StorageProp('playDur') playDur: number = 0;
  @StorageProp('playPaused') playPaused: boolean = false;
  @StorageProp('playerBarMode') playerBarMode: string = 'miniBar';
  @State isMiniBar: boolean = true;
  @StorageProp('spatialActive') spatialActive: boolean = false;
  @State symbolOverview: SymbolGlyphModifier = new SymbolGlyphModifier($r('sys.symbol.histogram'));
  @State symbolBrowse: SymbolGlyphModifier = new SymbolGlyphModifier($r('sys.symbol.folder'));
  @State symbolRecognize: SymbolGlyphModifier = new SymbolGlyphModifier($r('sys.symbol.ohos_mic'));
  private tabsController: HdsTabsController = new HdsTabsController();
  private scrollerOverview: Scroller = new Scroller();
  private scrollerBrowse: Scroller = new Scroller();
  private scrollerRecognize: Scroller = new Scroller();

  aboutToAppear(): void {
    AppStorage.setOrCreate('currentTab', 0);
    AppStorage.setOrCreate('settingsVersion', 0);
    try {
      const materialTypes: Array<hdsMaterial.MaterialType> = hdsMaterial.getSystemMaterialTypes();
      const hasImmersive: boolean =
        materialTypes.some((t: hdsMaterial.MaterialType) => t === hdsMaterial.MaterialType.IMMERSIVE);
      if (materialTypes.length === 0) {
        this.tabMaterialLevel = hdsMaterial.MaterialLevel.SMOOTH;
        this.tabMaterialType = hdsMaterial.MaterialType.ADAPTIVE;
      } else if (!hasImmersive) {
        this.tabMaterialLevel = hdsMaterial.MaterialLevel.GENTLE;
        this.tabMaterialType = hdsMaterial.MaterialType.ADAPTIVE;
      } else {
        this.tabMaterialLevel = hdsMaterial.MaterialLevel.EXQUISITE;
        this.tabMaterialType = hdsMaterial.MaterialType.IMMERSIVE;
      }
    } catch (err) {
      // 检测失败兜底
      this.tabMaterialLevel = hdsMaterial.MaterialLevel.SMOOTH;
      this.tabMaterialType = hdsMaterial.MaterialType.ADAPTIVE;
      console.error('getSystemMaterialTypes failed');
    }
  }

  private getCurScroll(): Scroller {
    if (this.currentTab === 1) {
      return this.scrollerBrowse;
    }
    if (this.currentTab === 2) {
      return this.scrollerRecognize;
    }
    return this.scrollerOverview;
  }

  private getMainTitle(): string {
    if (this.currentTab === 1) {
      return this.getString($r('app.string.title_browse'));
    }
    if (this.currentTab === 2) {
      return this.getString($r('app.string.title_recognize'));
    }
    return this.getString($r('app.string.title_overview'));
  }

  private getString(res: Resource): string {
    const c = AppStorage.get<common.UIAbilityContext>('context');
    if (c === undefined) {
      return '';
    }
    try {
      return c.resourceManager.getStringSync(res);
    } catch (err) {
      return '';
    }
  }

  private async openSheet(kind: string): Promise<void> {
    // 单一半模态：打开时立即设定内容与显隐，数据异步补充
    if (kind !== 'settings') {
      this.loadSaved();
    }
    this.showSettings = kind === 'settings';
    this.activeSheet = kind;
    this.sheetOpen = true;
  }

  private async loadSaved(): Promise<void> {
    if (!AppState.ready) return;
    try {
      this.favItems = JSON.parse(await AppState.db.getKv('favoriteItems')) as AudioItem[];
    } catch (err) {
      this.favItems = [];
    }
    try {
      this.extractedItems = JSON.parse(await AppState.db.getKv('extractedItems')) as AudioItem[];
    } catch (err) {
      this.extractedItems = [];
    }
  }

  private async removeFavorite(it: AudioItem): Promise<void> {
    this.favItems = this.favItems.filter(f => `${f.root}|${f.relPath}` !== `${it.root}|${it.relPath}`);
    await AppState.db.setKv('favoriteItems', JSON.stringify(this.favItems));
  }

  private playItem(it: AudioItem): void {
    const c = AppStorage.get<common.UIAbilityContext>('context');
    if (c === undefined) return;
    PlayService.play(it, c);
  }

  /** 时长格式化：m:ss */
  private fmtDuration(sec: number): string {
    const s = Math.round(sec);
    return `${Math.floor(s / 60)}:${(s % 60).toString().padStart(2, '0')}`;
  }

  /** 大小格式化 */
  private fmtSize(bytes: number): string {
    if (bytes >= 1048576) {
      return `${(bytes / 1048576).toFixed(1)} MB`;
    }
    return `${Math.ceil(bytes / 1024)} KB`;
  }

  /** 左滑：取消收藏 */
  private async unfavorite(it: AudioItem): Promise<void> {
    this.favItems = this.favItems.filter(f => `${f.root}|${f.relPath}` !== `${it.root}|${it.relPath}`);
    await AppState.db.setKv('favoriteItems', JSON.stringify(this.favItems));
  }

  /** 左滑：删除已提取的文件并从列表移除 */
  private async deleteExtracted(it: AudioItem): Promise<void> {
    const ctx = AppStorage.get<common.UIAbilityContext>('context');
    if (ctx !== undefined) {
      try {
        fs.unlinkSync(`${ctx.filesDir}/extracted/${it.fileName}`);
      } catch (e) {
        // 文件可能已不存在
      }
    }
    this.extractedItems = this.extractedItems.filter(f => `${f.root}|${f.relPath}` !== `${it.root}|${it.relPath}`);
    await AppState.db.setKv('extractedItems', JSON.stringify(this.extractedItems));
  }

  /** 半模态左滑操作区：收藏=取消收藏，已下载=删除提取文件 */
  @Builder
  sheetSwipe(kind: string, it: AudioItem) {
    Row({ space: 8 }) {
      Button() {
        SymbolGlyph(kind === 'fav' ? $r('sys.symbol.star_fill') : $r('sys.symbol.trash'))
          .fontSize(16)
          .fontColor([kind === 'fav' ? $r('app.color.star_yellow') : $r('app.color.error_red')])
      }
        .type(ButtonType.Circle)
        .width(40)
        .height(40)
        .backgroundColor($r('app.color.icon_bg'))
        .onClick(() => {
          if (kind === 'fav') {
            this.unfavorite(it);
          } else {
            this.deleteExtracted(it);
          }
        })
    }
    .padding({ left: 8, right: 8 })
    .height('100%')
    .alignItems(VerticalAlign.Center)
  }

  build() {
    HdsNavigation() {
      HdsTabs({ controller: this.tabsController }) {
        TabContent() {
          OverviewPage({ scroller: this.scrollerOverview })
        }
        .tabBar(new BottomTabBarStyle({ normal: this.symbolOverview }, $r('app.string.tab_overview')))

        TabContent() {
          BrowsePage({ scroller: this.scrollerBrowse })
        }
        .tabBar(new BottomTabBarStyle({ normal: this.symbolBrowse }, $r('app.string.tab_browse')))

        TabContent() {
          RecognizePage({ scroller: this.scrollerRecognize })
        }
        .tabBar(new BottomTabBarStyle({ normal: this.symbolRecognize }, $r('app.string.tab_recognize')))
      }
      .barPosition(BarPosition.End)
      .vertical(false)
      .barOverlap(true)
      .scrollable(true)
      .barFloatingStyle({
        barBottomMargin: 28,
        systemMaterialEffect: {
          materialType: this.tabMaterialType,
          materialLevel: this.tabMaterialLevel,
        },
        miniBar: this.playerBarMode === 'miniBar' && this.nowPlayingTitle.length > 0 ? {
          miniBarBuilder: () => this.miniBarBuilder(),
          onBarStyleChange: (miniBarStyle: HdsBarStyle) => {
            this.isMiniBar = miniBarStyle === HdsBarStyle.COLLAPSE;
          }
        } : undefined
      })
      .onChange((index: number) => {
        this.currentTab = index;
        // TabContent 常驻不销毁，广播切换让各页面自行暂停任务
        AppStorage.setOrCreate('currentTab', index);
      })
    }
    .titleBar({
      content: {
        title: {
          mainTitle: this.getMainTitle()
        },
        menu: {
          value: [{
            content: {
              icon: new SymbolGlyphModifier($r('sys.symbol.star')).fontSize(24).fontColor([$r('app.color.title_text')]),
              action: (): void => {
                this.openSheet('fav');
              }
            }
          }, {
            content: {
              icon: new SymbolGlyphModifier($r('sys.symbol.download')).fontSize(24).fontColor([$r('app.color.title_text')]),
              action: (): void => {
                this.openSheet('extracted');
              }
            }
          }, {
            content: {
              icon: new SymbolGlyphModifier($r('sys.symbol.gearshape')).fontSize(24).fontColor([$r('app.color.title_text')]),
              action: (): void => {
                this.openSheet('settings');
              }
            }
          }]
        }
      },
      style: {
        scrollEffectOpts: {
          enableScrollEffect: true,
          scrollEffectType: ScrollEffectType.GRADIENT_BLUR,
          blurEffectiveStartOffset: LengthMetrics.vp(0),
          blurEffectiveEndOffset: LengthMetrics.vp(56),
        },
        originalStyle: {
          backgroundStyle: {
            backgroundColor: '#00ffffff'
          },
          contentStyle: {
            titleStyle: { mainTitleColor: $r('app.color.title_text') }
          }
        },
        scrollEffectStyle: {
          backgroundStyle: {
            backgroundColor: '#00ffffff'
          },
          contentStyle: {
            titleStyle: { mainTitleColor: $r('app.color.title_text') }
          }
        }
      }
    })
    .bindToScrollable([this.getCurScroll()])
    .mode(NavigationMode.Stack)
    .titleMode(HdsNavigationTitleMode.MINI)
    .hideBackButton(true)
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.TOP, LayoutSafeAreaEdge.BOTTOM])
    .bindSheet(this.sheetOpen, this.mainSheetBuilder(), {
      title: { title: this.sheetTitle() },
      preferType: SheetType.BOTTOM,
      height: this.activeSheet === 'settings' ? SheetSize.FIT_CONTENT :
        (this.activeSheet === 'player' ? SheetSize.FIT_CONTENT : SheetSize.MEDIUM),
      dragBar: true,
      showClose: true,
      backgroundColor: $r('app.color.card_background'),
      onWillDisappear: () => {
        // 显隐复位；activeSheet 保持不变，收起动画期间内容不串扰
        this.sheetOpen = false;
        this.showSettings = false;
      }
    })
    .width('100%')
    .height('100%')
  }

  /** 底部音乐 minibar：跟随 HdsTabs 悬浮显示，样式复刻 MusicHome MiniBarPlayer（可在设置切换） */
  @Builder
  miniBarBuilder() {
    Row({ space: 8 }) {
      Stack({ alignContent: Alignment.Center }) {
        Progress({
          value: Math.min(this.playPos, this.playDur > 0 ? this.playDur : 1),
          total: this.playDur > 0 ? this.playDur : 1,
          type: ProgressType.Ring
        })
          .width(44)
          .height(44)
          .style({ strokeWidth: 1.8 })
          .color($r('app.color.accent_blue'))
          .backgroundColor($r('app.color.divider'))
        SymbolGlyph($r('sys.symbol.music_note_list'))
          .fontSize(18)
          .fontColor([$r('app.color.accent_blue')])
      }
      .width(44)
      .height(44)

      if (!this.isMiniBar) {
      Column({ space: 1 }) {
        Row({ space: 6 }) {
          Text(this.nowPlayingTitle)
            .fontSize(12)
            .fontWeight(600)
            .lineHeight(16)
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
              .onClick(() => {
                this.openSheet('player');
              })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        Text(this.nowPlayingArtist)
          .fontSize(10)
          .lineHeight(13)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .onClick(() => {
        this.openSheet('player');
      })

      Row({ space: 16 }) {
        SymbolGlyph($r('sys.symbol.backward_end_fill'))
          .fontSize(24)
          .height(24)
          .fontColor([$r('app.color.text_primary')])
          .onClick(() => {
            PlayService.prevTrack();
          })
        SymbolGlyph(this.playPaused ? $r('sys.symbol.play_round_triangle_fill') : $r('sys.symbol.pause_round_triangle_fill'))
          .fontSize(24)
          .height(24)
          .fontColor([$r('app.color.text_primary')])
          .onClick(() => {
            if (this.playPaused) {
              PlayService.resume();
            } else {
              PlayService.pause();
            }
          })
        SymbolGlyph($r('sys.symbol.forward_end_fill'))
          .fontSize(24)
          .height(24)
          .fontColor([$r('app.color.text_primary')])
          .onClick(() => {
            PlayService.nextTrack();
          })
        SymbolGlyph($r('sys.symbol.music_note_list'))
          .fontSize(24)
          .height(24)
          .fontColor([$r('app.color.text_primary')])
          .onClick(() => {
            this.openSheet('player');
          })
      }
      }
    }
    .alignItems(VerticalAlign.Center)
    .width('100%')
    .padding({ left: 6, right: 16, top: 6, bottom: 6 })
  }

  /** 半模态标题随内容切换 */
  private sheetTitle(): string {    if (this.activeSheet === 'settings') {
      return this.getString($r('app.string.settings_title'));
    }
    if (this.activeSheet === 'fav') {
      return this.getString($r('app.string.sheet_favorites'));
    }
    if (this.activeSheet === 'player') {
      return this.getString($r('app.string.now_playing_title'));
    }
    return this.getString($r('app.string.sheet_extracted'));
  }

  /** 单一半模态容器：按 activeSheet 切换内容，天然互斥 */
  @Builder
  mainSheetBuilder() {
    if (this.activeSheet === 'fav') {
      this.favoritesSheetBuilder()
    } else if (this.activeSheet === 'extracted') {
      this.extractedSheetBuilder()
    } else if (this.activeSheet === 'player') {
      PlayerDetailPanel()
    } else {
      SettingsPanel({ showPanel: $showSettings })
    }
  }

  @Builder
  settingsSheetBuilder() {
    SettingsPanel({ showPanel: $showSettings })
  }

  @Builder
  favoritesSheetBuilder() {
    Column({ space: 8 }) {
      if (this.favItems.length === 0) {
        Text($r('app.string.no_favorites')).fontSize(13).fontColor($r('app.color.text_secondary')).margin({ top: 24 })
      }
      List({ space: 8 }) {
        ForEach(this.favItems, (it: AudioItem) => {
          ListItem() {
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
                Text(this.fmtSize(it.size)).fontSize(12).fontColor($r('app.color.text_secondary'))
                if (it.durationSec > 0) {
                  Text(this.fmtDuration(it.durationSec)).fontSize(12).fontColor($r('app.color.text_secondary'))
                }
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
            .backgroundColor(this.nowPlayingTitle === it.fileName ? $r('app.color.icon_bg') : $r('app.color.page_background'))
            .onClick(() => {
              this.playItem(it);
            })
          }
          .swipeAction({ end: this.sheetSwipe('fav', it) })
        }, (it: AudioItem) => `${it.root}|${it.relPath}`)
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, bottom: 16 })
  }

  @Builder
  extractedSheetBuilder() {
    Column({ space: 8 }) {
      Text($r('app.string.extracted_hint'))
        .fontSize(12)
        .fontColor($r('app.color.text_secondary'))
      if (this.extractedItems.length === 0) {
        Text($r('app.string.no_downloads')).fontSize(13).fontColor($r('app.color.text_secondary')).margin({ top: 24 })
      }
      List({ space: 8 }) {
        ForEach(this.extractedItems, (it: AudioItem) => {
          ListItem() {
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
                Text(this.fmtSize(it.size)).fontSize(12).fontColor($r('app.color.text_secondary'))
                if (it.durationSec > 0) {
                  Text(this.fmtDuration(it.durationSec)).fontSize(12).fontColor($r('app.color.text_secondary'))
                }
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
            .backgroundColor(this.nowPlayingTitle === it.fileName ? $r('app.color.icon_bg') : $r('app.color.page_background'))
            .onClick(() => {
              this.playItem(it);
            })
          }
          .swipeAction({ end: this.sheetSwipe('extracted', it) })
        }, (it: AudioItem) => `${it.root}|${it.relPath}`)
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, bottom: 16 })
  }
}
