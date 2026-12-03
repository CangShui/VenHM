import { router } from '@kit.ArkUI';
import { AppInit } from '../foundation/AppInit';
import { AppContext } from '../foundation/AppContext';
import { DownloadProgress, DownloadQueue, DownloadTask } from '../features/DownloadQueue';
import { Log } from '../foundation/Log';
import { ReaderParams } from '../model/RouteParams';
import { AsyncComicImage, EmptyView } from '../components/ComicWidgets';
import { UiTheme, UiPageHeader } from '../components/UiKit';
import { UiStyles } from '../components/UiModifiers';

class DownloadRow {
  task: DownloadTask = new DownloadTask();
  progress: DownloadProgress = new DownloadProgress();
}

@Entry
@Component
struct DownloadsPage {
  @State ids: string[] = [];
  @State rows: Record<string, DownloadRow> = {};
  @State canResumeAll: boolean = false;
  @State error: string = '';
  private timer: number = -1;
  private disposed: boolean = false;
  private visible: boolean = true;

  private startRefresh(): void {
    if (this.disposed || !this.visible || this.timer >= 0) { return; }
    this.timer = setInterval(() => { this.refresh(); }, 500);
  }

  onPageShow(): void {
    this.visible = true;
    if (!this.disposed) { this.refresh(); this.startRefresh(); }
  }

  onPageHide(): void {
    this.visible = false;
    if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
    // A page is not the owner of the native DATA_TRANSFER service.
  }

  aboutToAppear(): void {
    this.disposed = false;
    AppContext.ensureInitialized(this.getUIContext().getHostContext());
    AppInit.init().then(() => {
      if (this.disposed) {
        Log.audit('downloads-page', '页面初始化取消', '初始化返回时页面已退出；不启动刷新计时器');
        return;
      }
      DownloadQueue.init();
      this.refresh();
      this.startRefresh();
    }).catch((error: Object) => { if (!this.disposed) { this.error = String(error); } });
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.visible = false;
    if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
    Log.audit('downloads-page', '页面退出', '只停止UI刷新；系统后台下载由队列租约管理，异步返回不再写页面状态');
  }

  private refresh(): void {
    const rows: Record<string, DownloadRow> = {};
    const snapshot = DownloadQueue.tasks.slice();
    for (const task of snapshot) {
      const row = new DownloadRow();
      row.task = task;
      row.progress = DownloadQueue.progress(task);
      rows[task.id] = row;
    }
    this.rows = rows;
    this.ids = snapshot.map((task: DownloadTask) => task.id);
    this.canResumeAll = snapshot.some((task: DownloadTask) =>
      !task.queued && (task.status === 'paused' || task.status === 'failed'));
  }

  private statusLabel(task: DownloadTask): string {
    if (task.queued) { return '排队中'; }
    switch (task.status) {
      case 'starting': return '准备下载';
      case 'checking': return '正在检查';
      case 'running': return '下载中';
      case 'completed': return '已完成';
      case 'cancelled': return '已取消';
      case 'failed': return '下载失败';
      default: return '已暂停';
    }
  }

  private openDownload(task: DownloadTask): void {
    const params: ReaderParams = { sourceKey: 'local', comicId: task.id, title: task.title, resume: true };
    router.pushUrl({ url: 'pages/ReaderPage', params: params }).catch(() => { this.error = '无法打开本地漫画'; });
  }

  private chapterLabel(task: DownloadTask): string {
    const total = task.chapterIds.length;
    return `第 ${Math.min(task.chapter + 1, total)}/${total} 章`;
  }

  private async start(id: string): Promise<void> {
    try {
      this.error = '';
      await DownloadQueue.resume(id);
    } catch (error) { if (!this.disposed) { this.error = String(error); } }
    if (!this.disposed) { this.refresh(); }
  }

  /** Starts every paused/failed task; the queue admits at most MAX_CONCURRENT_TASKS at once. */
  private startAll(): void {
    this.error = '';
    for (const task of DownloadQueue.tasks) {
      if (!task.queued && (task.status === 'paused' || task.status === 'failed')) { this.start(task.id); }
    }
  }

  private confirmDelete(task: DownloadTask): void {
    this.getUIContext().showAlertDialog({
      title: '删除下载任务？',
      message: `将停止“${task.title}”，等待当前请求退出，再删除此任务自己的下载文件。不会删除其他本地漫画或阅读历史。`,
      primaryButton: { value: '保留', action: (): void => {} },
      secondaryButton: { value: '删除文件和任务', action: (): void => { this.remove(task.id); } }
    });
  }

  private confirmRestart(task: DownloadTask): void {
    this.getUIContext().showAlertDialog({
      title: '从头重新下载？',
      message: '等待旧请求退出后从第一章第一页开始。旧图片保留，只有新图片校验通过才原子替换；不会清空其他漫画。',
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: { value: '从头开始', action: (): void => { this.restart(task.id); } }
    });
  }

  private async remove(id: string): Promise<void> {
    try { this.error = ''; await DownloadQueue.deleteTask(id); }
    catch (error) { if (!this.disposed) { this.error = String(error); } }
    if (!this.disposed) { this.refresh(); }
  }

  private restart(id: string): void {
    this.error = '';
    DownloadQueue.restart(id).catch((error: Object) => { if (!this.disposed) { this.error = String(error); } });
    this.refresh();
  }

  @Builder
  downloadCard(id: string) {
    Column({ space: 10 }) {
      Row({ space: 14 }) {
        if (this.rows[id].task.cover.length > 0) {
          Column() {
            AsyncComicImage({ url: this.rows[id].task.cover, sourceKey: this.rows[id].task.sourceKey,
              comicId: this.rows[id].task.comicId, decodeMaxWidth: 240, decodeMaxHeight: 330 })
          }.width(56).height(76).borderRadius(8).clip(true)
        }
        Column({ space: 7 }) {
          Text(this.rows[id].task.title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(UiTheme.ink)
            .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`${this.statusLabel(this.rows[id].task)} · ${this.rows[id].progress.indeterminate ? '约 ' : ''}${this.rows[id].progress.percent}%`)
            .fontSize(13).fontColor(UiTheme.accent)
          Text(`已保存 ${this.rows[id].progress.savedPages} 页 · ${this.chapterLabel(this.rows[id].task)}`)
            .fontSize(13).fontColor(UiTheme.secondary)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      }.width('100%')
      Progress({ value: this.rows[id].progress.percent, total: 100, type: ProgressType.Linear })
        .color(UiTheme.accent).backgroundColor(UiTheme.line).width('100%')
        .accessibilityText(`下载进度 ${this.rows[id].progress.percent}%`)
      if (this.rows[id].task.error.length > 0) {
        Text(this.rows[id].task.error).fontColor(UiTheme.danger).fontSize(13).lineHeight(19)
      }
      Flex({ wrap: FlexWrap.Wrap, alignItems: ItemAlign.Center }) {
        if (this.rows[id].task.status === 'completed') {
          Button('阅读').attributeModifier(UiStyles.primary).margin({ right: 8, bottom: 6 })
            .onClick(() => { this.openDownload(this.rows[id].task); })
        } else if (this.rows[id].task.status !== 'cancelled') {
          Button(this.rows[id].task.queued || ['running', 'starting', 'checking'].includes(this.rows[id].task.status) ? '暂停' : '继续下载')
            .attributeModifier(UiStyles.primary).margin({ right: 8, bottom: 6 })
            .onClick(() => {
              if (this.rows[id].task.queued || ['running', 'starting', 'checking'].includes(this.rows[id].task.status)) {
                DownloadQueue.pause(id); this.refresh();
              } else { this.start(id); }
            })
        }
        Button('更多').attributeModifier(UiStyles.quiet).margin({ bottom: 6 }).bindMenu(this.taskMenu(this.rows[id].task))
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start).padding(16).backgroundColor(UiTheme.surface)
      .borderRadius(UiTheme.cardRadius)
  }

  private taskMenu(task: DownloadTask): MenuElement[] {
    const items: MenuElement[] = [{ value: '重新下载', action: () => { this.confirmRestart(task); } },
      { value: '删除下载', action: () => { this.confirmDelete(task); } }];
    if (task.status === 'completed') { items.unshift({ value: '检查文件', action: () => { this.start(task.id); } }); }
    return items;
  }

  build() {
    Column() {
      UiPageHeader({ title: '下载任务', onBack: () => { router.back(); } })
      if (this.error.length > 0) {
        Text(this.error).fontColor(UiTheme.danger).fontSize(13).lineHeight(20).padding(16).width('100%')
      }
      if (this.ids.length === 0) {
        EmptyView({ message: '还没有下载任务，可从漫画详情页开始下载' }).layoutWeight(1)
      } else {
        if (this.canResumeAll) {
          Row() { Button('继续全部任务').attributeModifier(UiStyles.quiet).onClick(() => { this.startAll(); }) }
            .width('100%').padding({ left: 20, right: 20, bottom: 8 }).justifyContent(FlexAlign.End)
        }
        List({ space: 12 }) {
          ForEach(this.ids, (id: string) => {
            ListItem() {
              if (this.rows[id] !== undefined) { this.downloadCard(id) }
            }
          }, (id: string) => id)
        }.layoutWeight(1).width('100%').padding({ left: 20, right: 20 }).contentEndOffset(24)
      }
    }.width('100%').height('100%').backgroundColor(UiTheme.page)
  }
}
