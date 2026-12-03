import { PlayService } from '../services/PlayService';

const SPEEDS: number[] = [0.75, 1.0, 1.25, 1.5, 2.0];

/** 全屏播放详情页：大封面（环形进度）+ 歌曲信息 + 进度与全套控制 */
@Component
export struct PlayerDetailPanel {
  @StorageProp('nowPlayingTitle') nowPlayingTitle: string = '';
  @StorageProp('nowPlayingArtist') nowPlayingArtist: string = '';
  @StorageProp('playPos') playPos: number = 0;
  @StorageProp('playDur') playDur: number = 0;
  @StorageProp('playPaused') playPaused: boolean = false;
  @StorageProp('playLoopMode') playLoopMode: number = 0;
  @StorageProp('playSpeed') playSpeed: number = 1.0;
  @StorageProp('spatialActive') spatialActive: boolean = false;

  /** 时长格式化：m:ss */
  private fmtDuration(sec: number): string {
    const s = Math.round(sec);
    return `${Math.floor(s / 60)}:${(s % 60).toString().padStart(2, '0')}`;
  }

  build() {
    Column({ space: 20 }) {
      // 大封面：环形进度 + 音符
      Stack({ alignContent: Alignment.Center }) {
        Progress({
          value: Math.min(this.playPos, this.playDur > 0 ? this.playDur : 1),
          total: this.playDur > 0 ? this.playDur : 1,
          type: ProgressType.Ring
        })
          .width(220)
          .height(220)
          .style({ strokeWidth: 4 })
          .color($r('app.color.accent_blue'))
          .backgroundColor($r('app.color.divider'))
        Column() {
          SymbolGlyph($r('sys.symbol.music_note_list'))
            .fontSize(64)
            .fontColor([$r('app.color.accent_blue')])
        }
        .width(190)
        .height(190)
        .borderRadius(95)
        .backgroundColor($r('app.color.icon_bg'))
        .justifyContent(FlexAlign.Center)
        .transition(TransitionEffect.scale({ x: 0.6, y: 0.6 })
          .animation({ duration: 400, curve: Curve.FastOutSlowIn }))
      }

      Column({ space: 4 }) {
        Row({ space: 8 }) {
          Text(this.nowPlayingTitle)
            .fontSize(20)
            .fontWeight(600)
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
        Text(this.nowPlayingArtist)
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')

      // 进度条
      Row({ space: 8 }) {
        Text(this.fmtDuration(this.playPos / 1000))
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
        Slider({
          value: Math.min(this.playPos, this.playDur > 0 ? this.playDur : 1),
          min: 0,
          max: this.playDur > 0 ? this.playDur : 1
        })
          .layoutWeight(1)
          .trackThickness(3)
          .blockSize({ width: 12, height: 12 })
          .onChange((value: number, mode: SliderChangeMode) => {
            if (mode === SliderChangeMode.End) {
              PlayService.seek(value);
            }
          })
        Text(this.fmtDuration(this.playDur / 1000))
          .fontSize(11)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 控制区：循环 + 上一首 + 播放/暂停 + 下一首 + 变速
      Row({ space: 20 }) {
        Button() {
          SymbolGlyph(this.playLoopMode === 1 ? $r('sys.symbol.repeat_1') : $r('sys.symbol.repeat'))
            .fontSize(20)
            .fontColor([this.playLoopMode === 0 ? $r('app.color.text_secondary') : $r('app.color.accent_blue')])
        }
          .type(ButtonType.Circle)
          .width(44)
          .height(44)
          .backgroundColor($r('app.color.icon_bg'))
          .onClick(() => {
            PlayService.setLoopMode((this.playLoopMode + 1) % 3);
          })

        Button() {
          SymbolGlyph($r('sys.symbol.backward_end_fill'))
            .fontSize(26)
            .fontColor([$r('app.color.text_primary')])
        }
          .type(ButtonType.Circle)
          .width(48)
          .height(48)
          .backgroundColor($r('app.color.icon_bg'))
          .onClick(() => {
            PlayService.prevTrack();
          })

        Button() {
          SymbolGlyph(this.playPaused ? $r('sys.symbol.play_fill') : $r('sys.symbol.pause_fill'))
            .fontSize(26)
            .fontColor([$r('app.color.text_on_accent')])
        }
          .type(ButtonType.Circle)
          .width(56)
          .height(56)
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
            .fontSize(26)
            .fontColor([$r('app.color.text_primary')])
        }
          .type(ButtonType.Circle)
          .width(48)
          .height(48)
          .backgroundColor($r('app.color.icon_bg'))
          .onClick(() => {
            PlayService.nextTrack();
          })

        Button(`${this.playSpeed}x`)
          .fontSize(12)
          .fontColor($r('app.color.accent_blue'))
          .backgroundColor($r('app.color.icon_bg'))
          .onClick(() => {
            PlayService.setSpeed(SPEEDS[(SPEEDS.indexOf(this.playSpeed) + 1) % SPEEDS.length]);
          })
      }
      .justifyContent(FlexAlign.Center)
      .width('100%')
    }
    .width('100%')
    .padding({ left: 24, right: 24, bottom: 24 })
    .transition(TransitionEffect.translate({ y: 240 }).combine(TransitionEffect.OPACITY)
      .animation({ duration: 400, curve: Curve.FastOutSlowIn }))
  }
}
