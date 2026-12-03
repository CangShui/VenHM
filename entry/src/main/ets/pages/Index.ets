import { UiLayout } from '../components/UiLayout';
import { router } from '@kit.ArkUI';
import { HomeView } from '../features/HomeView';
import { BookshelfView } from '../features/BookshelfView';
import { ExploreView } from '../features/ExploreView';
import { CategoryView } from '../features/CategoryView';
import { AppInit } from '../foundation/AppInit';
import { AppContext } from '../foundation/AppContext';
import { Log } from '../foundation/Log';
import { VeneraUiDialog } from '../components/UiDialog';
import { UiBridge } from '../source/UiBridge';
import { UiTheme, UiIcon } from '../components/UiKit';
import { SettingsView } from '../features/SettingsView';
import { ShelfCommands } from '../features/ShelfCommands';

/** Top-level destinations stay in the same tab shell. */
@Entry
@Component
struct Index {
  @State private wide: boolean = false;
  @State currentIndex: number = 0;
  @State private hostRevision: number = 0;
  @State private hostVisible: boolean = true;
  private tabsController: TabsController = new TabsController();

  aboutToAppear(): void {
    // EntryAbility normally registers the context in onCreate(); the Previewer
    // does not run that lifecycle, so fall back to the UI host context.
    AppContext.ensureInitialized(this.getUIContext().getHostContext());
    // A @Builder needs its owning ViewPU. A standalone closure installed by
    // AppInit has no owner and crashes inside observeComponentCreation2.
    UiBridge.registerBuilder((): void => this.sourceDialog(), this.getUIContext());
    AppInit.init().catch((error: Object) => {
      Log.error('Index', `init failed: ${error}`);
    });
  }

  onPageShow(): void { this.hostVisible = true; this.hostRevision++; }
  onPageHide(): void { this.hostVisible = false; }

  @Builder
  sourceDialog() {
    VeneraUiDialog()
  }

  private openPage(url: string): void {
    router.pushUrl({ url: url }).catch((error: Object) => {
      Log.error('Index', `cannot open ${url}: ${error}`);
    });
  }

  @Builder
  topBar() {
    Row({ space: 10 }) {
      Column({ space: 4 }) {
        Text(this.currentIndex === 1 ? '我的书架' : this.currentIndex === 2 ? '发现漫画' :
          this.currentIndex === 3 ? '漫画分类' : this.currentIndex === 4 ? '设置' : 'VenHM')
          .fontSize(22).fontWeight(FontWeight.Bold).fontColor(UiTheme.ink).maxLines(1)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      Button({ type: ButtonType.Circle }) { UiIcon({ name: 'history', iconSize: 21 }) }
        .width(44).height(44).backgroundColor(UiTheme.surface).accessibilityText('历史').id('action_history')
        .onClick(() => { this.openPage('pages/HistoryPage'); })
      Button({ type: ButtonType.Circle }) { UiIcon({ name: 'plus', iconSize: 21 }) }
        .width(44).height(44).backgroundColor(UiTheme.surface).accessibilityText('新建收藏夹').id('action_new_folder')
        .visibility(this.currentIndex === 1 ? Visibility.Visible : Visibility.None)
        .onClick(() => { ShelfCommands.newFolder(); })
      Button({ type: ButtonType.Circle }) { UiIcon({ name: 'search', iconSize: 21 }) }
        .width(44).height(44).backgroundColor(UiTheme.surface).accessibilityText('搜索').id('action_search')
        .onClick(() => { this.openPage('pages/SearchPage'); })
    }.width('100%').padding({ left: 20, right: 20, top: 4, bottom: 8 })
  }

  @Builder
  tabBar(title: string, index: number) {
    Text(title).fontSize(12).fontColor(this.currentIndex === index ? UiTheme.accent : UiTheme.muted)
  }

  @Builder
  navigationItem(title: string, icon: string, index: number) {
    Button({ type: ButtonType.Normal }) {
      Column({ space: 5 }) {
        UiIcon({ name: icon, iconSize: 24, color: this.currentIndex === index ? UiTheme.accent : UiTheme.secondary })
        Text(title).fontSize(11).fontWeight(this.currentIndex === index ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(this.currentIndex === index ? UiTheme.accent : UiTheme.secondary)
      }.width('100%').height(62).justifyContent(FlexAlign.Center)
    }.layoutWeight(1).height(62).borderRadius(24)
      .backgroundColor(this.currentIndex === index ? UiTheme.accentSoft : Color.Transparent)
      .accessibilityText(title).id(`tab_${index}`)
      .onClick(() => { this.currentIndex = index; this.tabsController.changeIndex(index); })
  }

  @Builder
  floatingNavigation() {
    Row({ space: 2 }) {
      this.navigationItem('首页', 'home', 0)
      this.navigationItem('书架', 'layers', 1)
      this.navigationItem('探索', 'globe', 2)
      this.navigationItem('分类', 'grid', 3)
      this.navigationItem('设置', 'settings', 4)
    }.width('91%').constraintSize({ maxWidth: 440 }).padding(7).height(76)
      .backgroundColor(UiTheme.surface).borderRadius(32)
      .border({ width: 1, color: '#F0F2F6' })
      .shadow({ radius: 24, color: '#140F203A', offsetY: 8 }).margin({ bottom: 16 })
  }

  @Builder
  railItem(title: string, icon: string, index: number) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 10 }) {
        UiIcon({ name: icon, iconSize: 22, color: this.currentIndex === index ? UiTheme.accent : UiTheme.secondary })
        Text(title).fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(this.currentIndex === index ? UiTheme.accent : UiTheme.ink)
      }.width('100%').padding({ left: 12, right: 8 })
    }.height(48).width('100%').borderRadius(12)
      .backgroundColor(this.currentIndex === index ? UiTheme.accentSoft : Color.Transparent)
      .accessibilityText(title).onClick(() => { this.currentIndex = index; this.tabsController.changeIndex(index); })
  }

  @Builder
  navigationRail() {
    Column({ space: 6 }) {
      Text('VenHM').width('100%').fontSize(21).fontWeight(FontWeight.Bold).fontColor(UiTheme.ink)
        .padding({ left: 12, top: 10, bottom: 12 })
      this.railItem('首页', 'home', 0)
      this.railItem('书架', 'layers', 1)
      this.railItem('探索', 'globe', 2)
      this.railItem('分类', 'grid', 3)
      this.railItem('设置', 'settings', 4)
    }.width(136).height('100%').padding(12).backgroundColor(UiTheme.surface)
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Row() {
        if (this.wide) { this.navigationRail() }
        Column() {
        this.topBar()
        Tabs({ barPosition: BarPosition.End, controller: this.tabsController, index: this.currentIndex }) {
          TabContent() {
            HomeView({
              hostRevision: this.hostRevision, active: this.hostVisible && this.currentIndex === 0,
              onOpenTab: (index: number) => {
                this.currentIndex = index;
                this.tabsController.changeIndex(index);
              }
            })
          }.tabBar(this.tabBar('首页', 0))
          TabContent() { BookshelfView({ hostRevision: this.hostRevision, active: this.hostVisible && this.currentIndex === 1 }) }.tabBar(this.tabBar('收藏', 1))
          TabContent() { ExploreView({ hostRevision: this.hostRevision }) }.tabBar(this.tabBar('探索', 2))
          TabContent() { CategoryView({ hostRevision: this.hostRevision }) }.tabBar(this.tabBar('分类', 3))
          TabContent() { SettingsView() }.tabBar(this.tabBar('设置', 4))
        }.barHeight(0).scrollable(false).onChange((index: number) => { this.currentIndex = index; })
          .width('100%').layoutWeight(1)
        }.layoutWeight(1).height('100%')
      }.width('100%').height('100%')
      if (!this.wide) { this.floatingNavigation() }
    }.width('100%').height('100%').backgroundColor(UiTheme.page)
      .onAreaChange((_old: Area, area: Area) => { this.wide = UiLayout.wide(Number(area.width)); })
  }
}
