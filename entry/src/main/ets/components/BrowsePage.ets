import { AppState } from '../services/AppState';
import { PlayService } from '../services/PlayService';
import { AudioItem, CATEGORY_NAMES } from '../core/model/AudioItem';
import { BrowseFilter } from '../core/data/IndexDb';
import { common } from '@kit.AbilityKit';

@Component
export struct BrowsePage {
  scroller: Scroller = new Scroller();
  @State items: AudioItem[] = [];
  @State search: string = '';
  @State loading: boolean = false;
  @State playingKey: string = '';

  async load() {
    if (!AppState.ready) return;
    this.loading = true;
    try {
      const filter: BrowseFilter = {
        category: null, tag: null, search: this.search, onlyDone: false
      };
      this.items = await AppState.db.query(filter, 200, 0);
    } finally {
      this.loading = false;
    }
  }

  build() {
    Scroll(this.scroller) {
      Column({ space: 16 }) {
        // 搜索卡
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

        // 结果列表（卡片行）
        Column({ space: 8 }) {
          ForEach(this.items, (it: AudioItem) => {
            Column({ space: 2 }) {
              Text(it.fileName).fontSize(15).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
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
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 110, bottom: 120 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.Top)
  }
}
