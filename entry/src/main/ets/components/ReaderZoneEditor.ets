import { ReaderClickZones } from './ReaderClickZones';

@Component
export struct ReaderZoneEditor {
  @Prop edges: number[] = ReaderClickZones.defaults();
  @Prop rtl: boolean = false;
  @Prop reverse: boolean = false;
  onDone: (edges: number[]) => Promise<void> = async () => {};
  onCancel: () => void = () => {};
  @State private draft: number[] = ReaderClickZones.defaults();
  @State private saving: boolean = false;
  private widthVp: number = 0;
  private heightVp: number = 0;
  private dragStart: number = 0;

  aboutToAppear(): void { this.draft = this.edges.slice(); }

  private bounds(index: number, axis: number): number {
    return index === 0 ? 0 : index === 3 ? 1 : this.draft[axis + index - 1];
  }

  private cellAction(col: number, row: number): string {
    return ReaderClickZones.action((this.bounds(col, 0) + this.bounds(col + 1, 0)) / 2,
      (this.bounds(row, 2) + this.bounds(row + 1, 2)) / 2, true, this.rtl, this.reverse, this.draft);
  }

  @Builder
  cell(col: number, row: number) {
    Text(this.cellAction(col, row) === 'menu' ? '底栏' :
      this.cellAction(col, row) === 'next' ? '下一页' : '上一页')
      .textAlign(TextAlign.Center).fontColor(Color.White).fontSize(14)
      .backgroundColor(this.cellAction(col, row) === 'menu' ? '#BC43345A' :
        this.cellAction(col, row) === 'next' ? '#AF184740' : '#AF183D65')
      .border({ width: 0.5, color: '#BFFFFFFF' })
      .width(`${100 * (this.bounds(col + 1, 0) - this.bounds(col, 0))}%`)
      .height(`${100 * (this.bounds(row + 1, 2) - this.bounds(row, 2))}%`)
      .position({ x: `${100 * this.bounds(col, 0)}%`, y: `${100 * this.bounds(row, 2)}%` })
      .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  handle(index: number) {
    Text(index < 2 ? '↔' : '↕').fontSize(20).fontColor('#153247').backgroundColor(Color.White)
      .width(40).height(40).borderRadius(20).textAlign(TextAlign.Center)
      .accessibilityText(['左边界','右边界','上边界','下边界'][index])
      .position({ x: `${100 * (index < 2 ? this.draft[index] : (this.draft[0] + this.draft[1]) / 2)}%`,
        y: `${100 * (index >= 2 ? this.draft[index] : (this.draft[2] + this.draft[3]) / 2)}%` })
      .translate({ x: -20, y: -20 })
      .enabled(!this.saving)
      .gesture(PanGesture({ direction: index < 2 ? PanDirection.Horizontal : PanDirection.Vertical })
        .onActionStart(() => { this.dragStart = this.draft[index]; })
        .onActionUpdate((event: GestureEvent) => {
          const size = index < 2 ? this.widthVp : this.heightVp;
          if (size > 0) { this.draft = ReaderClickZones.drag(this.draft, index,
            this.dragStart + (index < 2 ? event.offsetX : event.offsetY) / size); }
        }))
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // Only the backdrop blocks hits. Blocking the Stack would skip its handles and buttons.
      Column().width('100%').height('100%').hitTestBehavior(HitTestMode.Block)
      ForEach([0, 1, 2, 3, 4, 5, 6, 7, 8], (n: number) => { this.cell(n % 3, Math.floor(n / 3)) })
      ForEach([0, 1, 2, 3], (n: number) => { this.handle(n) })
      Row({ space: 8 }) {
        Button('取消').onClick(() => { this.onCancel(); })
        Button('恢复默认').onClick(() => { this.draft = ReaderClickZones.defaults(); })
        Button('完成').onClick(async () => {
          if (this.saving) { return; }
          this.saving = true;
          try { await this.onDone(this.draft.slice()); } finally { this.saving = false; }
        })
      }.width('100%').justifyContent(FlexAlign.Center).position({ x: 0, y: '100%' }).translate({ y: -66 })
        .enabled(!this.saving)
    }.width('100%').height('100%')
      .onAreaChange((_old: Area, area: Area) => { this.widthVp = Number(area.width); this.heightVp = Number(area.height); })
  }
}
