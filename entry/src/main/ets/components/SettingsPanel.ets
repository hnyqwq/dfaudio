import { AppState } from '../services/AppState';
import { PRESETS, ClassifierPreset } from '../core/indexing/ClassifierPreset';

@Component
export struct SettingsPanel {
  @Link showPanel: boolean;
  @StorageLink('presetId') presetId: string = 'df';
  @State mediaDir: string = '';
  @State localizedDir: string = '';

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Text($r('app.string.preset_title')).fontSize(17).fontWeight(FontWeight.Medium)
        Text($r('app.string.preset_hint'))
          .fontSize(13).fontColor('#6E6E73')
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
              Text(p.describeRes).fontSize(12).fontColor('#6E6E73')
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .padding(10)
          .borderRadius(10)
          .backgroundColor('#F5F5F7')
        }, (p: ClassifierPreset) => p.id)

        Text($r('app.string.settings_audio_dir')).fontSize(17).fontWeight(FontWeight.Medium).margin({ top: 8 })
        Text($r('app.string.settings_dir_hint'))
          .fontSize(13).fontColor('#6E6E73')

        TextInput({ placeholder: '…/audio/Media', text: this.mediaDir })
          .onChange((v: string) => { this.mediaDir = v; })
        TextInput({ placeholder: '…/audio/Localized', text: this.localizedDir })
          .onChange((v: string) => { this.localizedDir = v; })

        Text($r('app.string.settings_pairing')).fontSize(17).fontWeight(FontWeight.Medium).margin({ top: 16 })
        Text($r('app.string.settings_pairing_desc'))
          .fontSize(13).fontColor('#6E6E73')

        Text($r('app.string.settings_exchange')).fontSize(17).fontWeight(FontWeight.Medium).margin({ top: 16 })
        Text($r('app.string.settings_exchange_desc'))
          .fontSize(13).fontColor('#6E6E73')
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
