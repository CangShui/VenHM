import { UiLayout } from '../components/UiLayout';
import { UiTheme, UiIcon } from '../components/UiKit';
import { UiStyles } from '../components/UiModifiers';
import { router } from '@kit.ArkUI';
import { promptAction } from '@kit.ArkUI';
import { Comic } from '../model/Comic';
import { ComicDetailsParams } from '../model/RouteParams';
import { FavoriteFolder, FavoriteItem, FavoritesDao } from '../storage/FavoritesDao';
import { SourceManager } from '../source/SourceManager';
import { ComicCell, EmptyView, ErrorView, LoadingView } from '../components/ComicWidgets';
import { AppInit } from '../foundation/AppInit';
import { Log } from '../foundation/Log';
import { ShelfCommands } from './ShelfCommands';
import { LocalLibrarySignal } from './LocalLibrarySignal';

/**
 * Bookshelf tab.
 *
 * Dart original: lib/features/favorites/local_favorites_page.dart plus
 * favorite_actions.dart (folder create/rename/delete, reorder, move and copy).
 * Drag-and-drop reordering is replaced by explicit up/down actions because
 * ArkUI list dragging is not wired yet; the resulting order semantics match
 * Dart's `reorder` (display_order = list index).
 */
@Component
export struct BookshelfView {
  @State private coverColumns: number = 3;
  @State segmentIndex: number = 0;
  @State folders: FavoriteFolder[] = [];
  @State currentFolder: string = '';
  @State favorites: FavoriteItem[] = [];
  @State localComics: Comic[] = [];
  @State loading: boolean = true;
  @State error: string = '';
  @State panelMode: string = '';
  @State draft: string = '';
  @State panelError: string = '';
  @State busy: boolean = false;
  @State private selecting: boolean = false;
  @State private selection: string[] = [];
  @State private transferAction: string = '';
  @State private destination: string = '';
  @State private shelfQuery: string = '';
  @State private sortByName: boolean = false;

  @Prop @Watch('onHostChanged') hostRevision: number = 0;
  @Prop @Watch('onHostChanged') active: boolean = true;
  private visible: boolean = false;
  private appeared: boolean = false;
  private refreshToken: number = 0;
  private disposed: boolean = false;
  private reloadToken: number = 0;
  private localToken: number = 0;
  private readonly onChanged: () => void = () => {
    if (!this.disposed && this.visible && !this.busy) {
      this.reloadFavorites();
    }
  };
  private readonly onLocalLibraryChanged: () => void = () => { this.reloadLocalComics('本地文件变更'); };
  private readonly onNewFolderCommand: () => void = () => { this.openNewFolderEditor(); };

  aboutToAppear(): void {
    this.appeared = true;
    this.disposed = false;
    this.visible = this.active;
    FavoritesDao.addListener(this.onChanged);
    LocalLibrarySignal.addListener(this.onLocalLibraryChanged);
    ShelfCommands.addListener(this.onNewFolderCommand);
    this.refresh();
  }

  private canPublishLocalComics(token: number): boolean {
    return this.appeared && !this.disposed && this.active && this.visible && token === this.localToken;
  }

  private async reloadLocalComics(reason: string): Promise<void> {
    const token = ++this.localToken;
    const trace = `shelf-local-${Date.now()}-${token}`;
    Log.audit(trace, '本地书架刷新请求', `触发原因=${reason}；原有漫画=${this.localComics.length}`);
    if (!this.canPublishLocalComics(token)) {
      Log.audit(trace, '本地书架刷新跳过', '书架当前不可见，不读取目录');
      return;
    }
    try {
      await AppInit.init();
      if (!this.canPublishLocalComics(token)) {
        Log.audit(trace, '本地书架刷新跳过', '初始化完成时书架已隐藏或已有更新的请求，不读取目录');
        return;
      }
      const local = SourceManager.find('local');
      const explore = local?.explorePages[0];
      if (explore === undefined || explore.loadPage === undefined) {
        throw new Error('本地漫画源不可用');
      }
      Log.audit(trace, '本地书架扫描目录', '重新读取本地漫画目录，不查询收藏夹');
      const result = await explore.loadPage(1);
      if (!this.canPublishLocalComics(token)) {
        Log.audit(trace, '本地书架刷新结果丢弃', '书架已隐藏或已有更新的请求，不覆盖列表');
        return;
      }
      this.localComics = result.data;
      Log.audit(trace, '本地书架刷新完成', `已更新漫画=${this.localComics.length}`);
    } catch (error) {
      Log.audit(trace, '本地书架刷新失败', '保留现有列表，可重新刷新');
      Log.warn('BookshelfView', `local comics refresh failed: ${error}`);
      if (reason === '手动刷新' && this.canPublishLocalComics(token) && this.segmentIndex === 1) {
        promptAction.showToast({ message: '本地漫画刷新失败，请重试' });
      }
    }
  }

  private refreshCurrentSegment(): Promise<void> {
    return this.segmentIndex === 1 ? this.reloadLocalComics('手动刷新') : this.refresh();
  }

  private selectSegment(index: number): void {
    if (this.busy) { return; }
    this.closeSelection();
    const enteringLocal = index === 1 && this.segmentIndex !== 1;
    this.segmentIndex = index;
    if (enteringLocal) { this.reloadLocalComics('切换到本地漫画'); }
  }

  private onHostChanged(): void {
    this.visible = this.active;
    this.localToken++; this.reloadToken++; this.refreshToken++;
    if (this.appeared && !this.disposed && this.active) { this.refresh(); }
  }

  onPageShow(): void {
    this.visible = true;
    this.refresh();
  }

  onPageHide(): void {
    this.visible = false;
    this.localToken++; this.reloadToken++; this.refreshToken++;
  }

  aboutToDisappear(): void {
    this.appeared = false;
    this.refreshToken++;
    this.disposed = true;
    this.visible = false;
    this.reloadToken++;
    this.localToken++;
    FavoritesDao.removeListener(this.onChanged);
    LocalLibrarySignal.removeListener(this.onLocalLibraryChanged);
    ShelfCommands.removeListener(this.onNewFolderCommand);
  }

  async refresh(): Promise<void> {
    const request = ++this.refreshToken;
    if (!this.appeared || this.disposed || !this.active || !this.visible) { return; }
    this.error = '';
    try {
      // Index.aboutToAppear() kicks AppInit off without awaiting it, so a tab
      // can be built before preferences/RDB are ready. Awaiting here is a no-op
      // once initialization has completed.
      await AppInit.init();
      if (!this.appeared || this.disposed || !this.active || !this.visible || request !== this.refreshToken) { return; }
      await Promise.all([this.reloadFavorites(), this.reloadLocalComics('书架载入')]);
    } catch (error) {
      if (!this.appeared || this.disposed || !this.active || !this.visible || request !== this.refreshToken) { return; }
      this.error = error instanceof Error ? error.message : String(error);
      Log.error('BookshelfView', this.error);
    } finally {
      if (request === this.refreshToken && this.appeared) { this.loading = false; }
    }
  }

  private async reloadFavorites(): Promise<void> {
    const token = ++this.reloadToken;
    if (!this.appeared || this.disposed || !this.active || !this.visible) { return; }
    const folders = await FavoritesDao.listFolders();
    if (!this.appeared || this.disposed || !this.active || !this.visible || token !== this.reloadToken) {
      return;
    }
    this.folders = folders;
    // Keep the selection when it still exists; otherwise fall back to the first.
    if (folders.length > 0 && !folders.some((f: FavoriteFolder) => f.name === this.currentFolder)) {
      this.currentFolder = folders[0].name;
    }
    const items = await FavoritesDao.list(this.currentFolder);
    if (!this.appeared || this.disposed || !this.active || !this.visible || token !== this.reloadToken) {
      return;
    }
    this.favorites = items;
    if (this.selecting) {
      this.selection = this.selection.filter((key: string) => items.some((item: FavoriteItem) => this.keyOf(item) === key));
    }
  }

  private keyOf(item: FavoriteItem): string {
    return this.comicKey(item);
  }

  private comicKey(item: Comic): string { return JSON.stringify([item.sourceKey, item.id]); }

  private filteredComics(items: Comic[]): Comic[] {
    const query = this.shelfQuery.trim().toLowerCase();
    const result = items.filter((item: Comic) =>
      item.title.toLowerCase().includes(query) || item.subtitle.toLowerCase().includes(query));
    if (this.sortByName) { result.sort((a: Comic, b: Comic): number => a.title.localeCompare(b.title)); }
    return result;
  }

  private closeSelection(): void {
    if (this.busy) { return; }
    this.selecting = false;
    this.selection = [];
    this.transferAction = '';
  }

  private comicTap(item: Comic, local: boolean): void {
    if (this.busy) { return; }
    if (!this.selecting || local) { this.openComic(item, local ? 'local' : item.sourceKey); return; }
    const key = this.comicKey(item);
    this.selection = this.selection.includes(key) ? this.selection.filter((value: string) => value !== key) :
      this.selection.concat([key]);
  }

  private destinations(): FavoriteFolder[] {
    return this.folders.filter((item: FavoriteFolder) => item.name !== this.currentFolder);
  }

  private beginTransfer(action: string): void {
    if (this.busy || this.selection.length === 0) { return; }
    const targets = this.destinations();
    if (targets.length === 0) { promptAction.showToast({ message: '请先新建一个收藏夹' }); return; }
    this.destination = targets[0].name;
    this.transferAction = action;
  }

  private confirmRemoveSelected(): void {
    const folder = this.currentFolder;
    const count = this.selection.length;
    if (count === 0 || this.busy) { return; }
    this.getUIContext().showAlertDialog({
      title: `移出这 ${count} 部漫画？`,
      message: '只移出当前收藏夹，不删除下载、阅读记录或其他收藏夹中的副本。',
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '移出', action: () => {
        if (this.currentFolder === folder && this.selecting) { this.runBatch('remove'); }
      } }
    });
  }

  private async runBatch(action: string): Promise<void> {
    if (this.busy || !this.selecting) { return; }
    const items = this.favorites.filter((item: FavoriteItem) => this.selection.includes(this.keyOf(item)));
    if (items.length === 0) { return; }
    const folder = this.currentFolder;
    const target = this.destination;
    if (action !== 'remove' && !this.destinations().some((item: FavoriteFolder) => item.name === target)) { return; }
    this.busy = true;
    const trace = `shelf-batch-${Date.now()}`;
    Log.audit(trace, '收藏夹批量操作', `操作=${action}；数量=${items.length}；不涉及下载文件`);
    try {
      let done: number = items.length;
      if (action === 'remove') { await FavoritesDao.batchDelete(folder, items); }
      else if (action === 'move') { done = await FavoritesDao.batchMove(folder, target, items); }
      else { done = await FavoritesDao.batchCopy(folder, target, items); }
      Log.audit(trace, '收藏夹保存完成', `更新=${done}；重复项=${items.length - done}`);
      if (!this.disposed) {
        this.selection = []; this.selecting = false; this.transferAction = '';
        promptAction.showToast({ message: done < items.length ?
          `已处理 ${done} 部，${items.length - done} 部已在目标收藏夹` : `已处理 ${done} 部漫画` });
        await this.reloadFavorites();
      }
    } catch (error) {
      Log.audit(trace, '收藏夹保存失败', '保留选择，允许重试');
      if (!this.disposed) { promptAction.showToast({ message: '未能保存，请重试' }); }
    } finally { this.busy = false; }
  }

  private currentFolderLabel(): string {
    const match = this.folders.filter((item: FavoriteFolder) => item.name === this.currentFolder);
    return match.length > 0 ? match[0].displayName : '默认收藏夹';
  }

  private openComic(comic: Comic, sourceKey: string): void {
    const params: ComicDetailsParams = {
      sourceKey: sourceKey,
      comicId: comic.id,
      title: comic.title,
      cover: comic.cover
    };
    router.pushUrl({ url: 'pages/ComicDetailsPage', params: params })
      .catch((error: Object) => {
        promptAction.showToast({ message: `打开失败: ${error}` });
      });
  }

  /** Opened from the shared "+" button; also resets any half-typed rename. */
  private openNewFolderEditor(): void {
    this.panelMode = 'new';
    this.draft = '';
    this.panelError = '';
  }

  /** Long press on a folder chip: the destructive/reorder actions live here. */
  private async folderMenu(folder: FavoriteFolder): Promise<void> {
    if (this.busy || this.selecting) { return; }
    this.currentFolder = folder.name;
    this.panelMode = '';
    this.reloadFavorites();
    const name = folder.displayName;
    try {
      const result = await promptAction.showActionMenu({
        title: name,
        buttons: [
          { text: '重命名', color: '#0A59F7' },
          { text: '前移', color: '#0A59F7' },
          { text: '后移', color: '#0A59F7' },
          { text: '删除此收藏夹', color: '#D93025' }
        ]
      });
      if (folder.name.length === 0 && (result.index === 0 || result.index === 3)) {
        promptAction.showToast({ message: '默认收藏夹不能重命名或删除' });
        return;
      }
      if (result.index === 0) {
        this.panelMode = 'rename';
        this.draft = folder.name;
        this.panelError = '';
      } else if (result.index === 1) {
        this.moveFolder(-1);
      } else if (result.index === 2) {
        this.moveFolder(1);
      } else if (result.index === 3) {
        this.confirmDeleteFolder();
      }
    } catch (error) { /* user cancelled the long-press menu */ }
  }

  // ---- folder operations ----

  private async createFolder(): Promise<void> {
    const name = this.draft.trim();
    if (name.length === 0) {
      this.panelError = '收藏夹名不能为空';
      return;
    }
    try {
      await FavoritesDao.createFolder(name);
      this.currentFolder = name;
      this.draft = '';
      this.panelError = '';
      this.panelMode = '';
      await this.reloadFavorites();
      promptAction.showToast({ message: `已创建「${name}」` });
    } catch (error) {
      this.panelError = error instanceof Error ? error.message : String(error);
    }
  }

  private async renameFolder(): Promise<void> {
    const name = this.draft.trim();
    if (name.length === 0) {
      this.panelError = '收藏夹名不能为空';
      return;
    }
    try {
      const before = this.currentFolder;
      await FavoritesDao.renameFolder(before, name);
      this.currentFolder = name;
      this.draft = '';
      this.panelError = '';
      this.panelMode = '';
      await this.reloadFavorites();
      promptAction.showToast({ message: '已重命名' });
    } catch (error) {
      this.panelError = error instanceof Error ? error.message : String(error);
    }
  }

  private async confirmDeleteFolder(): Promise<void> {
    const label = this.currentFolderLabel();
    try {
      const result = await promptAction.showDialog({
        title: `删除收藏夹「${label}」`,
        message: '该收藏夹及其中的收藏记录会被删除，漫画源中的漫画本身不受影响。删除后无法恢复。',
        buttons: [
          { text: '取消', color: '#666666' },
          { text: '删除收藏夹', color: '#D93025' }
        ]
      });
      if (result.index !== 1) {
        return;
      }
      await FavoritesDao.deleteFolder(this.currentFolder);
      this.currentFolder = '';
      await this.reloadFavorites();
      promptAction.showToast({ message: '已删除收藏夹' });
    } catch (error) {
      promptAction.showToast({ message: `删除失败: ${error}` });
    }
  }

  private async moveFolder(offset: number): Promise<void> {
    const names = this.folders.map((item: FavoriteFolder) => item.name);
    const index = names.indexOf(this.currentFolder);
    const next = index + offset;
    if (index < 0 || next < 0 || next >= names.length) {
      promptAction.showToast({ message: offset > 0 ? '已经在最后' : '已经在最前' });
      return;
    }
    const reordered = names.slice();
    const moved = reordered.splice(index, 1)[0];
    reordered.splice(next, 0, moved);
    try {
      await FavoritesDao.updateFolderOrder(reordered);
      await this.reloadFavorites();
    } catch (error) {
      promptAction.showToast({ message: `排序失败: ${error}` });
    }
  }

  // ---- comic operations ----

  @Builder
  folderBar() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.folders, (folder: FavoriteFolder) => {
          Text(`${folder.displayName}（${folder.count}）`)
            .fontSize(13)
            .fontColor(this.currentFolder === folder.name ? UiTheme.accent : UiTheme.secondary)
            .fontWeight(this.currentFolder === folder.name ? FontWeight.Medium : FontWeight.Normal)
            .padding({ left: 20, right: 20, top: 6, bottom: 6 })
            .backgroundColor(this.currentFolder === folder.name ? UiTheme.accentSoft : UiTheme.control)
            .borderRadius(18)
            .onClick(() => {
              if (this.busy) { return; }
              this.closeSelection();
              this.currentFolder = folder.name;
              this.panelMode = '';
              this.reloadFavorites();
            })
            .gesture(LongPressGesture({ repeat: false }).onAction(() => { this.folderMenu(folder); }))
        }, (folder: FavoriteFolder) => folder.name)
      }
      .padding({ left: 20, right: 20 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(44)
  }

  @Builder
  segmentBar() {
    Row({ space: 8 }) {
      this.segmentButton('收藏', 0)
      this.segmentButton('本地漫画', 1)
      Blank()
      Button('刷新').attributeModifier(UiStyles.secondary)
        .fontSize(13)
        .height(44)
        .backgroundColor(UiTheme.control)
        .fontColor(UiTheme.ink)
        .onClick(() => { this.refreshCurrentSegment(); })
      Button('更多').attributeModifier(UiStyles.quiet).bindMenu([
        { value: '下载任务', action: () => { this.openShelfPage('pages/DownloadsPage'); } },
        { value: '更新检查', action: () => { this.openShelfPage('pages/FollowUpdatesPage'); } },
        { value: '网络收藏', action: () => { this.openShelfPage('pages/NetworkFavoritesPage'); } }
      ])
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 8 })
  }

  @Builder
  segmentButton(title: string, index: number) {
    Text(title)
      .fontSize(14)
      .fontColor(this.segmentIndex === index ? UiTheme.accent : UiTheme.secondary)
      .fontWeight(this.segmentIndex === index ? FontWeight.Medium : FontWeight.Normal)
      .height(44).textAlign(TextAlign.Center).padding({ left: 10, right: 10 })
      .backgroundColor(this.segmentIndex === index ? UiTheme.accentSoft : Color.Transparent)
      .borderRadius(18)
      .onClick(() => { this.selectSegment(index); })
  }

  private openShelfPage(url: string): void {
    router.pushUrl({ url: url }).catch(() => { promptAction.showToast({ message: '无法打开该页面' }); });
  }

  @Builder
  shelfActions() {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        TextInput({ placeholder: '搜书名或作者', text: this.shelfQuery }).height(44).layoutWeight(1)
          .backgroundColor(UiTheme.surface).onChange((text: string) => { this.shelfQuery = text; })
        Button(this.sortByName ? '按书名' : '默认排序').attributeModifier(UiStyles.quiet)
          .onClick(() => { this.sortByName = !this.sortByName; })
        if (this.segmentIndex === 0 && this.favorites.length > 0) {
          Button(this.selecting ? '结束选择' : '多选').attributeModifier(this.selecting ? UiStyles.primary : UiStyles.quiet)
            .onClick(() => { if (this.selecting) { this.closeSelection(); } else { this.selecting = true; } })
        }
      }.width('100%')
      if (this.selecting) {
        Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
          Text(`已选 ${this.selection.length} 部`).fontSize(14).fontColor(UiTheme.ink).margin({ right: 8 })
          Button('选中显示项').attributeModifier(UiStyles.quiet).onClick(() => {
            const keys = this.filteredComics(this.favorites).map((item: Comic) => this.comicKey(item));
            this.selection = Array.from(new Set<string>(this.selection.concat(keys)));
          })
          Button('移动').attributeModifier(UiStyles.quiet).enabled(this.selection.length > 0)
            .onClick(() => { this.beginTransfer('move'); })
          Button('复制').attributeModifier(UiStyles.quiet).enabled(this.selection.length > 0)
            .onClick(() => { this.beginTransfer('copy'); })
          Button('移出').attributeModifier(UiStyles.danger).enabled(this.selection.length > 0)
            .onClick(() => { this.confirmRemoveSelected(); })
        }.width('100%')
        if (this.transferAction.length > 0) {
          Row({ space: 8 }) {
            Select(this.destinations().map((folder: FavoriteFolder): SelectOption => ({ value: folder.displayName })))
              .selected(this.destinations().findIndex((folder: FavoriteFolder) => folder.name === this.destination))
              .value(this.destinations().find((folder: FavoriteFolder) => folder.name === this.destination)?.displayName ?? '选择收藏夹')
              .layoutWeight(1).onSelect((index: number) => {
                const folder = this.destinations()[index];
                if (folder !== undefined) { this.destination = folder.name; }
              })
            Button(this.transferAction === 'move' ? '移动到此处' : '复制到此处').attributeModifier(UiStyles.primary)
              .onClick(() => { this.runBatch(this.transferAction); })
          }.width('100%')
        }
      }
    }.width('100%').padding({ left: 20, right: 20, bottom: 8 }).enabled(!this.busy)
  }

  @Builder
  panel() {
    Column({ space: 8 }) {
      if (this.panelMode === 'new' || this.panelMode === 'rename') {
        Column({ space: 12 }) {
          TextInput({
            placeholder: this.panelMode === 'new' ? '新收藏夹名称' : '新的收藏夹名称',
            text: this.draft
          })
            .width('100%').height(48).fontSize(14).backgroundColor(UiTheme.control).borderRadius(15)
            .onChange((value: string) => { this.draft = value; })
          Button(this.panelMode === 'new' ? '创建' : '保存').attributeModifier(UiStyles.primary).width('100%')
            .fontSize(14).height(44)
            .onClick(() => {
              if (this.panelMode === 'new') {
                this.createFolder();
              } else {
                this.renameFolder();
              }
            })
          Button('取消').attributeModifier(UiStyles.secondary)
            .fontSize(13).height(44)
            .backgroundColor(UiTheme.control).fontColor(UiTheme.ink)
            .onClick(() => { this.panelMode = ''; this.panelError = ''; })
        }
        .width('100%')
      }
      if (this.panelError.length > 0) {
        Text(this.panelError).fontSize(12).fontColor(UiTheme.danger).width('100%')
      }
    }
    .width('calc(100% - 40vp)')
    .padding(16)
    .backgroundColor(UiTheme.surface).borderRadius(24).margin({ left: 20, right: 20, bottom: 12 })
  }

  @Builder
  comicGrid(isLocal: boolean) {
    Grid() {
      // Read the current @State inside ForEach so an existing grid updates in place.
      ForEach(this.filteredComics(isLocal ? this.localComics : this.favorites), (item: Comic) => {
        GridItem() {
          if (isLocal) {
            ComicCell({
              title: item.title,
              subtitle: item.subtitle,
              coverUrl: item.cover,
              sourceKey: 'local',
              comicId: item.id,
              onTapCell: () => {
                this.openComic(item, 'local');
              }
            })
          } else {
            Stack({ alignContent: Alignment.TopEnd }) {
            ComicCell({
              title: item.title,
              subtitle: item.subtitle,
              coverUrl: item.cover,
              sourceKey: item.sourceKey,
              comicId: item.id,
              onTapCell: () => { this.comicTap(item, false); }
            })
            if (this.selecting) {
              Text(this.selection.includes(this.comicKey(item)) ? '已选' : '选择')
                .fontSize(12).fontColor(UiTheme.ink).padding(6)
                .backgroundColor(this.selection.includes(this.comicKey(item)) ? UiTheme.accentSoft : UiTheme.surface)
                .borderRadius(8).margin(6).hitTestBehavior(HitTestMode.None)
            }
            }.width('100%')
          }
        }
      }, (item: Comic) => `${isLocal ? 'local' : item.sourceKey}@${item.id}`)
      GridItem() { Column().height(UiTheme.bottomInset) }.columnStart(0).columnEnd(this.coverColumns - 1)
    }
    .columnsTemplate(UiLayout.grid(this.coverColumns))
          .onAreaChange((_old: Area, area: Area) => { this.coverColumns = UiLayout.coverColumns(Number(area.width)); })
    .columnsGap(10)
    .rowsGap(14)
    .padding({ left: 20, right: 20 })
    .width('100%')
    .layoutWeight(1)
  }

  build() {
    Column() {
      this.segmentBar()

      if (this.segmentIndex === 0 && this.loading) {
        LoadingView({ message: '正在加载书架…' })
          .layoutWeight(1)
      } else if (this.segmentIndex === 0 && this.error.length > 0) {
        ErrorView({
          message: this.error,
          onRetry: () => {
            this.refresh();
          }
        })
          .layoutWeight(1)
      } else if (this.segmentIndex === 0) {
        this.folderBar()
        this.shelfActions()
        if (this.panelMode.length > 0) {
          this.panel()
        }
        if (this.favorites.length === 0) {
          EmptyView({ message: '这个收藏夹还是空的。在漫画详情页点「收藏」即可加入。' })
            .layoutWeight(1)
        } else if (this.filteredComics(this.favorites).length === 0) {
          EmptyView({ message: '当前收藏夹没有匹配的漫画' }).layoutWeight(1)
        } else {
          this.comicGrid(false)
        }
      } else {
        this.shelfActions()
        if (this.localComics.length === 0) {
          EmptyView({ message: '还没有本地漫画。可从漫画详情页下载，完成后在这里阅读。' })
            .layoutWeight(1)
        } else if (this.filteredComics(this.localComics).length === 0) {
          EmptyView({ message: '没有找到匹配的本地漫画' }).layoutWeight(1)
        } else {
          this.comicGrid(true)
        }
      }
    }
    .width('100%')
    .height('100%').backgroundColor(UiTheme.page)
  }
}
