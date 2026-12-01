import { common } from '@kit.AbilityKit';
import { LengthMetrics, SymbolGlyphModifier } from '@kit.ArkUI';
import {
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
import { AppState } from '../services/AppState';
import { PlayService } from '../services/PlayService';
import { AudioItem } from '../core/model/AudioItem';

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
      height: this.activeSheet === 'settings' ? SheetSize.FIT_CONTENT : SheetSize.MEDIUM,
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

  /** 半模态标题随内容切换 */
  private sheetTitle(): string {
    if (this.activeSheet === 'settings') {
      return this.getString($r('app.string.settings_title'));
    }
    if (this.activeSheet === 'fav') {
      return '已收藏';
    }
    return '已下载';
  }

  /** 单一半模态容器：按 activeSheet 切换内容，天然互斥 */
  @Builder
  mainSheetBuilder() {
    if (this.activeSheet === 'fav') {
      this.favoritesSheetBuilder()
    } else if (this.activeSheet === 'extracted') {
      this.extractedSheetBuilder()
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
        Text('暂无收藏').fontSize(13).fontColor($r('app.color.text_secondary')).margin({ top: 24 })
      }
      List({ space: 8 }) {
        ForEach(this.favItems, (it: AudioItem) => {
          ListItem() {
            Row({ space: 8 }) {
              Button() {
                SymbolGlyph($r('sys.symbol.play_fill')).fontSize(14).fontColor([$r('app.color.text_on_accent')])
              }
                .type(ButtonType.Circle)
                .width(32)
                .height(32)
                .backgroundColor($r('app.color.accent_blue'))
                .onClick(() => {
                  this.playItem(it);
                })
              Text(it.fileName).fontSize(14).layoutWeight(1).maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Button() {
                SymbolGlyph($r('sys.symbol.trash')).fontSize(14).fontColor([$r('app.color.text_secondary')])
              }
                .type(ButtonType.Circle)
                .width(32)
                .height(32)
                .backgroundColor($r('app.color.icon_bg'))
                .onClick(() => {
                  this.removeFavorite(it);
                })
            }.width('100%')
          }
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
      if (this.extractedItems.length === 0) {
        Text('暂无下载').fontSize(13).fontColor($r('app.color.text_secondary')).margin({ top: 24 })
      }
      List({ space: 8 }) {
        ForEach(this.extractedItems, (it: AudioItem) => {
          ListItem() {
            Row({ space: 8 }) {
              Button() {
                SymbolGlyph($r('sys.symbol.play_fill')).fontSize(14).fontColor([$r('app.color.text_on_accent')])
              }
                .type(ButtonType.Circle)
                .width(32)
                .height(32)
                .backgroundColor($r('app.color.accent_blue'))
                .onClick(() => {
                  this.playItem(it);
                })
              Text(it.fileName).fontSize(14).layoutWeight(1).maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }.width('100%')
          }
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
