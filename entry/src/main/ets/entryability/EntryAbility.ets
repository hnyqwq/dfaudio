import { AbilityConstant, common, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';

const DOMAIN = 0x0000;

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // 页面通过 AppStorage 取 context（权限申请 / resourceManager）
    AppStorage.setOrCreate<common.UIAbilityContext>('context', this.context);
    // 空间音频状态查询与订阅（应用启动即执行，与播放解耦）
    import('../services/PlayService').then(m => {
      m.PlayService.initSpatialMonitor();
    }).catch((e: Error) => {
      hilog.error(DOMAIN, 'dfaudio', 'PlayService import failed: %{public}s', e.message);
    });
    hilog.info(DOMAIN, 'dfaudio', '%{public}s', 'Ability onCreate');
  }

  onDestroy(): void {
    hilog.info(DOMAIN, 'dfaudio', '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, 'dfaudio', '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'dfaudio', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, 'dfaudio', 'Succeeded in loading the content.');
      // 初始化索引库（不阻塞界面）
      import('../services/AppState').then(m => {
        m.AppState.init(this.context).catch((e: Error) => {
          hilog.error(DOMAIN, 'dfaudio', 'IndexDb init failed: %{public}s', e.message);
        });
      });
    });

    // 状态栏避让高度（设置按钮的顶部留白）
    try {
      const mainWindow = windowStage.getMainWindowSync();
      const updateTopAvoid = (): void => {
        const systemArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
        const cutoutArea = mainWindow.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
        const topPx: number = Math.max(systemArea.topRect.height, cutoutArea.topRect.height);
        AppStorage.setOrCreate<number>('topRectHeight', topPx);
      };
      updateTopAvoid();
      mainWindow.on('avoidAreaChange', () => {
        updateTopAvoid();
      });
    } catch (err) {
      hilog.error(DOMAIN, 'dfaudio', 'Failed to get avoid area. Cause: %{public}s', JSON.stringify(err));
    }

    try {
      this.context.getApplicationContext().setColorMode(ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET);
    } catch (err) {
      hilog.error(DOMAIN, 'dfaudio', 'Failed to set colorMode. Cause: %{public}s', JSON.stringify(err));
    }
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, 'dfaudio', '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(DOMAIN, 'dfaudio', '%{public}s', 'Ability onForeground');
    // 广播回到前台：概览页据此触发启动/回前台的下载补扫（热启动不会重走 aboutToAppear）
    AppStorage.setOrCreate<number>('foregroundTick', Date.now());
  }

  onBackground(): void {
    hilog.info(DOMAIN, 'dfaudio', '%{public}s', 'Ability onBackground');
  }
}
