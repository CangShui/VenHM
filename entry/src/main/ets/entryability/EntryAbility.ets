import { AbilityConstant, Configuration, ConfigurationConstant, UIAbility, Want } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { AppContext } from '../foundation/AppContext';
import { Log } from '../foundation/Log';
import { DownloadQueue } from '../features/DownloadQueue';
import { ImageLoader } from '../network/ImageLoader';

const DOMAIN = 0x0000;
export default class EntryAbility extends UIAbility {
  private mainWindow?: window.Window;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    AppContext.init(this.context);
    Log.info('EntryAbility', 'onCreate');
  }

  /** Let ArkUI inset ordinary pages; the reader takes ownership of fullscreen separately. */
  private applyWindowLayout(windowStage: window.WindowStage): void {
    try {
      const main = windowStage.getMainWindowSync();
      main.setWindowLayoutFullScreen(false).catch((error: Object) => {
        Log.warn('EntryAbility', `inset layout unavailable: ${error}`);
      });
      this.mainWindow = main;
      this.onConfigurationUpdate(this.context.config);
    } catch (error) {
      // A platform that refuses this still gets a fully usable inset window.
      Log.warn('EntryAbility', `immersive layout unavailable: ${error}`);
    }
  }

  onConfigurationUpdate(config: Configuration): void {
    const dark = config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    AppStorage.setOrCreate('venhmDark', dark);
    const canvas = dark ? '#14161B' : '#F4F5F8';
    const text = dark ? '#EFF2F8' : '#171A21';
    const main = this.mainWindow;
    if (main === undefined) { return; }
    try {
      main.setWindowBackgroundColor(canvas);
      main.setWindowSystemBarProperties({
        statusBarColor: canvas, navigationBarColor: canvas, statusBarContentColor: text, navigationBarContentColor: text
      }).catch((): void => { Log.warn('EntryAbility', '无法调整系统栏颜色'); });
    } catch (error) { Log.warn('EntryAbility', '无法调整窗口背景颜色'); }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.applyWindowLayout(windowStage);
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, 'VenHM', 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      Log.info('EntryAbility', 'content loaded');
    });
  }

  onWindowStageDestroy(): void {
    this.mainWindow = undefined;
    Log.info('EntryAbility', 'onWindowStageDestroy');
  }

  onForeground(): void {
    // Async now: it may acquire/release the native background-transfer lease.
    DownloadQueue.setForeground(true).catch((error: Object) => {
      Log.warn('EntryAbility', `foreground download state failed: ${error}`);
    });
    Log.info('EntryAbility', 'onForeground');
  }

  onBackground(): void {
    // Without an accepted DATA_TRANSFER lease this pauses; it never resumes by itself.
    DownloadQueue.setForeground(false).catch((error: Object) => {
      Log.warn('EntryAbility', `background download state failed: ${error}`);
    });
    Log.info('EntryAbility', 'onBackground');
  }

  onDestroy(): void {
    Log.info('EntryAbility', 'onDestroy');
    DownloadQueue.shutdown('UIAbility 销毁').catch((error: Object) => {
      Log.warn('EntryAbility', `download shutdown failed: ${error}`);
    });
  }

  /** Notification tap opens the download list; it must never auto-resume tasks. */
  private routeFromWant(want: Want): void {
    if (want?.parameters?.['openDownloads'] !== true) { return; }
    router.pushUrl({ url: 'pages/DownloadsPage' }).catch((error: Object) => {
      Log.warn('EntryAbility', `open downloads failed: ${error}`);
    });
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.routeFromWant(want);
  }

  onMemoryLevel(level: AbilityConstant.MemoryLevel): void {
    if (level === AbilityConstant.MemoryLevel.MEMORY_LEVEL_LOW ||
        level === AbilityConstant.MemoryLevel.MEMORY_LEVEL_CRITICAL ||
        level === AbilityConstant.MemoryLevel.MEMORY_LEVEL_BACKGROUND_LOW ||
        level === AbilityConstant.MemoryLevel.MEMORY_LEVEL_BACKGROUND_CRITICAL) {
      ImageLoader.onMemoryPressure();
    }
  }
}
