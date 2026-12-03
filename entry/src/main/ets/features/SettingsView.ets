import { AppAppearance } from '../foundation/AppAppearance';
import { UiStyles } from '../components/UiModifiers';
import { router } from '@kit.ArkUI';
import { promptAction } from '@kit.ArkUI';
import { AppInit } from '../foundation/AppInit';
import { AppContext } from '../foundation/AppContext';
import { SourceManager } from '../source/SourceManager';
import { UiTheme, UiSettingsRow, UiSectionHeading } from '../components/UiKit';
import BuildProfile from 'BuildProfile';

/**
 * Settings tab.
 *
 * Dart original: lib/features/settings/* (16 files, ~5.2k lines) - only the
 * entries the minimal loop needs are present. Every value goes through
 * Settings (preferences) so later modules can extend without a schema change.
 */
@Component
export struct SettingsView {
  @State private appearance: string = 'system';
  @State private appearanceSaving: boolean = false;
  private readonly appearanceModes: string[] = ['system', 'light', 'dark'];
  @State sourceCount: number = 0;
  @State initError: string = '';

  aboutToAppear(): void {
    AppContext.ensureInitialized(this.getUIContext().getHostContext());
    AppInit.init()
      .then(() => {
        this.initError = '';
        this.sourceCount = SourceManager.all().length;
        this.appearance = AppAppearance.current();
      })
      .catch((error: Object) => {
        // The Previewer does not show toasts reliably, so surface the failure
        // in the page itself - this is how a broken init becomes visible.
        this.initError = error instanceof Error ? error.message : String(error);
      });
  }

  private async chooseAppearance(index: number): Promise<void> {
    const mode = this.appearanceModes[index];
    if (mode === undefined || this.appearanceSaving) { return; }
    this.appearanceSaving = true;
    try {
      await AppAppearance.select(mode);
      this.appearance = mode;
    } catch (error) { promptAction.showToast({ message: '外观未修改，请重试' }); }
    finally { this.appearanceSaving = false; }
  }

  build() {
    Scroll() {
      Column() {
        if (this.initError.length > 0) {
          Column({ space: 6 }) {
            Text('初始化失败').fontSize(13).fontWeight(FontWeight.Medium).fontColor(UiTheme.danger)
            Text(this.initError).fontSize(12).fontColor(UiTheme.danger).lineHeight(18)
          }.alignItems(HorizontalAlign.Start).width('100%').padding(18)
            .backgroundColor(UiTheme.dangerSoft).borderRadius(UiTheme.cardRadius)
        }

        this.groupHeader('外观')
        Row({ space: 8 }) {
          ForEach(['跟随系统', '浅色', '深色'], (label: string, index: number) => {
            Button(label).attributeModifier(this.appearanceModes[index] === this.appearance ? UiStyles.primary : UiStyles.quiet)
              .layoutWeight(1).enabled(!this.appearanceSaving).onClick(() => { this.chooseAppearance(index); })
          }, (label: string) => label)
        }.width('100%').padding(12).backgroundColor(UiTheme.surface).borderRadius(UiTheme.cardRadius)

        this.groupHeader('阅读')
        Column() {
          UiSettingsRow({
            title: '阅读器设置', subtitle: '阅读模式、每屏图片与宽图拆分', icon: 'book',
            onTap: () => {
              router.pushUrl({ url: 'pages/ReaderSettingsPage' }).catch((error: Object) => {
                promptAction.showToast({ message: '打开阅读设置失败，请稍后重试' });
              });
            }
          })
        }.width('100%').backgroundColor(UiTheme.surface).borderRadius(UiTheme.cardRadius).clip(true)

        this.groupHeader('内容与存储')
        Column() {
          UiSettingsRow({
            title: '缓存管理', subtitle: '查看占用、设置上限与清理缓存', icon: 'folder', tint: UiTheme.warmInk, tone: UiTheme.warm, divider: true,
            onTap: () => {
              router.pushUrl({ url: 'pages/CacheSettingsPage' }).catch(() => {
                promptAction.showToast({ message: '打开缓存管理失败，请稍后重试' });
              });
            }
          })
          UiSettingsRow({
            title: '下载任务', subtitle: '管理已有漫画下载', icon: 'download', tint: UiTheme.success, tone: UiTheme.green,
            onTap: () => {
              router.pushUrl({ url: 'pages/DownloadsPage' }).catch((error: Object) => {
                promptAction.showToast({ message: String(error) });
              });
            }
          })
        }.width('100%').backgroundColor(UiTheme.surface).borderRadius(UiTheme.cardRadius).clip(true)

        this.groupHeader('漫画源与收藏')
        Column() {
          UiSettingsRow({
            title: '源管理', subtitle: `已注册 ${this.sourceCount} 个源`, icon: 'globe', divider: true,
            onTap: () => {
              router.pushUrl({ url: 'pages/SourceManagerPage' })
                .catch((error: Object) => {
                  promptAction.showToast({ message: `打开失败: ${error}` });
                });
            }
          })
          UiSettingsRow({
            title: '网络收藏', subtitle: '查看漫画源中的收藏', icon: 'bookmark', tint: UiTheme.warmInk, tone: UiTheme.warm, divider: true,
            onTap: () => {
              router.pushUrl({ url: 'pages/NetworkFavoritesPage' }).catch(() => {
                promptAction.showToast({ message: '打开网络收藏失败，请稍后重试' });
              });
            }
          })
          UiSettingsRow({
            title: '更新检查', subtitle: '查看书架漫画是否有新章节', icon: 'refresh', tint: UiTheme.success, tone: UiTheme.green,
            onTap: () => {
              router.pushUrl({ url: 'pages/FollowUpdatesPage' }).catch(() => {
                promptAction.showToast({ message: '打开本地收藏失败，请稍后重试' });
              });
            }
          })
        }.width('100%').backgroundColor(UiTheme.surface).borderRadius(UiTheme.cardRadius).clip(true)

        this.groupHeader('关于')
        Column() {
          Column({ space: 6 }) {
            Text('VenHM').fontSize(16).fontWeight(FontWeight.Medium).fontColor(UiTheme.ink)
            Text(`v${BuildProfile.VERSION_NAME} · 构建 ${BuildProfile.BUILD_STAMP}`).fontSize(13).fontColor(UiTheme.secondary)
            Text('GPL-3.0').fontSize(12).fontColor(UiTheme.secondary)
          }.alignItems(HorizontalAlign.Start).width('100%').padding(18)
          if (BuildProfile.DEBUG) {
            UiSettingsRow({ title: '开发者设置', subtitle: '诊断与自检', icon: 'info', onTap: () => {
              router.pushUrl({ url: 'pages/UsabilityPage' }).catch(() => {
                promptAction.showToast({ message: '打开开发者设置失败' });
              });
            } })
          }
        }.width('100%').backgroundColor(UiTheme.surface).borderRadius(UiTheme.cardRadius).clip(true)
      }.width('100%').padding({ left: UiTheme.gutter, right: UiTheme.gutter, bottom: UiTheme.bottomInset })
    }.width('100%').height('100%').backgroundColor(UiTheme.page).scrollBar(BarState.Off)
  }

  @Builder
  groupHeader(title: string) {
    UiSectionHeading({ title: title })
  }
}
